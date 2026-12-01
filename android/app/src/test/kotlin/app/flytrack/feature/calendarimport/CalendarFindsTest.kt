package app.flytrack.feature.calendarimport

import app.flytrack.core.model.Flight
import app.flytrack.testing.TestData
import kotlinx.datetime.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 3, with today = 2026-12-01 (home zone Asia/Kolkata). */
class CalendarFindsTest {
    private val parser = CalendarFlightParser(CalendarFlightParserTest.catalog)
    private val today = LocalDate.parse("2026-12-01")

    private fun event(id: String, summary: String, day: String = "2026-12-12", time: String = "06:00", description: String? = null) =
        CalendarEvent(
            id = id,
            summary = summary,
            description = description,
            start = EventTime(dateTime = "${day}T$time:00+05:30"),
            end = EventTime(dateTime = "${day}T23:00:00+05:30"),
        )

    private fun finds(vararg events: CalendarEvent, tracked: List<Flight> = emptyList(), known: LogbookKnown = LogbookKnown.Empty) =
        buildCalendarFinds(events.flatMap(parser::candidates), tracked, known, today)

    // ---- worked examples of section 3.7 ----------------------------------------------------------

    @Test
    fun `E1 the same number and date twice gives one find, the first id`() {
        val f = finds(event("b", "6E 2341 DEL → BOM"), event("a", "IndiGo 6E-2341 DEL → BOM"))
        val one = f.upcoming.single()
        assertEquals("device:a", one.id)
        assertEquals("n:6E2341:2026-12-12", one.nKey)
        assertEquals(FindConfidence.CONFIDENT, one.confidence)
        assertTrue(one.selected)
        assertTrue(f.past.isEmpty())
    }

    @Test
    fun `E2 leading zeros are dropped from the number and its key`() {
        val one = finds(event("sq", "Flight SQ 0509 SIN → DEL", day = "2026-03-03")).past.single()
        assertEquals(FindKind.PAST, one.kind)
        assertEquals("SQ 509", one.flight)
        assertEquals("n:SQ509:2026-03-03", one.nKey)
        assertEquals(FindConfidence.CONFIDENT, one.confidence)
        assertTrue(one.selected)
    }

    @Test
    fun `E3 a numbered row beats an unnumbered one on the same route and date`() {
        val f = finds(event("z", "6E 2341 DEL → BOM"), event("a", "Flight DEL → BOM"))
        assertEquals(listOf("device:z"), f.upcoming.map { it.id })
    }

    @Test
    fun `E4 two unnumbered rows on one route and date are one find that needs details`() {
        val one = finds(event("m", "Flight DEL → BOM"), event("e", "Flight DEL → BOM", time = "18:00")).upcoming.single()
        assertEquals("device:m", one.id)
        assertEquals(FindConfidence.NEEDS_DETAILS, one.confidence)
        assertFalse(one.selected)
        assertEquals(FindAction.ByRoute("DEL", "BOM", LocalDate.parse("2026-12-12")), one.action)
    }

    @Test
    fun `E5 two numbers on the same route and date are two flights`() {
        val f = finds(event("x", "6E 101 DEL → BOM", day = "2026-06-05"), event("y", "6E 205 DEL → BOM", day = "2026-06-05"))
        assertEquals(setOf("6E 101", "6E 205"), f.past.map { it.flight }.toSet())
    }

    @Test
    fun `E6 an airport alone is kept but has nothing to search`() {
        val one = finds(event("k", "Flight to Kochi", day = "2026-12-20")).upcoming.single()
        assertNull(one.from)
        assertEquals("COK", one.to?.iata)
        assertEquals(FindConfidence.NEEDS_DETAILS, one.confidence)
        assertEquals(FindAction.None, one.action)
    }

    @Test
    fun `E7 a later leg without its own date takes leg one's and is unsure`() {
        val f = finds(
            event("ek", "BLR → DXB → LHR", day = "2026-02-10", time = "22:00", description = "EK 565 BLR-DXB\nEK 1 DXB-LHR"),
        )
        assertEquals(2, f.past.size)
        val leg1 = f.past.single { it.leg == 1 }
        val leg2 = f.past.single { it.leg == 2 }
        assertEquals("EK 565", leg1.flight)
        assertEquals(LocalDate.parse("2026-02-10"), leg1.date)
        assertFalse(leg1.dateInherited)
        assertEquals(FindConfidence.CONFIDENT, leg1.confidence)
        assertEquals("EK 1", leg2.flight)
        assertEquals(LocalDate.parse("2026-02-10"), leg2.date)
        assertTrue(leg2.dateInherited)
        assertEquals(FindConfidence.UNSURE, leg2.confidence)
        assertFalse(leg2.selected)
        assertTrue(leg2.selectable)
    }

    @Test
    fun `E8 a number already in the logbook or tracked is in Passport`() {
        val known = LogbookKnown(n = setOf("n:AI101:2026-11-20"), rAny = setOf("r:DEL-JFK:2026-11-20"), rUnnumbered = emptySet())
        val one = finds(event("ai", "AI 101 DEL → JFK", day = "2026-11-20"), known = known).past.single()
        assertEquals(FindState.IN_PASSPORT, one.state)
        assertFalse(one.selected)
        assertFalse(one.selectable)
    }

    @Test
    fun `E9 an unnumbered find matches any logbook leg on its route and date`() {
        val known = LogbookKnown(n = setOf("n:6E103:2026-10-02"), rAny = setOf("r:DEL-BOM:2026-10-02"), rUnnumbered = emptySet())
        assertEquals(FindState.IN_PASSPORT, finds(event("r", "Flight DEL → BOM", day = "2026-10-02"), known = known).past.single().state)
    }

    @Test
    fun `E10 a numbered find matches an unnumbered logbook leg on its route and date`() {
        val known = LogbookKnown(n = emptySet(), rAny = setOf("r:DEL-BOM:2026-10-02"), rUnnumbered = setOf("r:DEL-BOM:2026-10-02"))
        assertEquals(FindState.IN_PASSPORT, finds(event("n", "6E 103 DEL → BOM", day = "2026-10-02"), known = known).past.single().state)
        // Only in r_any (a numbered leg with another number): a different flight.
        val other = LogbookKnown(n = setOf("n:6E999:2026-10-02"), rAny = setOf("r:DEL-BOM:2026-10-02"), rUnnumbered = emptySet())
        assertEquals(FindState.NEW, finds(event("n", "6E 103 DEL → BOM", day = "2026-10-02"), known = other).past.single().state)
    }

    @Test
    fun `E11 more than 365 days ahead is dropped`() {
        assertTrue(finds(event("far", "6E 2341 DEL → BOM", day = "2027-12-05")).isEmpty)
    }

    @Test
    fun `E12 a number alone is confident and upcoming`() {
        val e = CalendarEvent(id = "d", summary = "Flight 6E 2341", start = EventTime(date = "2026-12-12"), end = EventTime(date = "2026-12-13"))
        val one = finds(e).upcoming.single()
        assertNull(one.from)
        assertNull(one.to)
        assertNull(one.departTime)
        assertEquals(FindConfidence.CONFIDENT, one.confidence)
        assertTrue(one.selected)
        assertEquals(FindAction.ByNumber("6E 2341", LocalDate.parse("2026-12-12")), one.action)
    }

    // ---- window, kinds, sort ----------------------------------------------------------------------

    @Test
    fun `the window is today minus 365 to today plus 365 and today is upcoming`() {
        val f = finds(
            event("a", "6E 1 DEL → BOM", day = "2025-12-01"),
            event("b", "6E 2 DEL → BOM", day = "2025-11-30"),
            event("c", "6E 3 DEL → BOM", day = "2027-12-01"),
            event("d", "6E 4 DEL → BOM", day = "2027-12-02"),
            event("e", "6E 5 DEL → BOM", day = "2026-12-01"),
            event("f", "6E 6 DEL → BOM", day = "2026-11-30"),
        )
        assertEquals(listOf("6E 5", "6E 3"), f.upcoming.map { it.flight })
        assertEquals(listOf("6E 6", "6E 1"), f.past.map { it.flight })
    }

    @Test
    fun `upcoming sorts soonest first and past newest first, then by time`() {
        val f = finds(
            event("u2", "6E 12 DEL → BOM", day = "2026-12-20", time = "06:00"),
            event("u1", "6E 11 DEL → BOM", day = "2026-12-10", time = "18:00"),
            event("u0", "6E 10 DEL → BOM", day = "2026-12-10", time = "05:00"),
            event("p0", "6E 20 DEL → BOM", day = "2026-05-01", time = "05:00"),
            event("p1", "6E 21 DEL → BOM", day = "2026-05-01", time = "20:00"),
            event("p2", "6E 22 DEL → BOM", day = "2026-08-01", time = "06:00"),
        )
        assertEquals(listOf("6E 10", "6E 11", "6E 12"), f.upcoming.map { it.flight })
        assertEquals(listOf("6E 22", "6E 21", "6E 20"), f.past.map { it.flight })
    }

    // ---- confidence and state ---------------------------------------------------------------------

    @Test
    fun `a past find needs both airports and can then open past mode by number`() {
        val e = CalendarEvent(id = "p", summary = "Flight 6E 2341", start = EventTime(date = "2026-06-12"), end = EventTime(date = "2026-06-13"))
        val one = finds(e).past.single()
        assertEquals(FindConfidence.NEEDS_DETAILS, one.confidence)
        assertFalse(one.selectable)
        assertEquals(FindAction.PastByNumber("6E 2341", LocalDate.parse("2026-06-12")), one.action)
        val noNumber = finds(event("q", "Flight to Kochi", day = "2026-06-12")).past.single()
        assertEquals(FindAction.None, noNumber.action)
    }

    @Test
    fun `an unnumbered past flight with a route is confident and goes to the logbook`() {
        val one = finds(event("r", "Flight DEL → BOM", day = "2026-10-02")).past.single()
        assertNull(one.flight)
        assertEquals(FindConfidence.CONFIDENT, one.confidence)
        assertTrue(one.selected)
        assertEquals(LogbookLegRequest(null, null, "DEL", "BOM", LocalDate.parse("2026-10-02"), "06:00"), one.toLogbookRequest())
    }

    @Test
    fun `tracked upcoming flights are marked and not selected`() {
        val tracked = TestData.flight(flightDate = LocalDate.parse("2026-12-12")) // 6E 2341 DEL-BOM
        val one = finds(event("1", "IndiGo 6E 2341 DEL → BOM"), tracked = listOf(tracked)).upcoming.single()
        assertEquals(FindState.TRACKED, one.state)
        assertFalse(one.selected)
        val other = finds(event("2", "IndiGo 6E 9999 DEL → BOM"), tracked = listOf(tracked)).upcoming.single()
        assertEquals(FindState.NEW, other.state)
        // An unnumbered find matches by departure airport and date (v1 rule).
        assertEquals(FindState.TRACKED, finds(event("3", "Flight DEL → BOM"), tracked = listOf(tracked)).upcoming.single().state)
    }

    @Test
    fun `known from my_logbook can be applied after the scan`() {
        val f = finds(event("ai", "AI 101 DEL → JFK", day = "2026-11-20"))
        assertEquals(FindState.NEW, f.past.single().state)
        val after = f.withKnown(LogbookKnown(setOf("n:AI101:2026-11-20"), emptySet(), emptySet()))
        assertEquals(FindState.IN_PASSPORT, after.past.single().state)
        assertFalse(after.past.single().selected)
    }

    @Test
    fun `tracked state is refreshed on return`() {
        val f = finds(event("1", "IndiGo 6E 2341 DEL → BOM"))
        val tracked = TestData.flight(flightDate = LocalDate.parse("2026-12-12"))
        val after = f.upcoming.withTracked(listOf(tracked)).single()
        assertEquals(FindState.TRACKED, after.state)
        assertFalse(after.selected)
    }

    // ---- ported from the v1 suggestions test ------------------------------------------------------

    @Test
    fun `a numbered flight has its local date and time`() {
        val one = finds(event("1", "IndiGo 6E 2341 DEL → BOM")).upcoming.single()
        assertEquals("6E 2341", one.flight)
        assertEquals("6E", one.carrier)
        assertEquals("2341", one.number)
        assertEquals("06:00", one.departTime)
        assertEquals("device:1", one.id)
    }

    @Test
    fun `empty reminders and dateless events give no find`() {
        assertTrue(finds(event("c", "Flight ✈")).isEmpty)
        val dateless = CalendarEvent(id = "x", summary = "Flight 6E 2341 DEL → BOM")
        assertTrue(finds(dateless).isEmpty)
    }

    @Test
    fun `an all-day event is untimed but still confident`() {
        val e = CalendarEvent(id = "d", summary = "Flight 6E 2341 DEL → BOM", start = EventTime(date = "2026-12-30"), end = EventTime(date = "2026-12-31"))
        val one = finds(e).upcoming.single()
        assertEquals(LocalDate.parse("2026-12-30"), one.date)
        assertTrue(ReviewIssue.UNTIMED in one.issues)
        assertEquals(FindConfidence.CONFIDENT, one.confidence)
    }

    @Test
    fun `device rows map to the parser's events`() {
        val timed = DeviceEventRow(7, "Flight DEL → BOM", null, "T3", 1_795_564_800_000, 1_795_572_600_000, allDay = false, status = 1).toCalendarEvent()
        assertEquals("7:1795564800000", timed.id)
        assertEquals("2026-11-25T00:00:00Z", timed.start?.dateTime)
        assertNull(timed.status)
        val allDay = DeviceEventRow(8, "Flight", null, null, 1_795_478_400_000, 1_795_564_800_000, allDay = true, status = 2).toCalendarEvent()
        assertEquals("2026-11-24", allDay.start?.date)
        assertNull(allDay.start?.dateTime)
        assertEquals("cancelled", allDay.status)
    }
}
