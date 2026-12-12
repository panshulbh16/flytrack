import Foundation

// The flight detail screen's section order by phase (docs/UI_LIVELY_SPEC.md 7.1). Same table as Android's
// DetailSections.kt. Sections with nothing to show render nothing.

public enum DetailSection: String, CaseIterable, Sendable {
    /// The big baggage-belt hero while the arrival moment lasts.
    case arrival
    case status
    case checkin
    case timeline
    case map
    case legs
    case airportLinks
    case airportHealth
    /// When to leave and the arrival forecast.
    case prepare
    /// Delay and gate prediction, taxi, aircraft, connections, the Pro insight, crew block time.
    case insights
    /// Booking, Add to calendar, "Friends can see this flight", Share.
    case yourTrip
    case alerts
}

public func detailSectionOrder(phase: FlightPhase, arrivalActive: Bool, isCancelled: Bool) -> [DetailSection] {
    if isCancelled || phase == .cancelled {
        return [.status, .timeline, .legs, .yourTrip, .alerts]
    }
    if arrivalActive {
        return [.arrival, .status, .timeline, .airportLinks, .legs, .map, .yourTrip, .insights, .alerts]
    }
    switch phase {
    case .inAir, .diverted:
        // The phase does not say whether a diverted flight has landed; the in-air order keeps the map high.
        // Once airborne the arrival forecast is the first card under the header (When to leave hides itself then).
        return [.status, .prepare, .map, .timeline, .legs, .airportLinks, .insights, .yourTrip, .alerts]
    case .boarding:
        return [.status, .timeline, .airportLinks, .legs, .airportHealth, .map, .insights, .yourTrip, .alerts]
    case .landed:
        return [.status, .timeline, .legs, .map, .yourTrip, .insights, .alerts]
    case .upcoming, .checkIn:
        return [.status, .checkin, .timeline, .legs, .prepare, .airportHealth, .map, .airportLinks, .insights, .yourTrip, .alerts]
    case .cancelled:
        return [.status, .timeline, .legs, .yourTrip, .alerts]
    }
}
