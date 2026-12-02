package app.flytrack.feature.airtime

import app.flytrack.feature.airtime.AirTimeFixtures.json
import app.flytrack.feature.airtime.AirTimeFixtures.with
import app.flytrack.feature.airtime.AirTimeFixtures.without
import app.flytrack.feature.passport.PassportScope
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Flight log parser, sort and sections: docs/AIR_TIME_SPEC.md 11.2 (P4 to P6, C4 to C6). */
class FlightLogTest {

    @Test
    fun `P4 the example page parses`() {
        val page = parsePastFlights(AirTimeFixtures.pastFlights)
        assertEquals(PassportScope.ALL, page.scope)
        assertNull(page.year)
        assertEquals(FlightLogSort.DATE_DESC, page.sort)
        assertNull(page.query)
        assertFalse(page.proLimited)
        assertEquals(53, page.total)
        assertTrue(page.hasMore)
        assertEquals(listOf("2026" to 8, "2025" to 18, "2024" to 25, "2023" to 2), page.groups.map { it.key to it.count })
        assertEquals(2, page.rows.size)

        val tracked = page.rows[0]
        assertEquals("t:5f0c2a9e-0000-4000-8000-000000000001", tracked.id)
        assertEquals(PastFlightSource.TRACKED, tracked.source)
        assertEquals("5f0c2a9e-0000-4000-8000-000000000001", tracked.flightId)
        assertNull(tracked.logbookId)
        assertEquals("6E 1248", tracked.designator)
        assertEquals("IndiGo", tracked.airlineName)
        assertEquals("2026-11-29", tracked.date)
        assertEquals("Singapore", tracked.fromPlace)
        assertEquals("Bengaluru", tracked.toPlace)
        assertEquals(3176, tracked.distanceKm)
        assertEquals("A321neo", tracked.aircraftModel)
        assertEquals("VT-IUA", tracked.aircraftReg)
        assertEquals(22, tracked.arrDelayMin)
        assertEquals("2026", tracked.group)

        val calendar = page.rows[1]
        assertTrue(calendar.isCalendar)
        assertNull(calendar.carrier)
        assertNull(calendar.number)
        assertNull(calendar.designator)
        assertNull(calendar.flightId)
        assertEquals("0b7d4c11-0000-4000-8000-000000000002", calendar.logbookId)
        assertNull(calendar.aircraftModel)
        assertNull(calendar.arrDelayMin)
    }

    @Test
    fun `P5 a limited page parses as such`() {
        val page = parsePastFlights(
            AirTimeFixtures.pastFlights.with(
                "pro_limited" to JsonPrimitive(true), "hidden" to JsonPrimitive(12),
                "visible_from" to JsonPrimitive("2025-12-01"), "scope" to JsonPrimitive("last12"),
            ),
        )
        assertTrue(page.proLimited)
        assertEquals(12, page.hidden)
        assertEquals("2025-12-01", page.visibleFrom)
        assertEquals(PassportScope.LAST_12_MONTHS, page.scope)
    }

    @Test
    fun `P6 unknown scope and sort and missing groups fall back`() {
        val page = parsePastFlights(
            AirTimeFixtures.pastFlights.with("scope" to JsonPrimitive("everything"), "sort" to JsonPrimitive("by_mood")).without("groups"),
        )
        assertEquals(PassportScope.LAST_12_MONTHS, page.scope)
        assertEquals(FlightLogSort.DATE_DESC, page.sort)
        assertTrue(page.groups.isEmpty())
    }

    @Test
    fun `rows the app cannot draw are dropped and the empty group key is kept`() {
        val page = parsePastFlights(
            json(
                """{"total":3,"groups":[{"key":"A321neo","count":1},{"key":"","count":2}],
                "rows":[{"id":"t:1","date":"2026-01-01","dep":"DEL","arr":"BOM","group":"A321neo"},
                        {"id":"t:2","date":"2026-01-02","dep":"DEL","group":""},
                        {"date":"2026-01-02","dep":"DEL","arr":"BOM"}]}""",
            ) as kotlinx.serialization.json.JsonObject,
        )
        assertEquals(listOf("t:1"), page.rows.map { it.id })
        assertEquals(listOf("A321neo", ""), page.groups.map { it.key })
        assertFalse("worked out from offset, rows and total", !page.hasMore)
        assertEquals("DEL", page.rows.single().fromPlace)
    }

    @Test
    fun `C4 the next sort`() {
        assertEquals(FlightLogSort.DATE_ASC, nextSort(FlightLogSort.DATE_DESC, SortChip.DATE))
        assertEquals(FlightLogSort.DATE_DESC, nextSort(FlightLogSort.DATE_ASC, SortChip.DATE))
        assertEquals(FlightLogSort.DATE_DESC, nextSort(FlightLogSort.FROM, SortChip.DATE))
        assertEquals(FlightLogSort.AIRLINE, nextSort(FlightLogSort.DATE_DESC, SortChip.AIRLINE))
        assertEquals(FlightLogSort.AIRLINE, nextSort(FlightLogSort.AIRLINE, SortChip.AIRLINE))
        assertEquals(SortChip.DATE, FlightLogSort.DATE_ASC.chip)
        assertEquals(SortChip.REG, FlightLogSort.REG.chip)
        assertEquals(listOf("date_desc", "date_asc", "from", "to", "airline", "plane", "reg"), FlightLogSort.entries.map { it.wire })
    }

    private fun row(id: String, group: String) = PastFlight(
        id = id, source = PastFlightSource.TRACKED, flightId = id, logbookId = null, carrier = "6E", number = "1",
        airlineName = null, date = "2026-01-01", dep = "DEL", arr = "BOM", depCity = null, arrCity = null,
        distanceKm = null, aircraftModel = null, aircraftReg = null, arrDelayMin = null, group = group,
    )

    @Test
    fun `C5 sections follow the rows and take their counts from the groups`() {
        val sections = flightLogSections(
            listOf(row("a", "2026"), row("b", "2026"), row("c", "2025")),
            listOf(FlightLogGroup("2026", 8), FlightLogGroup("2025", 18)),
        )
        assertEquals(listOf("2026", "2025"), sections.map { it.key })
        assertEquals(listOf(2, 1), sections.map { it.rows.size })
        assertEquals(listOf(8, 18), sections.map { it.count })
    }

    @Test
    fun `C6 a missing group counts its rows and the empty key is the not-known section`() {
        val sections = flightLogSections(listOf(row("a", "VT-IUA"), row("b", ""), row("c", "")), listOf(FlightLogGroup("", 7)))
        assertEquals(2, sections.size)
        assertEquals(1, sections[0].count)
        assertFalse(sections[0].isUnknown)
        assertTrue(sections[1].isUnknown)
        assertEquals(7, sections[1].count)
        assertTrue(flightLogSections(emptyList(), emptyList()).isEmpty())
    }

    @Test
    fun `the search text is trimmed and cut to 40 characters`() {
        assertNull(cleanLogQuery("   "))
        assertEquals("6E 1248", cleanLogQuery("  6E 1248 "))
        assertEquals(40, cleanLogQuery("x".repeat(60))!!.length)
    }

    // ---- density (docs/AIR_TIME_SPEC.md 3.4; launch core D1) --------------------------------------

    @Test
    fun `the effective density is compact only when stored so and the text is not large`() {
        assertEquals(FlightLogDensity.COMPACT, effectiveDensity("compact", largeText = false))
        assertEquals(FlightLogDensity.COMFORTABLE, effectiveDensity("comfortable", largeText = false))
        assertEquals("the default", FlightLogDensity.COMFORTABLE, effectiveDensity(null, largeText = false))
        assertEquals("compact is not offered at accessibility text sizes", FlightLogDensity.COMFORTABLE, effectiveDensity("compact", largeText = true))
        assertEquals(FlightLogDensity.COMFORTABLE, effectiveDensity("comfortable", largeText = true))
        listOf("", "COMPACT", "Compact", " compact", "dense", "1").forEach {
            assertEquals("unknown stored value '$it'", FlightLogDensity.COMFORTABLE, effectiveDensity(it, largeText = false))
        }
    }

    @Test
    fun `the density toggle is hidden at large text, flips between the two, and keeps the spec's wire values`() {
        assertTrue(showsDensityToggle(largeText = false))
        assertFalse(showsDensityToggle(largeText = true))
        assertEquals(FlightLogDensity.COMPACT, FlightLogDensity.COMFORTABLE.toggled)
        assertEquals(FlightLogDensity.COMFORTABLE, FlightLogDensity.COMPACT.toggled)
        assertEquals(listOf("comfortable", "compact"), FlightLogDensity.entries.map { it.wire })
    }

    @Test
    fun `a compact row shows the year only when the group is not a year`() {
        assertFalse(compactDateHasYear(FlightLogSort.DATE_DESC))
        assertFalse(compactDateHasYear(FlightLogSort.DATE_ASC))
        listOf(FlightLogSort.FROM, FlightLogSort.TO, FlightLogSort.AIRLINE, FlightLogSort.PLANE, FlightLogSort.REG).forEach {
            assertTrue(it.name, compactDateHasYear(it))
        }
        assertEquals("29 Nov", compactDateText("2026-11-29", withYear = false, locale = java.util.Locale.ENGLISH))
        assertEquals("29 Nov 2026", compactDateText("2026-11-29", withYear = true, locale = java.util.Locale.ENGLISH))
        assertEquals("not a date", compactDateText("not a date", withYear = false))
    }
}
