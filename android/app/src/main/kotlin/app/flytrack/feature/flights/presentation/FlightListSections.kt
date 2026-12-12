package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightPhase
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.model.TrackedFlightDetails
import app.flytrack.core.model.bestArrival
import app.flytrack.core.model.bestDeparture
import app.flytrack.core.model.hasLanded
import app.flytrack.core.model.phase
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

/**
 * The home list, grouped as on iOS: "Today", "Upcoming flights", "Past flights". The [next] flight is shown once, as
 * the hero, first in its own section ([nextIsToday]); it is never repeated in [today] or [upcoming].
 */
data class FlightSections(
    val next: NextFlightUiModel?,
    /** Not past and departing today, in the air or in the arrival moment ([isToday]); soonest departure first. */
    val today: List<FlightCardUiModel> = emptyList(),
    /** Every other flight that is not past, soonest departure first. */
    val upcoming: List<FlightCardUiModel>,
    /** Most recent first. */
    val past: List<FlightCardUiModel>,
    val nextIsToday: Boolean = false,
) {
    val isEmpty: Boolean get() = next == null && today.isEmpty() && upcoming.isEmpty() && past.isEmpty()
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

/**
 * True when the flight belongs under "Today": not past, and it departs today (local date at the departure airport),
 * is in the air, has landed (until it turns past), or is in its arrival moment (taxiing, waiting for or at the belt).
 */
fun Flight.isToday(now: Instant): Boolean {
    if (isPast(now)) return false
    if (phase == FlightPhase.IN_AIR || phase == FlightPhase.LANDED || arrivalMoment(now) != ArrivalMoment.None) return true
    val zone = zoneOf(depTz)
    val today = java.time.Instant.ofEpochSecond(now.epochSeconds).atZone(zone).toLocalDate()
    val day = bestDeparture?.let { java.time.Instant.ofEpochSecond(it.epochSeconds).atZone(zone).toLocalDate() }
        ?: java.time.LocalDate.parse(flightDate.toString())
    return day == today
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
    val (past, current) = tracked.partition { it.flight.isPast(now) }
    val sorted = current.sortedWith(compareBy<TrackedFlightDetails, Instant?>(nullsLast(naturalOrder())) { it.flight.bestDeparture })
    val currentCards = sorted.map { it.flight.toCardUiModel(now, newFields(it.flight)).copy(pnr = it.tracking.pnr) }
    val todayIds = sorted.filter { it.flight.isToday(now) }.mapTo(HashSet()) { it.flight.id }
    val pastCards = past
        .sortedWith(compareBy<TrackedFlightDetails, Instant?>(nullsLast(reverseOrder())) { it.flight.bestDeparture })
        .map { it.flight.toCardUiModel(now, newFields(it.flight)).copy(pnr = it.tracking.pnr) }
    val next = nextFlight(currentCards)
    val (today, upcoming) = currentCards.filter { it.flightId != next?.card?.flightId }.partition { it.flightId in todayIds }
    return FlightSections(
        next = next,
        today = today,
        upcoming = upcoming,
        past = pastCards,
        nextIsToday = next?.card?.flightId in todayIds,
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
