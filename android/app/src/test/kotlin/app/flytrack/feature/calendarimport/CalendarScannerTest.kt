package app.flytrack.feature.calendarimport

import app.flytrack.feature.addflight.HomeTimeZone
import app.flytrack.feature.airports.AirportCatalog
import app.flytrack.feature.airports.AirportList
import app.flytrack.feature.passport.PassportRepository
import app.flytrack.feature.passport.PassportResult
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeFlightRepository
import app.flytrack.testing.MainDispatcherRule
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

/** The scanner's two-part read under the event cap, and the import screen coming back on screen. */
@OptIn(ExperimentalCoroutinesApi::class)
class CalendarScannerTest {
    @get:Rule val mainDispatcher = MainDispatcherRule()

    private val now = Instant.parse("2026-12-01T04:30:00Z")

    /** Honours the range, the limit and the order, like `CalendarContract.Instances` with the reader cap. */
    private class RangedCalendar(val events: List<Pair<Instant, CalendarEvent>>) : DeviceCalendar {
        var granted = true
        override fun hasPermission(): Boolean = granted
        override suspend fun events(from: Instant, to: Instant, limit: Int, newestFirst: Boolean): DeviceCalendarResult {
            if (!granted) return DeviceCalendarResult.NoPermission
            val inRange = events.filter { it.first >= from && it.first < to }.sortedBy { it.first }
            val ordered = if (newestFirst) inRange.reversed() else inRange
            return DeviceCalendarResult.Events(ordered.take(limit).map { it.second }, truncated = ordered.size > limit)
        }
    }

    private fun timed(id: String, summary: String, at: String): Pair<Instant, CalendarEvent> {
        val start = Instant.parse(at)
        return start to CalendarEvent(id = id, summary = summary, start = EventTime(dateTime = at), end = EventTime(dateTime = (start + 120.minutes).toString()))
    }

    private val catalog = object : AirportCatalog {
        override suspend fun load(): AirportList = CalendarFlightParserTest.catalog
    }

    private fun scanner(calendar: DeviceCalendar) =
        CalendarScanner(calendar, catalog, FakeFlightRepository(), FakeClock(now), HomeTimeZone { "Asia/Kolkata" }, UnconfinedTestDispatcher())

    @Test
    fun `a calendar over the cap loses its oldest past events, never the upcoming flights`() = runTest {
        val first = Instant.parse("2026-01-01T00:00:00Z")
        val busyPast = (0 until MAX_CALENDAR_EVENTS).map { i ->
            val at = first + (i * 30).minutes
            at to CalendarEvent(id = "m$i", summary = "Team meeting", start = EventTime(dateTime = at.toString()))
        }
        val calendar = RangedCalendar(
            busyPast + timed("past", "AI 202 DEL → BOM", "2026-11-20T00:30:00Z") + timed("next", "6E 2341 DEL → BOM", "2026-12-12T00:30:00Z"),
        )
        val outcome = scanner(calendar).scan(now - (366 * 24 * 60).minutes, now + (366 * 24 * 60).minutes, LogbookKnown.Empty)
            as CalendarScanOutcome.Finds
        assertEquals(listOf("6E 2341"), outcome.finds.upcoming.map { it.flight })
        assertEquals(listOf("AI 202"), outcome.finds.past.map { it.flight })
        assertTrue(outcome.truncated)
        assertEquals(MAX_CALENDAR_EVENTS, outcome.eventsRead)
    }

    @Test
    fun `an event that spans now is read once`() = runTest {
        val spanning = CalendarEvent(
            id = "s", summary = "6E 2341 DEL → BOM",
            start = EventTime(dateTime = "2026-12-01T04:00:00Z"), end = EventTime(dateTime = "2026-12-01T06:00:00Z"),
        )
        // Instances overlap their range: the same instance comes back from both parts.
        val calendar = object : DeviceCalendar {
            override fun hasPermission() = true
            override suspend fun events(from: Instant, to: Instant, limit: Int, newestFirst: Boolean) =
                DeviceCalendarResult.Events(listOf(spanning), truncated = false)
        }
        val outcome = scanner(calendar).scan(now - (366 * 24 * 60).minutes, now + (366 * 24 * 60).minutes, LogbookKnown.Empty)
            as CalendarScanOutcome.Finds
        assertEquals(1, outcome.eventsRead)
        assertEquals(1, outcome.finds.upcoming.size)
    }

    // ---- the import screen back on screen ---------------------------------------------------------

    private class MutableLogbook(var known: LogbookKnown = LogbookKnown.Empty) : LogbookRepository {
        var reads = 0
        override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult = AddLegsResult.NotConfigured
        override suspend fun deleteLeg(id: String) = app.flytrack.core.result.ActionResult.Success
        override suspend fun myLogbook(): LogbookResult {
            reads++
            return LogbookResult.Loaded(Logbook(emptyList(), known))
        }
    }

    private fun viewModel(calendar: DeviceCalendar, logbook: LogbookRepository) = CalendarImportViewModel(
        scanner(calendar),
        FakeFlightRepository(),
        logbook,
        object : PassportRepository {
            override suspend fun passport(year: Int?, fallbackYear: Int): PassportResult = PassportResult.Offline
        },
        InMemoryCalendarImportStore(),
        FakeClock(now),
    )

    @Test
    fun `granting the permission in the system settings scans on return`() = runTest {
        val calendar = RangedCalendar(listOf(timed("next", "6E 2341 DEL → BOM", "2026-12-12T00:30:00Z")))
        calendar.granted = false
        val vm = viewModel(calendar, MutableLogbook())
        vm.start()
        assertEquals(CalendarImportState.Intro, vm.state.value)
        vm.permissionDenied(permanently = true)
        vm.onResume()
        assertEquals(CalendarImportState.PermissionDenied(permanently = true), vm.state.value)

        calendar.granted = true
        vm.onResume()
        val results = vm.state.value as CalendarImportState.Results
        assertEquals(listOf("6E 2341"), results.upcoming.map { it.flight })
    }

    @Test
    fun `a past flight added in Add flight shows as in Passport on return`() = runTest {
        val calendar = RangedCalendar(listOf(timed("old", "Flight AI 201", "2026-11-20T00:30:00Z")))
        val logbook = MutableLogbook()
        val vm = viewModel(calendar, logbook)
        vm.start()
        val before = (vm.state.value as CalendarImportState.Results).past.single()
        assertEquals(FindConfidence.NEEDS_DETAILS, before.confidence)
        assertEquals(FindAction.PastByNumber("AI 201", before.date), before.action)

        // The user tapped the row and added AI 201 as a past flight (P3 B6): my_logbook().known now lists it.
        logbook.known = LogbookKnown(setOf("n:AI201:2026-11-20"), emptySet(), emptySet())
        vm.onResume()
        val after = (vm.state.value as CalendarImportState.Results).past.single()
        assertEquals(FindState.IN_PASSPORT, after.state)
        assertEquals(FindAction.None, (vm.state.value as CalendarImportState.Results).actionOf(after))
    }

    @Test
    fun `coming back without such a row does not read the logbook again`() = runTest {
        val calendar = RangedCalendar(listOf(timed("next", "6E 2341 DEL → BOM", "2026-12-12T00:30:00Z")))
        val logbook = MutableLogbook()
        val vm = viewModel(calendar, logbook)
        vm.start()
        assertEquals(1, logbook.reads)
        vm.onResume()
        assertEquals(1, logbook.reads)
    }
}
