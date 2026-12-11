package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightPhase
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.model.TrackedFlightDetails
import app.flytrack.core.model.bestArrival
import app.flytrack.core.model.bestDeparture
import app.flytrack.core.model.hasLanded
import app.flytrack.core.time.zoneOf
import kotlin.time.Duration.Companion.hours
import kotlin.time.Instant

/**
 * The hero at the top of the list: a flight in its arrival moment (belt), else the flight in the air, else the
 * next one to take off. [countdown] is null during the arrival moment.
 */
data class NextFlightUiModel(
    val card: FlightCardUiModel,
    val countdown: Countdown?,
    val arrival: ArrivalMoment = card.arrivalMoment,
)

/** The home list, grouped. */
data class FlightSections(
    val next: NextFlightUiModel?,
    /**
     * Soonest departure first, never the [next] flight (it is shown once, as the hero). Includes flights in the
     * air and those that landed a short while ago.
     */
    val upcoming: List<FlightCardUiModel>,
    /** Most recent first. */
    val past: List<FlightCardUiModel>,
) {
    val isEmpty: Boolean get() = next == null && upcoming.isEmpty() && past.isEmpty()
}

/** A landed flight stays under "Upcoming" this long, so its baggage belt is still one glance away. */
internal val JUST_LANDED_WINDOW = 2.hours

/** Without any landing data, a flight counts as over this long after its last known arrival time. */
internal val STALE_AFTER_ARRIVAL = 12.hours

/** Used instead of [STALE_AFTER_ARRIVAL] when only a departure time is known. */
internal val STALE_AFTER_DEPARTURE = 24.hours

/** True once the journey is over for the traveller: it belongs under "Past". */
fun Flight.isPast(now: Instant): Boolean {
    val arrival = bestArrival
    val departure = bestDeparture
    return when {
        // A cancelled flight stays visible up front until the day it was meant to leave is over.
        status == FlightStatus.CANCELLED -> now >= endOfFlightDate()
        hasLanded -> arrival == null || now - arrival >= JUST_LANDED_WINDOW
        arrival != null -> now - arrival >= STALE_AFTER_ARRIVAL
        departure != null -> now - departure >= STALE_AFTER_DEPARTURE
        else -> now >= endOfFlightDate() + STALE_AFTER_ARRIVAL
    }
}

/** Midnight after the flight date at the departure airport. */
private fun Flight.endOfFlightDate(): Instant {
    val nextDay = java.time.LocalDate.parse(flightDate.toString()).plusDays(1)
    return Instant.fromEpochSeconds(nextDay.atStartOfDay(zoneOf(depTz)).toEpochSecond())
}

/**
 * Groups the tracked flights for the home list.
 * @param newFields per flight id, the fields to emphasise (see [FlightChangeTracker])
 */
fun buildFlightSections(
    tracked: List<TrackedFlightDetails>,
    now: Instant,
    newFields: (Flight) -> Set<FlightField> = { emptySet() },
): FlightSections {
    val (past, upcoming) = tracked.partition { it.flight.isPast(now) }
    val upcomingCards = upcoming
        .sortedWith(compareBy<TrackedFlightDetails, Instant?>(nullsLast(naturalOrder())) { it.flight.bestDeparture })
        .map { it.flight.toCardUiModel(now, newFields(it.flight)).copy(pnr = it.tracking.pnr) }
    val pastCards = past
        .sortedWith(compareBy<TrackedFlightDetails, Instant?>(nullsLast(reverseOrder())) { it.flight.bestDeparture })
        .map { it.flight.toCardUiModel(now, newFields(it.flight)).copy(pnr = it.tracking.pnr) }
    val next = nextFlight(upcomingCards)
    return FlightSections(
        next = next,
        upcoming = upcomingCards.filter { it.flightId != next?.card?.flightId },
        past = pastCards,
    )
}

/**
 * The hero: a flight in its arrival moment (most recent touchdown first), else a flight in the air, else the soonest
 * one with a countdown. A cancelled flight is never the hero.
 */
private fun nextFlight(upcoming: List<FlightCardUiModel>): NextFlightUiModel? {
    val candidates = upcoming.filter { it.phase != FlightPhase.CANCELLED }
    val pick = candidates.filter { it.arrivalMoment != ArrivalMoment.None }.maxByOrNull { it.arrivalMoment.landedAt() ?: Instant.DISTANT_PAST }
        ?: candidates.firstOrNull { it.phase == FlightPhase.IN_AIR }
        ?: candidates.firstOrNull { it.countdown != null }
    return pick?.let { NextFlightUiModel(card = it, countdown = it.countdown, arrival = it.arrivalMoment) }
}

private fun ArrivalMoment.landedAt(): Instant? = when (this) {
    ArrivalMoment.None -> null
    is ArrivalMoment.Taxiing -> landedAt
    is ArrivalMoment.AwaitingBelt -> landedAt
    is ArrivalMoment.Belt -> landedAt
}
