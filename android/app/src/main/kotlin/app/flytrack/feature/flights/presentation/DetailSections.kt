package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.FlightPhase

/** The blocks of the flight detail screen, in the order [detailSectionOrder] puts them (docs/UI_LIVELY_SPEC.md 7.1). */
enum class DetailSection {
    /** The landed / baggage-belt hero. */
    ARRIVAL,

    /** Header: route, status, times. */
    STATUS,
    CHECKIN,
    TIMELINE,
    MAP,

    /** Departure and arrival blocks with their airport map buttons. */
    LEGS,
    AIRPORT_LINKS,
    AIRPORT_HEALTH,

    /** When to leave and the forecast. */
    PREPARE,

    /** Delay prediction, connections, aircraft, Pro insight. */
    INSIGHTS,

    /** Booking, add to calendar, friends can see this flight, share. */
    YOUR_TRIP,
    ALERTS,
}

/**
 * The detail screen's order for the flight's stage: what matters now comes first. Sections with nothing to show
 * draw nothing. A diverted flight counts as in the air (the Android model cannot tell a landed diversion apart).
 */
fun detailSectionOrder(phase: FlightPhase, arrivalActive: Boolean, isCancelled: Boolean): List<DetailSection> {
    return when {
        isCancelled || phase == FlightPhase.CANCELLED -> listOf(DetailSection.STATUS, DetailSection.TIMELINE, DetailSection.LEGS, DetailSection.YOUR_TRIP, DetailSection.ALERTS)
        arrivalActive -> listOf(
            DetailSection.ARRIVAL, DetailSection.STATUS, DetailSection.TIMELINE, DetailSection.AIRPORT_LINKS, DetailSection.LEGS,
            DetailSection.MAP, DetailSection.YOUR_TRIP, DetailSection.INSIGHTS, DetailSection.ALERTS,
        )
        // Once airborne the arrival forecast is the first card under the header (When to leave hides itself then).
        phase == FlightPhase.IN_AIR || phase == FlightPhase.DIVERTED -> listOf(
            DetailSection.STATUS, DetailSection.PREPARE, DetailSection.MAP, DetailSection.TIMELINE, DetailSection.LEGS, DetailSection.AIRPORT_LINKS,
            DetailSection.INSIGHTS, DetailSection.YOUR_TRIP, DetailSection.ALERTS,
        )
        phase == FlightPhase.BOARDING -> listOf(
            DetailSection.STATUS, DetailSection.TIMELINE, DetailSection.AIRPORT_LINKS, DetailSection.LEGS, DetailSection.AIRPORT_HEALTH,
            DetailSection.MAP, DetailSection.INSIGHTS, DetailSection.YOUR_TRIP, DetailSection.ALERTS,
        )
        phase == FlightPhase.LANDED -> listOf(
            DetailSection.STATUS, DetailSection.TIMELINE, DetailSection.LEGS, DetailSection.MAP, DetailSection.YOUR_TRIP,
            DetailSection.INSIGHTS, DetailSection.ALERTS,
        )
        else -> listOf(
            DetailSection.STATUS, DetailSection.CHECKIN, DetailSection.TIMELINE, DetailSection.LEGS, DetailSection.PREPARE,
            DetailSection.AIRPORT_HEALTH, DetailSection.MAP, DetailSection.AIRPORT_LINKS, DetailSection.INSIGHTS,
            DetailSection.YOUR_TRIP, DetailSection.ALERTS,
        )
    }
}
