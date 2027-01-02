package app.flytrack.feature.intel

import app.flytrack.core.model.Airport
import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.time.RelativeDay
import app.flytrack.core.time.RelativeTime
import app.flytrack.core.time.RelativeUnit
import app.flytrack.feature.intel.TimelineGroupKind.AT_ARRIVAL
import app.flytrack.feature.intel.TimelineGroupKind.AT_DEPARTURE
import app.flytrack.feature.intel.TimelineGroupKind.BEFORE_YOU_FLY
import app.flytrack.feature.intel.TimelineGroupKind.CANCELLED
import app.flytrack.feature.intel.TimelineGroupKind.IN_THE_AIR
import app.flytrack.feature.intel.TimelineGroupState.DONE
import app.flytrack.feature.intel.TimelineGroupState.LATER
import app.flytrack.feature.intel.TimelineGroupState.NEXT
import app.flytrack.feature.intel.TimelineGroupState.NOW
import app.flytrack.feature.intel.TimelineState.CURRENT
import app.flytrack.testing.TestData
import kotlinx.datetime.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Instant

/** docs/UI_LIVELY_SPEC.md section 9, cases T1-T9 (same cases as iOS UILivelyTests). */
class TimelineTreeTest {
    private val bek = Airport("BEK", "Bareilly Airport", "Bareilly", "Asia/Kolkata", 28.4221, 79.4508)

    /** F0: 6E 331 BLR -> BEK on 12 Dec, 10:20 -> 13:10 (estimated 13:20). */
    private fun f0(status: FlightStatus = FlightStatus.SCHEDULED, depGate: String? = null, baggageBelt: String? = null, actArr: Instant? = null): Flight =
        TestData.flight(
            id = "f1", flightNumber = "331", flightDate = LocalDate.parse("2026-12-12"),
            depAirport = TestData.BLR, arrAirport = bek, status = status,
            schedDep = Instant.parse("2026-12-12T04:50:00Z"),
            schedArr = Instant.parse("2026-12-12T07:40:00Z"),
            estArr = Instant.parse("2026-12-12T07:50:00Z"),
            actArr = actArr,
            depTerminal = "1", arrTerminal = null, depGate = depGate, baggageBelt = baggageBelt,
        )

    private fun at(s: String) = Instant.parse(s)

    /** The server-like F0 items; [states] overrides the state (and optionally time / detail) per key. */
    private fun items(
        states: Map<TimelineKey, TimelineState> = emptyMap(),
        times: Map<TimelineKey, Instant?> = emptyMap(),
        details: Map<TimelineKey, TimelineDetail> = emptyMap(),
        without: Set<TimelineKey> = emptySet(),
        extra: List<TimelineStep> = emptyList(),
    ): List<TimelineStep> {
        val base = listOf(
            TimelineStep(TimelineKey.SCHEDULED, at("2026-12-12T04:50:00Z"), CURRENT, null),
            TimelineStep(TimelineKey.CHECKIN_OPEN, at("2026-12-10T04:50:00Z"), TimelineState.NEXT, TimelineDetail(closesAt = at("2026-12-12T03:50:00Z"))),
            TimelineStep(TimelineKey.GATE_ASSIGNED, null, TimelineState.NEXT, null),
            TimelineStep(TimelineKey.BOARDING, null, TimelineState.NEXT, null),
            TimelineStep(TimelineKey.GATE_CLOSED, null, TimelineState.NEXT, null),
            TimelineStep(TimelineKey.PUSHBACK, at("2026-12-12T04:50:00Z"), TimelineState.NEXT, null),
            TimelineStep(TimelineKey.TAKEOFF, null, TimelineState.NEXT, null),
            TimelineStep(TimelineKey.LANDING, at("2026-12-12T07:50:00Z"), TimelineState.NEXT, TimelineDetail(delayMin = 10)),
            TimelineStep(TimelineKey.AT_GATE, null, TimelineState.NEXT, null),
            TimelineStep(TimelineKey.BELT, null, TimelineState.NEXT, null),
        )
        return (base.filter { it.key !in without } + extra).map { step ->
            step.copy(
                state = states[step.key] ?: step.state,
                at = if (times.containsKey(step.key)) times[step.key] else step.at,
                detail = details[step.key] ?: step.detail,
            )
        }.sortedBy { it.key.ordinal }
    }

    private fun tree(flight: Flight, steps: List<TimelineStep>, now: Instant): TimelineTreeUiModel =
        timelineTree(steps.toTimelineUi(flight.depTz, flight.arrTz, flight.flightDate)!!, flight, now)

    private fun TimelineTreeUiModel.group(kind: TimelineGroupKind) = groups.single { it.kind == kind }

    private fun done(vararg keys: TimelineKey) = keys.associateWith { TimelineState.DONE }

    @Test
    fun `T1 eleven days out only before-you-fly is open and says check-in opens on 10 Dec`() {
        val t = tree(f0(), items(), at("2026-12-01T06:00:00Z"))

        assertEquals(listOf(BEFORE_YOU_FLY, AT_DEPARTURE, IN_THE_AIR, AT_ARRIVAL), t.groups.map { it.kind })
        assertEquals(listOf(NEXT, LATER, LATER, LATER), t.groups.map { it.state })
        assertTrue("no scheduled row", t.groups.flatMap { it.rows }.none { it.key == TimelineKey.SCHEDULED })

        val checkin = t.group(BEFORE_YOU_FLY).summary as TimelineSummary.CheckinOpens
        assertEquals("10:20", checkin.time.time)
        assertEquals(LocalDate.parse("2026-12-10"), checkin.time.date)
        assertTrue(checkin.time.showsDate)
        assertEquals(RelativeDay.InDays(9), checkin.day)

        assertEquals(TimelineSummary.GateUnknown("1"), t.group(AT_DEPARTURE).summary)
        val planned = t.group(IN_THE_AIR).summary as TimelineSummary.Planned
        assertEquals("10:20", planned.departs?.time)
        assertEquals("13:20", planned.lands?.time)
        assertEquals(10, planned.arrivalDelayMin)
        assertEquals(TimelineSummary.BeltAfterLanding, t.group(AT_ARRIVAL).summary)
        assertEquals(BEFORE_YOU_FLY, t.autoExpanded)
        assertEquals(listOf(0 to 1, 0 to 3, 0 to 3, 0 to 2), t.groups.map { it.doneCount to it.total })
    }

    @Test
    fun `T1 the check-in row shows its date and the closing note shows its own`() {
        val t = tree(f0(), items(), at("2026-12-01T06:00:00Z"))
        val row = t.group(BEFORE_YOU_FLY).rows.single()
        assertEquals(-2, row.time?.dayOffset)
        val closes = row.facts.filterIsInstance<TimelineFact.CheckinCloses>().single().time
        assertEquals("09:20", closes.time)
        assertTrue("differs from the row's 10 Dec", closes.showsDate)
    }

    @Test
    fun `check-in closed once the close has passed while the status still says check-in`() {
        val t = tree(
            f0(status = FlightStatus.CHECK_IN),
            items(states = done(TimelineKey.SCHEDULED) + (TimelineKey.CHECKIN_OPEN to CURRENT)),
            at("2026-12-12T04:00:00Z"),
        )
        assertEquals(TimelineSummary.CheckinClosed, t.group(BEFORE_YOU_FLY).summary)
    }

    @Test
    fun `T2 check-in open, departure in three hours opens at-departure`() {
        val t = tree(
            f0(status = FlightStatus.CHECK_IN),
            items(states = done(TimelineKey.SCHEDULED) + (TimelineKey.CHECKIN_OPEN to CURRENT)),
            at("2026-12-12T01:50:00Z"),
        )
        val before = t.group(BEFORE_YOU_FLY)
        assertEquals(NOW, before.state)
        val open = before.summary as TimelineSummary.CheckinOpen
        assertEquals("09:20", open.closes?.time)
        assertEquals(LocalDate.parse("2026-12-12"), open.closes?.date)
        assertTrue(open.closes!!.showsDate)
        assertFalse("today at the airport: the summary shows the clock only", open.closes!!.relativeToToday(at("2026-12-12T01:50:00Z")).showsDate)
        assertEquals(AT_DEPARTURE, t.autoExpanded)
    }

    @Test
    fun `T3 boarding at gate 14`() {
        val t = tree(
            f0(status = FlightStatus.BOARDING, depGate = "14"),
            items(states = done(TimelineKey.SCHEDULED, TimelineKey.CHECKIN_OPEN, TimelineKey.GATE_ASSIGNED) + (TimelineKey.BOARDING to CURRENT)),
            at("2026-12-12T04:20:00Z"),
        )
        assertEquals(DONE, t.group(BEFORE_YOU_FLY).state)
        assertEquals(TimelineSummary.CheckinOpened, t.group(BEFORE_YOU_FLY).summary)
        assertEquals(NOW, t.group(AT_DEPARTURE).state)
        assertEquals(TimelineSummary.Boarding("14"), t.group(AT_DEPARTURE).summary)
        assertEquals(AT_DEPARTURE, t.autoExpanded)
        assertEquals(AT_DEPARTURE, t.pulsingGroup(f0(status = FlightStatus.BOARDING, depGate = "14"), at("2026-12-12T04:20:00Z")))
    }

    @Test
    fun `T4 in the air, landing in about an hour`() {
        val flight = f0(status = FlightStatus.EN_ROUTE)
        val t = tree(
            flight,
            items(
                states = done(
                    TimelineKey.SCHEDULED, TimelineKey.CHECKIN_OPEN, TimelineKey.GATE_ASSIGNED, TimelineKey.BOARDING,
                    TimelineKey.GATE_CLOSED, TimelineKey.PUSHBACK, TimelineKey.TAKEOFF,
                ),
                times = mapOf(TimelineKey.TAKEOFF to at("2026-12-12T05:00:00Z")),
            ),
            at("2026-12-12T06:00:00Z"),
        )
        val air = t.group(IN_THE_AIR)
        assertEquals(NOW, air.state)
        val overdue = tree(flight, items(states = done(TimelineKey.TAKEOFF)), at("2026-12-12T15:00:00Z"))
        assertEquals(TimelineSummary.ArrivalUnconfirmed, overdue.group(IN_THE_AIR).summary)
        val inAir = air.summary as TimelineSummary.InAir
        assertEquals(RelativeTime(1, RelativeUnit.HOURS, isPast = false), inAir.landsIn)
        assertEquals("13:20", inAir.landing?.time)
        assertEquals(DONE, t.group(BEFORE_YOU_FLY).state)
        assertEquals(DONE, t.group(AT_DEPARTURE).state)
        assertEquals(NEXT, t.group(AT_ARRIVAL).state)
        assertEquals(IN_THE_AIR, t.autoExpanded)
    }

    private fun landedItems(belt: TimelineStep? = null) = items(
        states = done(
            TimelineKey.SCHEDULED, TimelineKey.CHECKIN_OPEN, TimelineKey.GATE_ASSIGNED, TimelineKey.BOARDING,
            TimelineKey.GATE_CLOSED, TimelineKey.PUSHBACK, TimelineKey.TAKEOFF, TimelineKey.LANDING,
        ) + (TimelineKey.AT_GATE to CURRENT),
        times = mapOf(
            TimelineKey.TAKEOFF to at("2026-12-12T05:00:00Z"),
            TimelineKey.LANDING to at("2026-12-12T07:52:00Z"),
            TimelineKey.AT_GATE to at("2026-12-12T07:58:00Z"),
        ),
        without = if (belt != null) setOf(TimelineKey.BELT) else emptySet(),
        extra = listOfNotNull(belt),
    )

    @Test
    fun `T5 at the gate, no belt yet`() {
        val flight = f0(status = FlightStatus.LANDED, actArr = at("2026-12-12T07:52:00Z"))
        val t = tree(flight, landedItems(), at("2026-12-12T08:00:00Z"))
        val arrival = t.group(AT_ARRIVAL)
        assertEquals(NOW, arrival.state)
        val arrived = arrival.summary as TimelineSummary.Arrived
        assertEquals("13:28", arrived.atGate?.time)
        assertNull(arrived.belt)
        val air = t.group(IN_THE_AIR)
        assertEquals(DONE, air.state)
        assertEquals("13:22", (air.summary as TimelineSummary.Flown).landing?.time)
        assertEquals(AT_ARRIVAL, t.autoExpanded)
        assertEquals(AT_ARRIVAL, t.pulsingGroup(flight, at("2026-12-12T08:00:00Z")))
    }

    @Test
    fun `T6 the belt from the belt row`() {
        val flight = f0(status = FlightStatus.LANDED, actArr = at("2026-12-12T07:52:00Z"))
        val belt = TimelineStep(TimelineKey.BELT, at("2026-12-12T08:00:00Z"), CURRENT, TimelineDetail(belt = "4"))
        val t = tree(flight, landedItems(belt), at("2026-12-12T08:00:00Z"))
        val arrived = t.group(AT_ARRIVAL).summary as TimelineSummary.Arrived
        assertEquals("13:28", arrived.atGate?.time)
        assertEquals("4", arrived.belt)
    }

    @Test
    fun `T6 or from the flight row`() {
        val flight = f0(status = FlightStatus.LANDED, actArr = at("2026-12-12T07:52:00Z"), baggageBelt = "4")
        val t = tree(flight, landedItems(), at("2026-12-12T08:00:00Z"))
        assertEquals("4", (t.group(AT_ARRIVAL).summary as TimelineSummary.Arrived).belt)
    }

    @Test
    fun `T7 cancelled keeps only the reached stages and the cancellation`() {
        val steps = listOf(
            TimelineStep(TimelineKey.SCHEDULED, at("2026-12-12T04:50:00Z"), TimelineState.DONE, null),
            TimelineStep(TimelineKey.CHECKIN_OPEN, at("2026-12-10T04:50:00Z"), TimelineState.DONE, null),
            TimelineStep(TimelineKey.GATE_ASSIGNED, null, TimelineState.NEXT, null),
            TimelineStep(TimelineKey.CANCELLED, null, CURRENT, null),
        )
        val t = tree(f0(status = FlightStatus.CANCELLED), steps, at("2026-12-11T06:00:00Z"))
        assertEquals(listOf(BEFORE_YOU_FLY to DONE, CANCELLED to NOW), t.groups.map { it.kind to it.state })
        assertEquals(TimelineSummary.Cancelled, t.group(CANCELLED).summary)
        assertEquals(CANCELLED, t.autoExpanded)
    }

    @Test
    fun `T8 diverted to Lucknow`() {
        val diverted = TimelineStep(TimelineKey.DIVERTED, null, CURRENT, TimelineDetail(fromArr = "BEK", toArr = "LKO"))
        val t = tree(
            f0(status = FlightStatus.DIVERTED),
            items(
                states = done(
                    TimelineKey.SCHEDULED, TimelineKey.CHECKIN_OPEN, TimelineKey.GATE_ASSIGNED, TimelineKey.BOARDING,
                    TimelineKey.GATE_CLOSED, TimelineKey.PUSHBACK, TimelineKey.TAKEOFF,
                ),
                extra = listOf(diverted),
            ),
            at("2026-12-12T06:30:00Z"),
        )
        assertEquals(NOW, t.group(IN_THE_AIR).state)
        assertEquals(TimelineSummary.Diverted("LKO"), t.group(IN_THE_AIR).summary)
        assertEquals(IN_THE_AIR, t.autoExpanded)
    }

    @Test
    fun `T9 without a check-in step there is no before-you-fly group`() {
        val t = tree(f0(), items(without = setOf(TimelineKey.CHECKIN_OPEN)), at("2026-12-01T06:00:00Z"))
        assertTrue(t.groups.none { it.kind == BEFORE_YOU_FLY })
        assertEquals(AT_DEPARTURE, t.autoExpanded)
    }

    @Test
    fun `every key except scheduled belongs to one group`() {
        TimelineKey.entries.forEach { key ->
            if (key == TimelineKey.SCHEDULED) assertNull(key.groupKind()) else assertTrue(key.name, key.groupKind() != null)
        }
    }
}
