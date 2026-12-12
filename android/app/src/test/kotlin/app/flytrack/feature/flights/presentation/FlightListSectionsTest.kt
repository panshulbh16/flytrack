package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.time.RelativeDay
import app.flytrack.core.time.RelativeTime
import app.flytrack.core.time.RelativeUnit
import app.flytrack.testing.TestData
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.days
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

class FlightListSectionsTest {
    private val schedDep = Instant.parse("2026-11-25T12:55:00Z")
    private val schedArr = Instant.parse("2026-11-25T15:10:00Z")

    private fun landed(at: Instant? = schedArr) =
        TestData.flight(status = FlightStatus.LANDED, actDep = schedDep, actArr = at, schedArr = at)

    private fun sections(vararg flights: Flight, now: Instant = TestData.NOW) =
        buildFlightSections(flights.map { TestData.tracked(it) }, now)

    // ---- isPast -------------------------------------------------------------------------------

    @Test
    fun `a flight ahead or in the air is not past`() {
        assertFalse(TestData.flight().isPast(TestData.NOW))
        assertFalse(TestData.flight().isPast(schedDep + 1.hours))
        assertFalse(TestData.flight(status = FlightStatus.EN_ROUTE, actDep = schedDep).isPast(schedArr + 1.hours))
    }

    @Test
    fun `a landed flight stays up front for two hours, for the baggage belt`() {
        assertFalse(landed().isPast(schedArr + 1.hours + 59.minutes))
        assertTrue(landed().isPast(schedArr + 2.hours))
    }

    @Test
    fun `a landed flight without any arrival time is past`() {
        assertTrue(landed(at = null).isPast(TestData.NOW))
    }

    @Test
    fun `a cancelled flight stays up front until its day is over at the departure airport`() {
        val cancelled = TestData.flight(status = FlightStatus.CANCELLED)

        assertFalse(cancelled.isPast(TestData.NOW))
        // 25 Nov 23:59 in India.
        assertFalse(cancelled.isPast(Instant.parse("2026-11-25T18:29:00Z")))
        // 26 Nov 00:00 in India.
        assertTrue(cancelled.isPast(Instant.parse("2026-11-25T18:30:00Z")))
    }

    @Test
    fun `a flight that never reported a landing is past twelve hours after its arrival time`() {
        val silent = TestData.flight(status = FlightStatus.EN_ROUTE, actDep = schedDep)

        assertFalse(silent.isPast(schedArr + 11.hours))
        assertTrue(silent.isPast(schedArr + 12.hours))
    }

    @Test
    fun `with only a departure time, a day after it is past`() {
        val flight = TestData.flight(schedArr = null)

        assertFalse(flight.isPast(schedDep + 23.hours))
        assertTrue(flight.isPast(schedDep + 24.hours))
    }

    @Test
    fun `without any time, the flight date decides`() {
        val flight = TestData.flight(schedDep = null, schedArr = null)

        assertFalse(flight.isPast(Instant.parse("2026-11-26T06:00:00Z")))
        assertTrue(flight.isPast(Instant.parse("2026-11-26T06:30:00Z")))
    }

    // ---- grouping -----------------------------------------------------------------------------

    @Test
    fun `flights are grouped into upcoming, soonest first, and past, latest first`() {
        val now = schedDep - 1.hours
        val soon = TestData.flight(id = "soon")
        val later = TestData.flight(id = "later", schedDep = schedDep + 2.days, schedArr = schedArr + 2.days)
        val lastWeek = TestData.flight(
            id = "last-week", status = FlightStatus.ARRIVED,
            schedDep = schedDep - 7.days, actDep = schedDep - 7.days, schedArr = schedArr - 7.days, actArr = schedArr - 7.days,
        )
        val yesterday = TestData.flight(
            id = "yesterday", status = FlightStatus.ARRIVED,
            schedDep = schedDep - 1.days, actDep = schedDep - 1.days, schedArr = schedArr - 1.days, actArr = schedArr - 1.days,
        )

        val sections = sections(later, lastWeek, soon, yesterday, now = now)

        // The soonest is the hero and is not repeated in the list below it.
        assertEquals("soon", sections.next?.card?.flightId)
        assertEquals(listOf("later"), sections.upcoming.map { it.flightId })
        assertEquals(listOf("yesterday", "last-week"), sections.past.map { it.flightId })
        assertFalse(sections.isEmpty)
    }

    @Test
    fun `each card carries the PNR of its own tracking row`() {
        val now = schedDep - 1.hours
        val soon = TestData.flight(id = "soon")
        val later = TestData.flight(id = "later", schedDep = schedDep + 2.days, schedArr = schedArr + 2.days)
        val past = TestData.flight(
            id = "past", status = FlightStatus.ARRIVED,
            schedDep = schedDep - 1.days, actDep = schedDep - 1.days, schedArr = schedArr - 1.days, actArr = schedArr - 1.days,
        )

        val sections = buildFlightSections(
            listOf(
                TestData.tracked(later, TestData.tracking(later.id, pnr = "LATER1")),
                TestData.tracked(past, TestData.tracking(past.id, pnr = "PAST12")),
                TestData.tracked(soon, TestData.tracking(soon.id, pnr = "SOON12")),
            ),
            now,
        )

        assertEquals("SOON12", sections.next?.card?.pnr)
        assertEquals(listOf("LATER1"), sections.upcoming.map { it.pnr })
        assertEquals(listOf("PAST12"), sections.past.map { it.pnr })
    }

    @Test
    fun `no flights, no sections`() {
        val sections = sections()

        assertTrue(sections.isEmpty)
        assertNull(sections.next)
    }

    @Test
    fun `flights without a departure time go last`() {
        val untimed = TestData.flight(id = "untimed", schedDep = null, schedArr = null)
        val timed = TestData.flight(id = "timed")

        val sections = sections(untimed, timed)
        assertEquals("timed", sections.next?.card?.flightId)
        assertEquals(listOf("untimed"), sections.upcoming.map { it.flightId })
    }

    // ---- Today / Upcoming flights / Past flights (same rule as iOS) ------------------------------

    @Test
    fun `a flight that landed this morning more than two hours ago is past, not today`() {
        val landed = TestData.flight(
            id = "morning", status = FlightStatus.LANDED,
            schedDep = Instant.parse("2026-11-25T01:00:00Z"), actDep = Instant.parse("2026-11-25T01:00:00Z"),
            schedArr = Instant.parse("2026-11-25T03:00:00Z"), actArr = Instant.parse("2026-11-25T03:00:00Z"),
        )
        val now = Instant.parse("2026-11-25T06:00:00Z")

        assertFalse(landed.isToday(now))
        val sections = sections(landed, now = now)
        assertEquals(listOf("morning"), sections.past.map { it.flightId })
        assertTrue(sections.today.isEmpty())
        assertNull(sections.next)
    }

    @Test
    fun `today is the local date at the departure airport`() {
        // 25 Nov 00:30 in Delhi, still 24 Nov in UTC.
        assertTrue(TestData.flight().isToday(Instant.parse("2026-11-24T19:00:00Z")))
        // 24 Nov 23:30 in Delhi: the flight is tomorrow.
        assertFalse(TestData.flight().isToday(Instant.parse("2026-11-24T18:00:00Z")))
    }

    @Test
    fun `a flight in the air is today even when it left yesterday`() {
        // Leaves 25 Nov 23:30 in Delhi; at 26 Nov 00:30 it is in the air.
        val flying = TestData.flight(
            id = "flying", status = FlightStatus.EN_ROUTE,
            schedDep = Instant.parse("2026-11-25T18:00:00Z"), actDep = Instant.parse("2026-11-25T18:00:00Z"),
            schedArr = Instant.parse("2026-11-25T20:30:00Z"),
        )
        assertTrue(flying.isToday(Instant.parse("2026-11-25T19:00:00Z")))
    }

    @Test
    fun `a flight in its arrival moment is today even when it left yesterday`() {
        val atBelt = TestData.flight(
            id = "belt", status = FlightStatus.LANDED, baggageBelt = "7",
            schedDep = Instant.parse("2026-11-25T17:00:00Z"), actDep = Instant.parse("2026-11-25T17:00:00Z"),
            schedArr = Instant.parse("2026-11-25T19:30:00Z"), actArr = Instant.parse("2026-11-25T19:30:00Z"),
        )
        assertTrue(atBelt.isToday(Instant.parse("2026-11-25T20:00:00Z")))
    }

    @Test
    fun `a flight that landed less than two hours ago is today even when it left yesterday`() {
        // Left 25 Nov 23:30 in Delhi, landed 90 min ago: not past yet, so Today, not Upcoming (same as iOS).
        val landed = TestData.flight(
            id = "landed", status = FlightStatus.LANDED,
            schedDep = Instant.parse("2026-11-25T18:00:00Z"), actDep = Instant.parse("2026-11-25T18:00:00Z"),
            schedArr = Instant.parse("2026-11-26T02:30:00Z"), actArr = Instant.parse("2026-11-26T02:30:00Z"),
        )
        assertTrue(landed.isToday(Instant.parse("2026-11-26T04:00:00Z")))
    }

    @Test
    fun `today, upcoming and past, with the hero first in its own section and not repeated`() {
        val now = schedDep - 3.hours
        val first = TestData.flight(id = "first")
        val second = TestData.flight(id = "second", schedDep = schedDep + 2.hours, schedArr = schedArr + 2.hours)
        val tomorrow = TestData.flight(id = "tomorrow", schedDep = schedDep + 1.days, schedArr = schedArr + 1.days)
        val yesterday = TestData.flight(
            id = "yesterday", status = FlightStatus.ARRIVED,
            schedDep = schedDep - 1.days, actDep = schedDep - 1.days, schedArr = schedArr - 1.days, actArr = schedArr - 1.days,
        )

        val sections = sections(tomorrow, yesterday, second, first, now = now)

        assertEquals("first", sections.next?.card?.flightId)
        assertTrue(sections.nextIsToday)
        assertEquals(listOf("second"), sections.today.map { it.flightId })
        assertEquals(listOf("tomorrow"), sections.upcoming.map { it.flightId })
        assertEquals(listOf("yesterday"), sections.past.map { it.flightId })
    }

    // ---- next flight --------------------------------------------------------------------------

    @Test
    fun `the next takeoff is the soonest flight still on the ground`() {
        val soon = TestData.flight(id = "soon")
        val later = TestData.flight(id = "later", schedDep = schedDep + 2.days, schedArr = schedArr + 2.days)

        val next = sections(later, soon).next

        assertEquals("soon", next?.card?.flightId)
        assertEquals(Countdown.DepartsOn(RelativeDay.InDays(3)), next?.countdown)
    }

    @Test
    fun `a flight in the air comes before the next takeoff`() {
        val now = schedArr - 40.minutes
        val flying = TestData.flight(id = "flying", status = FlightStatus.EN_ROUTE, actDep = schedDep)
        val sooner = TestData.flight(id = "sooner", schedDep = now + 30.minutes, schedArr = now + 3.hours)

        val next = sections(sooner, flying, now = now).next

        assertEquals("flying", next?.card?.flightId)
        assertEquals(Countdown.Lands(RelativeTime(40, RelativeUnit.MINUTES, isPast = false)), next?.countdown)
    }

    @Test
    fun `cancelled, landed and overdue flights are never the next takeoff`() {
        val now = schedDep + 10.minutes
        val cancelled = TestData.flight(id = "cancelled", status = FlightStatus.CANCELLED)
        val overdue = TestData.flight(id = "overdue")
        val justLanded = TestData.flight(
            id = "landed", status = FlightStatus.LANDED,
            schedDep = schedDep - 3.hours, actDep = schedDep - 3.hours, schedArr = schedDep - 1.hours, actArr = schedDep - 1.hours,
        )
        val tomorrow = TestData.flight(id = "tomorrow", schedDep = schedDep + 1.days, schedArr = schedArr + 1.days)

        val sections = sections(cancelled, overdue, justLanded, tomorrow, now = now)

        // All three are on today's date at Delhi, so they sit under "Today"; the hero (tomorrow) heads "Upcoming".
        assertEquals(listOf("landed", "cancelled", "overdue"), sections.today.map { it.flightId })
        assertTrue(sections.upcoming.isEmpty())
        assertEquals("tomorrow", sections.next?.card?.flightId)
        assertFalse(sections.nextIsToday)

        assertNull(sections(cancelled, overdue, justLanded, now = now).next)
    }

    @Test
    fun `new fields are looked up per flight`() {
        val withGate = TestData.flight(id = "a", depGate = "42B")
        val other = TestData.flight(id = "b", depGate = "7", schedDep = schedDep + 1.hours)

        val sections = buildFlightSections(
            tracked = listOf(TestData.tracked(withGate), TestData.tracked(other)),
            now = TestData.NOW,
            newFields = { if (it.id == "a") setOf(FlightField.DEP_GATE) else emptySet() },
        )

        assertTrue(sections.next!!.card.info.single { it.field == FlightField.DEP_GATE }.isNew)
        assertEquals(listOf(false), sections.upcoming.map { card -> card.info.single { it.field == FlightField.DEP_GATE }.isNew })
    }

    // ---- hero and no duplication (docs/UI_LIVELY_SPEC.md 5.1 / 5.2, cases S1-S4) --------------------

    @Test
    fun `S1 one tracked flight is the hero only, and the list is not empty`() {
        val f0 = TestData.flight(id = "f1")
        val sections = sections(f0, now = schedDep - 11.days)
        assertEquals("f1", sections.next?.card?.flightId)
        assertTrue(sections.upcoming.isEmpty())
        assertFalse(sections.isEmpty)
    }

    @Test
    fun `S2 two upcoming flights, the soonest is the hero`() {
        val soon = TestData.flight(id = "soon")
        val later = TestData.flight(id = "later", schedDep = schedDep + 2.days, schedArr = schedArr + 2.days)
        val sections = sections(later, soon)
        assertEquals("soon", sections.next?.card?.flightId)
        assertEquals(listOf("later"), sections.upcoming.map { it.flightId })
    }

    @Test
    fun `S3 a flight in its arrival moment beats a flight in the air`() {
        val now = schedArr + 10.minutes
        val landedWithBelt = TestData.flight(
            id = "landed", status = FlightStatus.LANDED, actDep = schedDep, actArr = schedArr, baggageBelt = "7",
        )
        val flying = TestData.flight(
            id = "flying", status = FlightStatus.EN_ROUTE,
            schedDep = schedArr - 1.hours, actDep = schedArr - 1.hours, schedArr = schedArr + 1.hours,
        )
        val sections = sections(flying, landedWithBelt, now = now)
        assertEquals("landed", sections.next?.card?.flightId)
        assertEquals(ArrivalMoment.Belt("7", "2", false, schedArr), sections.next?.arrival)
        assertNull(sections.next?.countdown)
        assertEquals(listOf("flying"), sections.today.map { it.flightId })
        assertTrue(sections.nextIsToday)
    }

    @Test
    fun `S4 a cancelled flight is never the hero but still listed`() {
        val sections = sections(TestData.flight(id = "x", status = FlightStatus.CANCELLED))
        assertNull(sections.next)
        assertEquals(listOf("x"), sections.upcoming.map { it.flightId })
        assertFalse(sections.isEmpty)
    }
}
