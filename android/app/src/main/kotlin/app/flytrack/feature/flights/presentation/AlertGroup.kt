package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.AlertType
import app.flytrack.core.model.TrackedFlight

/**
 * The per-flight alert switches. The backend stores one boolean per event type in
 * `user_flights.notify_prefs` (keys = [AlertType.wire]; only an explicit `false` mutes), which is
 * too fine-grained for a settings list, so each switch covers the event types of one topic.
 * Every [AlertType] belongs to exactly one group (checked by a unit test).
 */
enum class AlertGroup(val types: List<AlertType>, val journey: AlertJourney) {
    DELAYS(listOf(AlertType.DELAY, AlertType.DELAY_REDUCED, AlertType.SCHEDULE_CHANGE), AlertJourney.BEFORE_YOU_FLY),
    GATE(listOf(AlertType.GATE_ASSIGNED, AlertType.GATE_CHANGE, AlertType.TERMINAL_CHANGE), AlertJourney.BEFORE_YOU_FLY),
    BOARDING(listOf(AlertType.BOARDING, AlertType.GATE_CLOSED), AlertJourney.BEFORE_YOU_FLY),
    TAKEOFF_AND_LANDING(listOf(AlertType.DEPARTED, AlertType.TAKEOFF, AlertType.LANDED, AlertType.AT_GATE), AlertJourney.IN_THE_AIR),
    BAGGAGE(listOf(AlertType.BELT_ASSIGNED, AlertType.BELT_CHANGE), AlertJourney.AFTER_LANDING),
    DISRUPTION(listOf(AlertType.CANCELLED, AlertType.DIVERTED, AlertType.REINSTATED, AlertType.DIVERTED_DEST), AlertJourney.DISRUPTIONS),
    CHECK_IN(listOf(AlertType.CHECKIN_OPEN, AlertType.CHECKIN_CLOSING), AlertJourney.BEFORE_YOU_FLY),
    /** Fog and low visibility at either airport (free). */
    WEATHER(listOf(AlertType.FOG_ALERT), AlertJourney.DISRUPTIONS),
    INBOUND_AIRCRAFT(listOf(AlertType.INBOUND_LATE), AlertJourney.PRO),

    /** P3: the airline swapped the aircraft before departure (Pro). */
    AIRCRAFT_SWAP(listOf(AlertType.AIRCRAFT_SWAP), AlertJourney.PRO),

    /** P3: the connection from this flight is at risk (Pro). */
    CONNECTIONS(listOf(AlertType.CONNECTION_AT_RISK), AlertJourney.PRO);

    /** Every alert of the group is critical (always makes a sound), e.g. the baggage belt. */
    val alwaysSounds: Boolean get() = types.all { it.critical }

    /** The server sends these alerts to Pro users only. */
    val proOnly: Boolean get() = types.all { it.proOnly }

    /** The `notify_prefs` entries that switch the whole group on or off. */
    fun prefs(enabled: Boolean): Map<AlertType, Boolean> = types.associateWith { enabled }

    /** On while at least one of the group's alerts is still sent. */
    fun isEnabled(tracking: TrackedFlight): Boolean = types.any { tracking.notifies(it) }
}

/**
 * One alert switch.
 * @property locked a Pro-only alert shown to a free user: visible, but it cannot be switched
 */
data class AlertToggleUiModel(
    val group: AlertGroup,
    val enabled: Boolean,
    val locked: Boolean = false,
)

/** Where in the trip an alert group matters; Settings and the per-flight card caption the switches by it. Listed in display order. */
enum class AlertJourney {
    BEFORE_YOU_FLY, IN_THE_AIR, AFTER_LANDING, DISRUPTIONS, PRO;

    /** The groups of this journey in display order (spec 7.4; same order as iOS `AlertJourney.groups`). */
    val groups: List<AlertGroup>
        get() = when (this) {
            BEFORE_YOU_FLY -> listOf(AlertGroup.CHECK_IN, AlertGroup.GATE, AlertGroup.BOARDING, AlertGroup.DELAYS)
            IN_THE_AIR -> listOf(AlertGroup.TAKEOFF_AND_LANDING)
            AFTER_LANDING -> listOf(AlertGroup.BAGGAGE)
            DISRUPTIONS -> listOf(AlertGroup.DISRUPTION, AlertGroup.WEATHER)
            PRO -> listOf(AlertGroup.INBOUND_AIRCRAFT, AlertGroup.AIRCRAFT_SWAP, AlertGroup.CONNECTIONS)
        }
}

/** The switches grouped by [AlertJourney], journeys in order, switches in [AlertJourney.groups] order; empty journeys left out. */
fun List<AlertToggleUiModel>.byJourney(): List<Pair<AlertJourney, List<AlertToggleUiModel>>> =
    AlertJourney.entries.mapNotNull { journey ->
        journey.groups.mapNotNull { group -> firstOrNull { it.group == group } }.takeIf { it.isNotEmpty() }?.let { journey to it }
    }
