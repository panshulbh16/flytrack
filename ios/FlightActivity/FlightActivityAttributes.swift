import ActivityKit
import Foundation

/// Retained to end activities from earlier versions on the first launch after an upgrade.
struct CabReminderAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var airport: String
        var terminal: String?
        var flightNumber: String?
        var arrival: String?
        var departure: Date?
        var departureZone: String?
        var gate: String?
    }
    var flightId: String
}

/// A tracked flight on the lock screen and in the Dynamic Island. This file is compiled into the app,
/// which starts the activity, and into the FlightActivity extension, which draws it.
struct FlightActivityAttributes: ActivityAttributes {
    /// What changes during the flight. The backend sends it as `aps.content-state` (liveActivityState in
    /// supabase/functions/_shared/notify.ts), so keep the names in step. ActivityKit decodes it with
    /// JSONDecoder's defaults: dates arrive as seconds since 2001-01-01.
    struct ContentState: Codable, Hashable {
        var status: String // flights.status wire value, e.g. "boarding", "en_route"
        var schedDep: Date?
        var estDep: Date? // actual once the plane has left
        var schedArr: Date?
        var estArr: Date? // actual once it has landed
        var depTerminal: String?
        var depGate: String?
        var belt: String?
        var updatedAt: Date
        var checkinCloses: Date?
        // Local render hint only. Remote pushes omit it and supply a new flight snapshot.
        var markerMinute: Int?
        // Optional pair. A route observation is historical, never a projection of the aircraft.
        var routeProgress: Double?
        var positionAt: Date?

        func reportedPosition(now: Date = .now) -> (progress: Double, at: Date)? {
            guard isAirborne, let fraction = routeProgress, (0...1).contains(fraction),
                  let at = positionAt, (0...300).contains(now.timeIntervalSince(at)),
                  let range = journeyRange, range.contains(at),
                  !pastETA(stale: false, now: now) else { return nil }
            return (fraction, at)
        }

        /// Both fill and plane use the same observation or elapsed-time estimate.
        func markerFraction(now: Date = .now) -> Double? {
            guard let range = journeyRange, now < range.upperBound,
                  isAirborne || scheduleOnly(now: now) else { return nil }
            if let fix = reportedPosition(now: now) { return fix.progress }
            let duration = range.upperBound.timeIntervalSince(range.lowerBound)
            return max(0, min(1, now.timeIntervalSince(range.lowerBound) / duration))
        }

        var isLanded: Bool { status == "landed" || status == "arrived" }
        var isAirborne: Bool { status == "departed" || status == "en_route" || status == "approaching" }
        // If the phone goes offline at the gate, switch to a schedule-only view at departure.
        var nextDeadline: Date? { deadline(now: .now) }

        func deadline(now: Date) -> Date? {
            if let fix = reportedPosition(now: now), let eta = journeyRange?.upperBound {
                return min(fix.at.addingTimeInterval(300), eta)
            }
            if isAirborne { return estArr ?? schedArr }
            if let close = checkinCloses, close > now { return close }
            return journeyRange?.lowerBound
        }

        // A check-in deadline also makes ActivityKit stale, often hours before departure.
        func scheduleOnly(now: Date = .now) -> Bool {
            guard !isAirborne, let range = journeyRange else { return false }
            return now >= range.lowerBound
        }

        func pastETA(stale: Bool, now: Date = .now) -> Bool {
            guard let eta = estArr ?? schedArr, isAirborne || journeyRange != nil else { return false }
            // An earlier stale-date can expire the observation while the flight is still on time.
            return now >= eta
        }

        var journeyRange: ClosedRange<Date>? {
            guard !isLanded, status != "cancelled", status != "diverted", status != "unknown",
                  let start = estDep ?? schedDep, let end = estArr ?? schedArr, start < end else { return nil }
            return start...end
        }

        /// Nothing left to wait for. liveActivityDone in notify.ts uses the same rule.
        var isDone: Bool { status == "cancelled" || (isLanded && belt != nil) }
    }

    var flightId: String
    var carrier: String
    var number: String
    var dep: String
    var arr: String
    /// Airport time zones, so times read as they do on the departures board.
    var depTz: String?
    var arrTz: String?
}
