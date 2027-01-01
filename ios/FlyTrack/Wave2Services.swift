import FlyTrackCore
import Foundation
import Supabase
import UserNotifications
import MapKit
import ActivityKit

// Backend adapters and device services for the P2 wave 2 contract (docs/P2_WAVE2_CONTRACTS.md): friends (1), the
// email forwarding address (2), the calendar feed (3), the arrival forecast (4) and the "time to leave" reminder (5).
// Every adapter returns `.notConfigured` when the xcconfig keys are blank and never throws.

/// Runs one backend call after making sure the user is signed in (anonymous sign-in included) and turns every error
/// into a `RemoteResult`. Same role as Android's `Wave2Caller`.
@MainActor
final class Wave2Backend {
    private let stack: SupabaseStack
    private let auth: LiveAuthRepository

    init(stack: SupabaseStack, auth: LiveAuthRepository) {
        self.stack = stack
        self.auth = auth
    }

    /// `work` gets the client and the signed-in user's id (lower-case uuid).
    func call<T: Sendable>(_ work: (SupabaseClient, String) async throws -> T) async -> RemoteResult<T> {
        guard let client = stack.client else { return .notConfigured }
        switch await auth.ensureSignedIn() {
        case .success, .identityInUse: break
        case .notConfigured: return .notConfigured
        case .offline: return .offline
        case .failed(let message): return .failed(message)
        }
        guard let userId = client.auth.currentSession?.user.id.uuidString.lowercased() else { return .failed("no user after sign-in") }
        do {
            return .ok(try await work(client, userId))
        } catch let error as PostgrestError {
            return .refused(code: error.code, message: error.message)
        } catch is URLError {
            return .offline
        } catch {
            return .failed(String(describing: type(of: error)))
        }
    }
}

/// The answer was not what the contract says (a malformed body): reported as `.failed`.
private struct UnexpectedAnswer: Error {}

private struct FriendCodeParams: Encodable { var p_code: String }
private struct FriendParams: Encodable { var p_friend: String }
private struct FriendAlertParams: Encodable { var p_friend: String; var p_enabled: Bool }
private struct ForecastParams: Encodable { var p_flight_id: String }
private struct SharePatch: Encodable { var share_with_friends: Bool }

/// Friends RPCs (contract section 1) and `user_flights.share_with_friends`.
@MainActor
final class LiveFriends: FriendsRepository {
    var onSharedFlights: ((String, [FriendFlight]) -> Void)?
    private var nextFetch = 0
    private var lastAppliedFetch = 0
    private let backend: Wave2Backend
    init(backend: Wave2Backend) { self.backend = backend }

    func createInvite() async -> RemoteResult<String> {
        await backend.call { client, _ in
            let data = try await client.rpc("create_friend_invite").execute().data
            guard let code = rpcTextAnswer(data) else { throw UnexpectedAnswer() }
            return code
        }
    }

    func acceptInvite(code: String) async -> AcceptInviteResult {
        guard let normalized = normalizeInviteCode(code) else { return .invalidCode }
        let result: RemoteResult<AcceptedFriend> = await backend.call { client, _ in
            let data = try await client.rpc("accept_friend_invite", params: FriendCodeParams(p_code: normalized)).execute().data
            guard let friend = parseAcceptedFriend(data) else { throw UnexpectedAnswer() }
            return friend
        }
        return acceptInviteResult(result)
    }

    func friends() async -> RemoteResult<[Friend]> {
        await backend.call { client, _ in
            guard let list = parseFriends(try await client.rpc("my_friends").execute().data) else { throw UnexpectedAnswer() }
            return list
        }
    }

    func removeFriend(_ friendId: String) async -> RemoteResult<Bool> {
        await backend.call { client, _ in
            _ = try await client.rpc("remove_friend", params: FriendParams(p_friend: friendId)).execute()
            return true
        }
    }

    func setFriendAlerts(_ friendId: String, enabled: Bool) async -> RemoteResult<Bool> {
        await backend.call { client, _ in
            _ = try await client.rpc("set_friend_alerts", params: FriendAlertParams(p_friend: friendId, p_enabled: enabled)).execute()
            return true
        }
    }

    func dismissSharedFlight(friendId: String, flightId: String) async -> RemoteResult<Bool> {
        await backend.call { client, owner in
            _ = try await client.rpc("dismiss_family_flight", params: ["p_friend": friendId, "p_flight": flightId]).execute()
            guard client.auth.currentSession?.user.id.uuidString.lowercased() == owner else { return false }
            lastAppliedFetch = nextFetch
            return true
        }
    }

    func friendsFlights() async -> RemoteResult<[FriendFlight]> {
        nextFetch += 1
        let fetch = nextFetch
        return await backend.call { client, owner in
            guard let list = parseFriendsFlights(try await client.rpc("friends_flights").execute().data) else { throw UnexpectedAnswer() }
            if fetch > lastAppliedFetch, client.auth.currentSession?.user.id.uuidString.lowercased() == owner {
                lastAppliedFetch = fetch
                onSharedFlights?(owner, list)
            }
            return list
        }
    }

    func shareWithFriends(flightId: String) async -> RemoteResult<Bool?> {
        await backend.call { client, userId in
            let data = try await client.from("user_flights").select("share_with_friends")
                .eq("user_id", value: userId).eq("flight_id", value: flightId)
                .execute().data
            return Self.shareFlag(data)
        }
    }

    func setShareWithFriends(flightId: String, share: Bool) async -> RemoteResult<Bool?> {
        await backend.call { client, userId in
            let data = try await client.from("user_flights").update(SharePatch(share_with_friends: share))
                .eq("user_id", value: userId).eq("flight_id", value: flightId)
                .select("share_with_friends")
                .execute().data
            return Self.shareFlag(data)
        }
    }

    /// The first row's flag (default true, as the column); nil when no row matched.
    private static func shareFlag(_ data: Data) -> Bool? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], let row = rows.first else { return nil }
        return (row["share_with_friends"] as? Bool) ?? true
    }
}

/// `my_forwarding_address()` (contract section 2).
@MainActor
final class LiveForwarding: ForwardingAddressSource {
    private let backend: Wave2Backend
    init(backend: Wave2Backend) { self.backend = backend }

    func address() async -> RemoteResult<String> {
        await backend.call { client, _ in
            guard let address = rpcTextAnswer(try await client.rpc("my_forwarding_address").execute().data),
                  isForwardingAddress(address) else { throw UnexpectedAnswer() }
            return address
        }
    }
}

private struct ConfirmationParams: Encodable { var p_id: Int }

/// `my_forwarding_status()` and `dismiss_forwarding_confirmation(p_id)` (docs/LAUNCH_CORE_SPEC.md C.7, C.9).
extension LiveForwarding: ForwardingStatusSource {
    func status() async -> RemoteResult<ForwardingStatus> {
        let result: RemoteResult<ForwardingStatus> = await backend.call { client, _ in
            guard let status = parseForwardingStatus(try await client.rpc("my_forwarding_status").execute().data) else {
                throw UnexpectedAnswer()
            }
            return status
        }
        // A server without the RPC yet (PostgREST: 404, code PGRST202): only the address parts are shown.
        guard case .refused(let code, _) = result, isMissingRpc(status: nil, code: code) else { return result }
        return await address().mapValue { ForwardingStatus(address: $0, detailsAvailable: false) }
    }

    func dismissConfirmation(id: Int) async -> RemoteResult<Bool> {
        await backend.call { client, _ in
            _ = try await client.rpc("dismiss_forwarding_confirmation", params: ConfirmationParams(p_id: id)).execute()
            return true
        }
    }
}

/// The RPC `provider_status` (docs/LAUNCH_CORE_SPEC.md A.9). Every failure is nil: the notice then stays as it is.
@MainActor
final class LiveProviderStatus: ProviderStatusSource {
    private let backend: Wave2Backend
    init(backend: Wave2Backend) { self.backend = backend }

    func providerState() async -> ProviderState? {
        let result: RemoteResult<ProviderState> = await backend.call { client, _ in
            parseProviderState(try await client.rpc("provider_status").execute().data)
        }
        return result.value
    }
}

/// `my_calendar_url()` / `rotate_calendar_token()` (contract section 3).
@MainActor
final class LiveCalendarFeed: CalendarFeedSource {
    private let backend: Wave2Backend
    init(backend: Wave2Backend) { self.backend = backend }

    func feedURL() async -> RemoteResult<String> { await url("my_calendar_url") }
    func rotate() async -> RemoteResult<String> { await url("rotate_calendar_token") }

    private func url(_ rpc: String) async -> RemoteResult<String> {
        await backend.call { client, _ in
            guard let url = rpcTextAnswer(try await client.rpc(rpc).execute().data), isFeedURL(url) else { throw UnexpectedAnswer() }
            return url
        }
    }
}

/// `flight_forecast(p_flight_id)` (contract section 4).
@MainActor
final class LiveForecast: ForecastSource {
    private let backend: Wave2Backend
    init(backend: Wave2Backend) { self.backend = backend }

    func forecast(flightId: String) async -> RemoteResult<FlightForecast?> {
        await backend.call { client, _ in
            try parseFlightForecast(try await client.rpc("flight_forecast", params: ForecastParams(p_flight_id: flightId)).execute().data)
        }
    }
}

/// Travel minutes per departure airport, on this phone only (contract section 5: "the apps remember it").
@MainActor
final class DeviceTravelTimes: TravelTimeStore {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ iata: String) -> String {
        "leave_travel_minutes_" + iata.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    func travelMinutes(iata: String) -> Int {
        guard let stored = defaults.object(forKey: key(iata)) as? NSNumber else { return LeaveRules.defaultTravelMin }
        return clampTravelMinutes(stored.intValue)
    }

    func setTravelMinutes(iata: String, minutes: Int) {
        defaults.set(clampTravelMinutes(minutes), forKey: key(iata))
    }
}

/// The "time to leave" notification at `leaveBy`, scheduled on the device. One pending request per flight
/// (identifier `<flightId>:leave`), replaced when the plan moves. The tap opens the flight (`flight_id`).
@MainActor
final class LocalLeaveReminders: LeaveReminderScheduling {
    private let center = UNUserNotificationCenter.current()

    func schedule(flightId: String, plan: LeavePlan, designator: String, depCity: String) async {
        let delay = plan.reminderAt.timeIntervalSinceNow
        guard delay > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Leave by \(plan.leaveByTime) for \(designator)")
        content.body = String(localized: "\(designator) departs at \(plan.departureTime). Allow \(plan.travelMinutes) min to reach \(depCity) airport.")
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let identifier = LeaveReminderContract.identifier(flightId: flightId)
        content.threadIdentifier = identifier
        content.userInfo = [
            PushContract.keyFlightId: flightId,
            PushContract.keyKind: LeaveReminderContract.kindLeave,
            LeaveReminderContract.keyFog: plan.fog ? "1" : "0",
        ]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    func cancel(flightId: String) async {
        center.removePendingNotificationRequests(withIdentifiers: [LeaveReminderContract.identifier(flightId: flightId)])
    }

    /// Re-plans every pending reminder from the cached flight (a delay moves it, a cancellation removes it). Runs after
    /// a push about a flight and when the app comes to the foreground: iOS cannot re-check a plan when it fires. The
    /// fog flag comes from the pending request (Airport Health is not asked from here).
    func resync(flights: FlightRepository, travel: TravelTimeStore, pro: ProState) async {
        let pending = await center.pendingNotificationRequests().compactMap { request -> (flightId: String, fog: Bool)? in
            guard let id = LeaveReminderContract.flightId(fromIdentifier: request.identifier) else { return nil }
            return (id, request.content.userInfo[LeaveReminderContract.keyFog] as? String == "1")
        }
        for item in pending {
            let tracked = await flights.trackedFlight(flightId: item.flightId)
            let flight = tracked.flatMap { $0.tracking.isArchived ? nil : $0.flight }
            let minutes = travel.travelMinutes(iata: flight?.depIata ?? "")
            let action = replanReminder(flight: flight, travelMinutes: minutes, fog: item.fog, pro: true, now: Date())
            switch action {
            case .schedule:
                if let flight, let plan = leavePlan(flight: flight, travelMinutes: minutes, fogAtDep: item.fog, now: Date()) {
                    await schedule(flightId: item.flightId, plan: plan, designator: flight.designator,
                                   depCity: flight.depAirport?.displayCity ?? flight.depIata)
                }
            case .cancel:
                await cancel(flightId: item.flightId)
            case .keep:
                break
            }
        }
    }
}

@MainActor
enum AirportCab {
    static let category = "airport-cab"
    static let action = "airport-cab.open-uber"
    static let prefix = "airport-cab."
    static let center = UNUserNotificationCenter.current()

    static func eligible(_ flight: Flight) -> Bool {
        [.upcoming, .checkIn, .boarding].contains(flight.phase) && (flight.bestDeparture ?? .distantPast) > Date()
    }

    static func terminalDropoff(_ flight: Flight) async -> GeoPoint? {
        guard let airport = flight.depAirport, airport.iata == flight.depIata,
              airportUberURL(airport) != nil, let code = cabTerminalCode(flight.depTerminal) else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "\(airport.name) Terminal \(code) Departures"
        request.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: airport.lat, longitude: airport.lon),
                                            latitudinalMeters: 16000, longitudinalMeters: 16000)
        guard let results = try? await MKLocalSearch(request: request).start() else { return nil }
        let points = results.mapItems.compactMap { item -> GeoPoint? in
            let coordinate = item.routeCoordinate
            let point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
            guard matchesCabDropoff(name: item.name ?? "", point: point, airport: airport, terminal: code) else { return nil }
            return point
        }
        let unique = Set(points)
        return unique.count == 1 ? unique.first : nil
    }

    static func pending(_ id: String) async -> UNNotificationRequest? {
        await center.pendingNotificationRequests().first { $0.identifier == prefix + id }
    }

    private static func endCabActivities(_ id: String? = nil) async {
        for activity in Activity<CabReminderAttributes>.activities where id == nil || activity.attributes.flightId == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    static func cancel(_ id: String) async {
        center.removePendingNotificationRequests(withIdentifiers: [prefix + id])
        center.removeDeliveredNotifications(withIdentifiers: [prefix + id])
        await endCabActivities(id)
    }

    static func clear() async {
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        await endCabActivities()
    }

    /// When to leave for this flight by cab with this drive.
    static func leaveTime(_ flight: Flight, departure: Date, drive: TimeInterval) -> Date {
        airportCabLeaveTime(departure: departure, driveSeconds: drive, international: flight.isInternationalForCheckin, depTz: flight.depTz)
    }

    /// One notification, `airportCabBookingLead` before the leave time (worked out from the drive and the airport
    /// buffer). The app also asks once in a pop-up until the leave time (`takeDue`). Returns when it fires.
    static func schedule(_ flight: Flight, drive: TimeInterval) async throws -> Date {
        guard eligible(flight), drive > 0, let departure = flight.bestDeparture else { throw CabError.unavailable }
        let leave = leaveTime(flight, departure: departure, drive: drive)
        guard leave > Date() else { throw CabError.unavailable }
        let date = leave.addingTimeInterval(-airportCabBookingLead)
        let content = UNMutableNotificationContent()
        content.title = "Book a cab to \(flight.depIata)?"
        content.body = "Leave by \(FlightTimeFormat.time(leave, tz: flight.depTz)) for \(flight.designator). Drive about \(Int(ceil(drive / 60))) min. Check your departure terminal in Uber."
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["flight": flight.id, "departure": departure.timeIntervalSince1970, "drive": drive, "leave": leave.timeIntervalSince1970]
        // Builds before this one started a lock-screen activity that stayed until departure.
        await endCabActivities(flight.id)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try await center.add(UNNotificationRequest(identifier: prefix + flight.id, content: content, trigger: trigger))
        return max(Date(), date)
    }

    enum CabError: Error { case unavailable }

    /// A cab notification that has come and whose leave time is still ahead: the pop-up asks about it once (it
    /// leaves Notification Center). Ones past their leave time are cleared: the user has gone.
    static func takeDue() async -> (flightId: String, leave: Date)? {
        var due: (flightId: String, leave: Date)?
        for note in await center.deliveredNotifications() where note.request.identifier.hasPrefix(prefix) {
            let id = note.request.identifier
            guard let leave = note.request.content.userInfo["leave"] as? Double, Date(timeIntervalSince1970: leave) > Date() else {
                center.removeDeliveredNotifications(withIdentifiers: [id])
                continue
            }
            // One pop-up at a time; another flight's reminder waits for the next return to the app.
            guard due == nil else { continue }
            center.removeDeliveredNotifications(withIdentifiers: [id])
            due = (String(id.dropFirst(prefix.count)), Date(timeIntervalSince1970: leave))
        }
        return due
    }

    static func reconcile(_ flights: LiveFlightRepository) async {
        await endCabActivities()
        for request in await center.pendingNotificationRequests() where request.identifier.hasPrefix(prefix) {
            let id = String(request.identifier.dropFirst(prefix.count))
            guard let flight = await flights.trackedFlight(flightId: id)?.flight, eligible(flight) else {
                await cancel(id)
                continue
            }
            let info = request.content.userInfo
            guard let old = info["departure"] as? Double, let drive = info["drive"] as? Double else { continue }
            // A new departure time, or a reminder from an older build (no leave time): plan it again.
            if old != flight.bestDeparture?.timeIntervalSince1970 || info["leave"] == nil {
                if (try? await schedule(flight, drive: drive)) == nil { await cancel(id) }
            }
        }
    }
}
