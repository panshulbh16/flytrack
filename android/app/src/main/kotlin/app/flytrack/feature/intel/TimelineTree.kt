package app.flytrack.feature.intel

import app.flytrack.core.estimate.arrivalUnconfirmed
import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightPhase
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.model.arrivalDelayMinutes
import app.flytrack.core.model.bestDeparture
import app.flytrack.core.model.phase
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.core.time.MilestoneTime
import app.flytrack.core.time.RelativeDay
import app.flytrack.core.time.RelativeTime
import app.flytrack.core.time.relativeDay
import app.flytrack.core.time.relativeTime
import app.flytrack.feature.flights.presentation.ArrivalMoment
import app.flytrack.feature.flights.presentation.arrivalMoment
import kotlin.time.Duration.Companion.hours
import kotlin.time.Instant

// The collapsible timeline tree (docs/UI_LIVELY_SPEC.md section 4): the flat milestone list grouped into
// four journey stages, each with a one-line summary and a state. Pure, no android.* types; the composables
// only word the typed summaries.

enum class TimelineGroupKind { BEFORE_YOU_FLY, AT_DEPARTURE, IN_THE_AIR, AT_ARRIVAL, CANCELLED }

enum class TimelineGroupState { DONE, NOW, NEXT, LATER }

/** The one-line summary on a group header, shown even when the group is collapsed. */
sealed interface TimelineSummary {
    data class CheckinOpen(val closes: MilestoneTime?) : TimelineSummary
    data object CheckinOpened : TimelineSummary

    /** The row is still current (status check_in) but the web check-in close has passed. */
    data object CheckinClosed : TimelineSummary
    data class CheckinOpens(val time: MilestoneTime, val day: RelativeDay) : TimelineSummary
    data object CheckinUnknown : TimelineSummary

    data class GateClosed(val gate: String?) : TimelineSummary
    data class Boarding(val gate: String?) : TimelineSummary
    data class Gate(val gate: String, val terminal: String?) : TimelineSummary
    data class GateUnknown(val terminal: String?) : TimelineSummary

    data class Diverted(val to: String?) : TimelineSummary
    data class Flown(val takeoff: MilestoneTime?, val landing: MilestoneTime?) : TimelineSummary
    data object ArrivalUnconfirmed : TimelineSummary
    data class InAir(val landsIn: RelativeTime?, val landing: MilestoneTime?) : TimelineSummary

    /** [arrivalDelayMin]: > 0 late, < 0 early; null when unknown. */
    data class Planned(val departs: MilestoneTime?, val lands: MilestoneTime?, val arrivalDelayMin: Int?) : TimelineSummary

    data class Arrived(val atGate: MilestoneTime?, val belt: String?) : TimelineSummary
    data object BeltPending : TimelineSummary
    data object BeltAfterLanding : TimelineSummary

    data object Cancelled : TimelineSummary
}

/**
 * One group of the tree.
 * @property rows children in server order (never the "scheduled" row)
 * @property doneCount children in state done; [total] all children
 */
data class TimelineGroupUiModel(
    val kind: TimelineGroupKind,
    val state: TimelineGroupState,
    val rows: List<TimelineRowUiModel>,
    val summary: TimelineSummary,
    val doneCount: Int,
    val total: Int,
)

/** [autoExpanded]: the one group that opens by itself for the flight's current phase. */
data class TimelineTreeUiModel(
    val groups: List<TimelineGroupUiModel>,
    val autoExpanded: TimelineGroupKind?,
)

fun TimelineKey.groupKind(): TimelineGroupKind? = when (this) {
    TimelineKey.SCHEDULED -> null
    TimelineKey.CHECKIN_OPEN -> TimelineGroupKind.BEFORE_YOU_FLY
    TimelineKey.GATE_ASSIGNED, TimelineKey.BOARDING, TimelineKey.GATE_CLOSED -> TimelineGroupKind.AT_DEPARTURE
    TimelineKey.PUSHBACK, TimelineKey.TAKEOFF, TimelineKey.DIVERTED, TimelineKey.LANDING -> TimelineGroupKind.IN_THE_AIR
    TimelineKey.AT_GATE, TimelineKey.BELT -> TimelineGroupKind.AT_ARRIVAL
    TimelineKey.CANCELLED -> TimelineGroupKind.CANCELLED
}

/** Departure closer than this opens "At {city}" instead of "Before you fly". */
private val DEPARTURE_SOON = 24.hours

fun timelineTree(timeline: TimelineUiModel, flight: Flight, now: Instant): TimelineTreeUiModel {
    val byKind = timeline.rows
        .mapNotNull { row -> row.key.groupKind()?.let { it to row } }
        .groupBy({ it.first }, { it.second })
    val cancelled = byKind.containsKey(TimelineGroupKind.CANCELLED)
    val kinds = TimelineGroupKind.entries
        .filter { it != TimelineGroupKind.CANCELLED && byKind[it].orEmpty().isNotEmpty() }
        // A cancelled flight keeps only the stages it actually reached.
        .filter { !cancelled || byKind.getValue(it).any { row -> row.state == TimelineState.DONE } }
        .let { if (cancelled) it + TimelineGroupKind.CANCELLED else it }

    val states = groupStates(kinds.map { byKind.getValue(it) })
    val groups = kinds.mapIndexed { index, kind ->
        val rows = byKind.getValue(kind)
        TimelineGroupUiModel(
            kind = kind,
            state = if (kind == TimelineGroupKind.CANCELLED) TimelineGroupState.NOW else states[index],
            rows = rows,
            summary = summaryOf(kind, rows, flight, now),
            doneCount = rows.count { it.state == TimelineState.DONE },
            total = rows.size,
        )
    }
    return TimelineTreeUiModel(groups, autoExpanded(groups, flight, now))
}

private fun TimelineRowUiModel.reached() = state != TimelineState.NEXT

private fun groupStates(groups: List<List<TimelineRowUiModel>>): List<TimelineGroupState> {
    val anyCurrent = groups.any { rows -> rows.any { it.state == TimelineState.CURRENT } }
    var nextGiven = false
    return groups.mapIndexed { index, rows ->
        val laterReached = groups.drop(index + 1).any { later -> later.any { it.reached() } }
        val allDone = rows.all { it.state == TimelineState.DONE }
        val partlyDone = rows.any { it.state == TimelineState.DONE } && !allDone
        when {
            rows.any { it.state == TimelineState.CURRENT } -> TimelineGroupState.NOW
            allDone || laterReached -> TimelineGroupState.DONE
            // The server marks the latest milestone "current"; when it sent none, the stage that is under way
            // (some steps done, some not) is the one happening now.
            // The stage after it is still "next" (spec 4.1 rule 3), as on iOS.
            !anyCurrent && partlyDone -> TimelineGroupState.NOW
            !nextGiven -> TimelineGroupState.NEXT.also { nextGiven = true }
            else -> TimelineGroupState.LATER
        }
    }
}

private fun List<TimelineRowUiModel>.row(key: TimelineKey) = firstOrNull { it.key == key }

private fun summaryOf(kind: TimelineGroupKind, rows: List<TimelineRowUiModel>, flight: Flight, now: Instant): TimelineSummary = when (kind) {
    TimelineGroupKind.BEFORE_YOU_FLY -> {
        val checkin = rows.row(TimelineKey.CHECKIN_OPEN)
        val time = checkin?.time
        when {
            checkin?.state == TimelineState.CURRENT -> {
                val closes = checkin.facts.filterIsInstance<TimelineFact.CheckinCloses>().firstOrNull()?.time
                if (closes != null && closes.instant <= now) TimelineSummary.CheckinClosed else TimelineSummary.CheckinOpen(closes)
            }
            checkin?.state == TimelineState.DONE -> TimelineSummary.CheckinOpened
            time != null -> TimelineSummary.CheckinOpens(time, relativeDay(time.date, FlightTimeFormat.localDate(now, time.zone)))
            else -> TimelineSummary.CheckinUnknown
        }
    }
    TimelineGroupKind.AT_DEPARTURE -> {
        val depGate = flight.depGate?.trim()?.takeIf { it.isNotEmpty() }
        val terminal = flight.depTerminal?.trim()?.takeIf { it.isNotEmpty() }
        val gateClosed = rows.row(TimelineKey.GATE_CLOSED)
        val boarding = rows.row(TimelineKey.BOARDING)
        // The live flight gate first, then any gate a step reported (same order as iOS).
        val gate = depGate ?: rows.firstNotNullOfOrNull { it.gateFact() }
        when {
            gateClosed != null && gateClosed.reached() -> TimelineSummary.GateClosed(gate)
            boarding?.state == TimelineState.CURRENT -> TimelineSummary.Boarding(gate)
            depGate != null -> TimelineSummary.Gate(depGate, terminal)
            else -> TimelineSummary.GateUnknown(terminal)
        }
    }
    TimelineGroupKind.IN_THE_AIR -> {
        val diverted = rows.row(TimelineKey.DIVERTED)
        val takeoff = rows.row(TimelineKey.TAKEOFF)
        val pushback = rows.row(TimelineKey.PUSHBACK)
        val landing = rows.row(TimelineKey.LANDING)
        val departs = takeoff?.time ?: pushback?.time
        when {
            diverted != null -> TimelineSummary.Diverted(diverted.facts.filterIsInstance<TimelineFact.Diverted>().firstOrNull()?.to)
            landing != null && landing.reached() -> TimelineSummary.Flown(departs, landing.time)
            flight.arrivalUnconfirmed(now) -> TimelineSummary.ArrivalUnconfirmed
            (takeoff?.reached() == true || pushback?.reached() == true) ->
                TimelineSummary.InAir(landing?.time?.instant?.takeIf { it > now }?.let { relativeTime(it, now) }, landing?.time)
            else -> TimelineSummary.Planned(
                departs = departs,
                lands = landing?.time,
                arrivalDelayMin = landing?.facts?.filterIsInstance<TimelineFact.Delay>()?.firstOrNull()?.minutes ?: flight.arrivalDelayMinutes,
            )
        }
    }
    TimelineGroupKind.AT_ARRIVAL -> {
        val atGate = rows.row(TimelineKey.AT_GATE)
        val belt = rows.row(TimelineKey.BELT)?.facts?.filterIsInstance<TimelineFact.Belt>()?.firstOrNull()?.belt
            ?: flight.baggageBelt?.trim()?.takeIf { it.isNotEmpty() }
        val landed = flight.phase == FlightPhase.LANDED || flight.actArr != null
        when {
            atGate?.reached() == true || belt != null -> TimelineSummary.Arrived(atGate?.takeIf { it.reached() }?.time, belt)
            landed -> TimelineSummary.BeltPending
            else -> TimelineSummary.BeltAfterLanding
        }
    }
    TimelineGroupKind.CANCELLED -> TimelineSummary.Cancelled
}

private fun TimelineRowUiModel.gateFact(): String? = facts.firstNotNullOfOrNull { (it as? TimelineFact.Gate)?.gate }

private fun autoExpanded(groups: List<TimelineGroupUiModel>, flight: Flight, now: Instant): TimelineGroupKind? {
    if (groups.isEmpty()) return null
    val phase = flight.phase
    val wanted = when {
        groups.any { it.kind == TimelineGroupKind.CANCELLED } -> TimelineGroupKind.CANCELLED
        flight.status == FlightStatus.DIVERTED -> TimelineGroupKind.IN_THE_AIR
        phase == FlightPhase.LANDED || flight.arrivalMoment(now) != ArrivalMoment.None -> TimelineGroupKind.AT_ARRIVAL
        phase == FlightPhase.IN_AIR -> TimelineGroupKind.IN_THE_AIR
        phase == FlightPhase.BOARDING -> TimelineGroupKind.AT_DEPARTURE
        else -> {
            val dep = flight.bestDeparture
            if (dep != null && dep - now < DEPARTURE_SOON) TimelineGroupKind.AT_DEPARTURE else TimelineGroupKind.BEFORE_YOU_FLY
        }
    }
    return groups.firstOrNull { it.kind == wanted }?.kind
        ?: groups.firstOrNull { it.state == TimelineGroupState.NOW }?.kind
        ?: groups.firstOrNull { it.state == TimelineGroupState.NEXT }?.kind
        ?: groups.first().kind
}

/** The "now" stage that gets the live pulse: boarding, in the air, or the arrival window. */
fun TimelineTreeUiModel.pulsingGroup(flight: Flight, now: Instant): TimelineGroupKind? {
    val group = groups.firstOrNull { it.state == TimelineGroupState.NOW } ?: return null
    return when (group.kind) {
        TimelineGroupKind.AT_DEPARTURE, TimelineGroupKind.IN_THE_AIR -> group.kind
        TimelineGroupKind.AT_ARRIVAL -> group.kind.takeIf { flight.arrivalMoment(now) != ArrivalMoment.None }
        else -> null
    }
}
