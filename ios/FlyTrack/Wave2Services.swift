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
private struct SharingParams: Encodable { var p_flight_id: String; var p_enabled: Bool }

/// Friends RPCs and owner-controlled 24-hour flight sharing.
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
            let start = ContinuousClock.now
            let data = try await client.rpc("friends_flights").execute().data
            guard let list = parseFriendsFlights(data, requestedAt: start),
                  client.auth.currentSession?.user.id.uuidString.lowercased() == owner else { throw UnexpectedAnswer() }
            if fetch > lastAppliedFetch, client.auth.currentSession?.user.id.uuidString.lowercased() == owner {
                lastAppliedFetch = fetch
                onSharedFlights?(owner, list)
            }
            return list
        }
    }

    func shareWithFriends(flightId: String) async -> RemoteResult<Bool?> {
        await backend.call { client, _ in
            let data = try await client.rpc("flight_sharing_enabled", params: ForecastParams(p_flight_id: flightId)).execute().data
            return try JSONDecoder().decode(Bool?.self, from: data)
        }
    }

    func setShareWithFriends(flightId: String, share: Bool) async -> RemoteResult<Bool?> {
        await backend.call { client, _ in
            let data = try await client.rpc("set_flight_sharing", params: SharingParams(
                p_flight_id: flightId, p_enabled: share)).execute().data
            return try JSONDecoder().decode(Bool?.self, from: data)
        }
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

/// The "time to leave" notification at `leaveBy`, scheduled on the device. One pending request per flight
/// (identifier `<flightId>:leave`), replaced when the plan moves. The tap opens the flight (`flight_id`).
@MainActor
final class LocalLeaveReminders: LeaveReminderScheduling {
    private let center = UNUserNotificationCenter.current()

    private func drive(from request: UNNotificationRequest) -> AirportDrive? {
        guard let data = request.content.userInfo[LeaveReminderContract.keyDrive] as? Data else { return nil }
        return try? JSONDecoder().decode(AirportDrive.self, from: data)
    }

    func pendingDrive(flightId: String) async -> AirportDrive? {
        let identifier = LeaveReminderContract.identifier(flightId: flightId)
        let pending = await center.pendingNotificationRequests()
        guard let request = pending.first(where: { $0.identifier == identifier }) else { return nil }
        return drive(from: request)
    }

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
        if let drive = plan.drive, let data = try? JSONEncoder().encode(drive) {
            content.userInfo[LeaveReminderContract.keyDrive] = data
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    func cancel(flightId: String) async {
        center.removePendingNotificationRequests(withIdentifiers: [LeaveReminderContract.identifier(flightId: flightId)])
    }

    /// Re-plans every pending reminder from the cached flight (a delay moves it, a cancellation removes it). Runs after
    /// a push about a flight and when the app comes to the foreground: iOS cannot re-check a plan when it fires. The
    /// fog flag comes from the pending request (Airport Health is not asked from here).
    func resync(flights: FlightRepository) async {
        let pending = await center.pendingNotificationRequests().compactMap { request -> (flightId: String, fog: Bool, drive: AirportDrive?)? in
            guard let id = LeaveReminderContract.flightId(fromIdentifier: request.identifier) else { return nil }
            return (id, request.content.userInfo[LeaveReminderContract.keyFog] as? String == "1", drive(from: request))
        }
        for item in pending {
            let tracked = await flights.trackedFlight(flightId: item.flightId)
            let flight = tracked.flatMap { $0.tracking.isArchived ? nil : $0.flight }
            let state = whenToLeaveState(
                flight: flight, travelMinutes: LeaveRules.defaultTravelMin,
                fogAtDep: item.fog, proAccess: true, now: Date(), drive: item.drive
            )
            switch reminderAction(state, proKnown: true) {
            case .schedule:
                if let flight, case .ready(let card) = state {
                    await schedule(flightId: item.flightId, plan: card.plan, designator: flight.designator, depCity: card.depCity)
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
    static let prefix = "airport-cab."
    static let center = UNUserNotificationCenter.current()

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

    /// Only remove cab notifications and activities created by previous versions.
    static func clear() async {
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        for activity in Activity<CabReminderAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
