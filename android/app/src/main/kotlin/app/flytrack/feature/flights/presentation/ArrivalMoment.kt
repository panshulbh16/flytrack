package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightStatus
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

// The landed / baggage-belt moment (docs/UI_LIVELY_SPEC.md section 6): from touchdown until a while after
// the aircraft reaches the gate, the flight's hero shows the belt in big type. Pure, no android.* types.

/**
 * What the arrival hero is built from.
 * @property landedAt touchdown: actual arrival, else (status landed/arrived) the estimate, else the schedule
 * @property onBlockAt the aircraft reached the gate. The Android flight model has no on-block column, so this
 *   is null there and the window falls back to [ARRIVAL_WINDOW_AFTER_LANDING] (spec open issue O2)
 * @property excluded cancelled or diverted: no arrival moment
 */
data class ArrivalInputs(
    val landedAt: Instant?,
    val onBlockAt: Instant?,
    val atGate: Boolean,
    val belt: String?,
    val beltIsNew: Boolean,
    val arrTerminal: String?,
    val excluded: Boolean,
)

/** The arrival hero's state. */
sealed interface ArrivalMoment {
    data object None : ArrivalMoment

    /** Landed, not at the gate yet, no belt. */
    data class Taxiing(val landedAt: Instant) : ArrivalMoment

    /** At the gate, belt not announced; [bagsExpectedAt] = on-block + 10 min when on-block is known. */
    data class AwaitingBelt(val landedAt: Instant, val bagsExpectedAt: Instant?) : ArrivalMoment

    /** The belt is known. */
    data class Belt(val belt: String, val terminal: String?, val isNew: Boolean, val landedAt: Instant) : ArrivalMoment
}

/** Bags usually reach the belt this long after on-block. */
val ARRIVAL_BAGS_DELAY: Duration = 10.minutes

/** The moment lasts this long after on-block... */
val ARRIVAL_WINDOW_AFTER_ON_BLOCK: Duration = 45.minutes

/** ...or, without an on-block time, this long after touchdown. */
val ARRIVAL_WINDOW_AFTER_LANDING: Duration = 60.minutes

fun arrivalMoment(input: ArrivalInputs, now: Instant): ArrivalMoment {
    val landedAt = input.landedAt
    if (input.excluded || landedAt == null || now < landedAt) return ArrivalMoment.None
    val end = input.onBlockAt?.let { it + ARRIVAL_WINDOW_AFTER_ON_BLOCK } ?: (landedAt + ARRIVAL_WINDOW_AFTER_LANDING)
    if (now >= end) return ArrivalMoment.None
    val belt = input.belt?.trim()?.takeIf { it.isNotEmpty() }
    return when {
        belt != null -> ArrivalMoment.Belt(belt, input.arrTerminal?.trim()?.takeIf { it.isNotEmpty() }, input.beltIsNew, landedAt)
        input.atGate -> ArrivalMoment.AwaitingBelt(landedAt, input.onBlockAt?.let { it + ARRIVAL_BAGS_DELAY })
        else -> ArrivalMoment.Taxiing(landedAt)
    }
}

/** [newFields] from [FlightChangeTracker]: a belt that just appeared plays the reveal. */
fun Flight.arrivalInputs(newFields: Set<FlightField> = emptySet()): ArrivalInputs {
    val landedStatus = status == FlightStatus.LANDED || status == FlightStatus.ARRIVED
    return ArrivalInputs(
        landedAt = actArr ?: if (landedStatus) estArr ?: schedArr else null,
        onBlockAt = null,
        atGate = status == FlightStatus.ARRIVED,
        belt = valueOf(FlightField.BAGGAGE_BELT),
        beltIsNew = FlightField.BAGGAGE_BELT in newFields,
        arrTerminal = valueOf(FlightField.ARR_TERMINAL),
        excluded = status == FlightStatus.CANCELLED || status == FlightStatus.DIVERTED,
    )
}

/** Shortcut used by the card mapper, the timeline tree and the detail screen. */
fun Flight.arrivalMoment(now: Instant, newFields: Set<FlightField> = emptySet()): ArrivalMoment =
    arrivalMoment(arrivalInputs(newFields), now)
