import ActivityKit
import FlyTrackCore
import Foundation
import Supabase

/// The lock-screen and Dynamic Island activity for a tracked flight. The app starts it, hands its push tokens to
/// the backend (register_live_activity), and ends it once the flight is done. The backend updates it in between
/// (fanOut → buildLiveActivityMessage in supabase/functions/_shared/notify.ts).
@MainActor
enum FlightLiveActivities {
    typealias FlightActivity = Activity<FlightActivityAttributes>

    /// nil = not offered (Live Activities are off, or the flight is done); otherwise whether one is running.
    static func offer(_ flightId: String, flights: FlightRepository) async -> Bool? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              let flight = await flights.flight(id: flightId),
              !FlightActivityAttributes.ContentState(flight).isDone else { return nil }
        return activity(flightId) != nil
    }

    // Remember successful starts so a dismissal on the Lock Screen is respected on the next sync.
    private static let startedKey = "flightLiveActivityStarts"

    static func startNext(_ flights: [TrackedFlightDetails], client: SupabaseClient?, push: LivePush, rules: CheckinRuleSource) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              !FlightActivity.activities.contains(where: { $0.activityState == .active || $0.activityState == .stale }) else { return }
        let now = Date()
        let started = UserDefaults.standard.dictionary(forKey: startedKey) as? [String: Date] ?? [:]
        let candidates = flights.filter { row in
            let f = row.flight
            guard row.tracking.archivedAt == nil,
                  started[f.id, default: .distantPast] < now, let departure = f.bestDeparture,
                  departure <= now.addingTimeInterval(4 * 3600) else { return false }
            if f.phase == .inAir { return (f.bestArrival ?? departure.addingTimeInterval(18 * 3600)) > now }
            return departure >= now && [.upcoming, .checkIn, .boarding].contains(f.phase)
        }
        if let first = candidates.min(by: { ($0.flight.bestDeparture ?? .distantFuture) < ($1.flight.bestDeparture ?? .distantFuture) }) {
            _ = start(first.flight, client: client, push: push, rules: rules)
        }
    }

    /// Returns whether an activity is now running for the flight.
    static func start(_ flight: Flight, client: SupabaseClient?, push: LivePush, rules: CheckinRuleSource) -> Bool {
        if activity(flight.id) != nil { return true }
        let attributes = FlightActivityAttributes(
            flightId: flight.id, carrier: flight.carrierIata, number: flight.flightNumber,
            dep: flight.depIata, arr: flight.arrIata, depTz: flight.depAirport?.tz, arrTz: flight.arrAirport?.tz
        )
        let state = FlightActivityAttributes.ContentState(flight)
        let content = ActivityContent(state: state, staleDate: state.nextDeadline)
        let remote = try? FlightActivity.request(attributes: attributes, content: content, pushType: .token)
        guard let activity = remote ?? (try? FlightActivity.request(attributes: attributes, content: content, pushType: nil)) else {
            return false
        }
        var started = UserDefaults.standard.dictionary(forKey: startedKey) as? [String: Date] ?? [:]
        started = started.filter { $0.value > Date() }
        started[flight.id] = max(flight.bestArrival ?? .now, .now).addingTimeInterval(86400)
        UserDefaults.standard.set(started, forKey: startedKey)
        follow(activity, client: client, push: push, fresh: true)
        // The activity normally starts after the opening alert. Fill its deadline without delaying
        // registration or overwriting fresher state from APNs. No local notification is scheduled.
        if flight.phase == .upcoming || flight.phase == .checkIn {
            let id = activity.id
            Task { @MainActor in
                let rule = await rules.rule(carrier: flight.carrierIata)
                guard let close = liveCheckinDeadline(rule: rule, flight: flight, now: .now),
                      let current = Self.activity(flight.id), current.id == id,
                      current.content.state == content.state else { return }
                var state = current.content.state
                state.checkinCloses = close
                await current.update(ActivityContent(state: state, staleDate: state.nextDeadline))
            }
        }
        return true
    }

    static var visibleFlightIDs: Set<String> {
        Set(FlightActivity.activities.filter { $0.activityState == .active || $0.activityState == .stale }
            .map { $0.attributes.flightId })
    }

    /// Reposition the marker without a network call or changing the provider timestamp.
    static func advanceMarkers() async {
        let now = Date()
        for activity in FlightActivity.activities where activity.activityState == .active || activity.activityState == .stale {
            var state = activity.content.state
            guard state.journeyRange?.contains(now) == true else { continue }
            state.markerMinute = Int(now.timeIntervalSince1970 / 60)
            await activity.update(ActivityContent(state: state, staleDate: state.nextDeadline))
        }
    }

    static func stop(_ flightId: String) async {
        await activity(flightId)?.end(nil, dismissalPolicy: .immediate)
    }

    /// Sign-out deletes this phone's devices row and, by cascade, its live_activities rows, so the backend could no
    /// longer update or end these. The wiped cache also stops endFinished from finding their flights.
    static func stopAll() async {
        for activity in FlightActivity.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Activities outlive the app process, so every launch picks the running ones up again.
    static func resume(client: SupabaseClient?, push: LivePush, flights: FlightRepository) async {
        for activity in FlightActivity.activities { follow(activity, client: client, push: push) }
        await endFinished(flights: flights)
    }

    /// Ends activities whose flight is done (landed with a belt, or cancelled), in case the backend's "end" did not
    /// arrive. Uses the cached flight, so it is only as fresh as the last sync.
    static func endFinished(flights: FlightRepository) async {
        for activity in FlightActivity.activities where activity.activityState == .active || activity.activityState == .stale {
            guard let flight = await flights.flight(id: activity.attributes.flightId) else { continue }
            var state = FlightActivityAttributes.ContentState(flight)
            let previous = activity.content.state
            if let stamp = flight.updatedAt, stamp < previous.updatedAt { continue }
            if flight.updatedAt == nil && !state.isDone { continue }
            // A lagging cache refresh must not erase a newer ActivityKit observation.
            if state.isAirborne, flight.arrRunwayAt == nil, flight.arrOnblockAt == nil, !flight.hasLanded,
               let prior = previous.reportedPosition(), state.journeyRange?.contains(prior.at) == true {
                state.routeProgress = prior.progress
                state.positionAt = prior.at
            }
            state.markerMinute = previous.markerMinute
            if (flight.phase == .upcoming || flight.phase == .checkIn),
               (state.estDep ?? state.schedDep) == (previous.estDep ?? previous.schedDep),
               let close = previous.checkinCloses, close > .now {
                state.checkinCloses = close
            }
            let content = ActivityContent(state: state, staleDate: state.nextDeadline)
            if state.isDone {
                await activity.end(content, dismissalPolicy: .after(.now + 3600))
            } else if state != activity.content.state {
                await activity.update(content)
            }
        }
    }

    /// nonisolated: Activity is not Sendable, and one fetched on the main actor could not be handed to end().
    private nonisolated static func activity(_ flightId: String) -> FlightActivity? {
        FlightActivity.activities.first {
            $0.attributes.flightId == flightId && ($0.activityState == .active || $0.activityState == .stale)
        }
    }

    /// Handle a legacy server refusing a fresh registration during rollout.
    /// Existing activities continue receiving updates until the flight ends.
    private static func follow(_ activity: FlightActivity, client: SupabaseClient?, push: LivePush, fresh: Bool = false) {
        guard let client else { return }
        let flightId = activity.attributes.flightId
        Task {
            // The current token too: the backend drops the row when this phone's FCM token is replaced.
            if let token = activity.pushToken,
               await register(hex(token), flightId: flightId, client: client, push: push) == .proRequired, fresh {
                await stop(flightId)
                return
            }
            for await token in activity.pushTokenUpdates {
                if await register(hex(token), flightId: flightId, client: client, push: push) == .proRequired, fresh {
                    await stop(flightId)
                    return
                }
            }
        }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                // Ended on the phone (swiped away, or by the app): stop the backend pushing to it.
                if let token = activity.pushToken {
                    _ = try? await client.from("live_activities").delete().eq("activity_token", value: hex(token)).execute()
                }
                break
            }
        }
    }

    private enum Registration { case sent, proRequired }

    /// Other errors are swallowed as before (the next token update tries again).
    private static func register(_ token: String, flightId: String, client: SupabaseClient, push: LivePush) async -> Registration {
        guard let fcmToken = await push.currentToken() else { return .sent }
        let params = RegisterLiveActivityParams(p_fcm_token: fcmToken, p_flight_id: flightId, p_activity_token: token)
        do {
            _ = try await client.rpc("register_live_activity", params: params).execute()
        } catch let error as PostgrestError where error.message.contains("pro_required") {
            return .proRequired
        } catch {}
        return .sent
    }

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}

private struct RegisterLiveActivityParams: Encodable {
    var p_fcm_token: String
    var p_flight_id: String
    var p_activity_token: String
}

extension FlightActivityAttributes.ContentState {
    init(_ flight: Flight) {
        self.init(
            status: flight.status.wire,
            schedDep: flight.schedDep,
            estDep: flight.actDep ?? flight.estDep,
            schedArr: flight.schedArr,
            estArr: flight.actArr ?? flight.estArr,
            depTerminal: flight.depTerminal,
            depGate: flight.depGate,
            belt: flight.baggageBelt,
            updatedAt: flight.updatedAt ?? .now
        )
        // Only APNs supplies the verified observation pair. Legacy cache rows could carry
        // a retrieval timestamp rather than the aircraft's actual reporting time.
    }
}
