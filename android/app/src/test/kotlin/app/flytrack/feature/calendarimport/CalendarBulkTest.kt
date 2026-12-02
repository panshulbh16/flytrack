package app.flytrack.feature.calendarimport

import app.flytrack.core.model.Flight
import app.flytrack.core.model.TrackExtras
import app.flytrack.core.model.TrackSource
import app.flytrack.core.model.TrackingQuota
import app.flytrack.core.result.SearchResult
import app.flytrack.core.result.TrackResult
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.TrackingQuotaRepository
import app.flytrack.feature.addflight.HomeTimeZone
import app.flytrack.feature.airports.AirportCatalog
import app.flytrack.feature.airports.AirportList
import app.flytrack.feature.passport.Passport
import app.flytrack.feature.passport.PassportRepository
import app.flytrack.feature.passport.PassportResult
import app.flytrack.feature.passport.parsePassport
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeFlightRepository
import app.flytrack.testing.MainDispatcherRule
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.LocalDate
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import kotlin.time.Instant

/** Section 5: auto-pick, the sequential resolver and a whole run through the view model. */
@OptIn(ExperimentalCoroutinesApi::class)
class CalendarBulkTest {
    @get:Rule val mainDispatcher = MainDispatcherRule()

    private val date = LocalDate.parse("2026-12-12")

    private fun leg(id: String, flight: String = "6E 2341", dep: String = "DEL", arr: String = "BOM", day: LocalDate = date): Flight {
        val (carrier, number) = flight.split(" ")
        return TestData.flight(id = id, carrierIata = carrier, flightNumber = number, flightDate = day, depAirport = null, arrAirport = null, depIata = dep, arrIata = arr)
    }

    // ---- pickCalendarLeg (5.4) --------------------------------------------------------------------

    @Test
    fun `one leg is picked`() {
        val only = leg("a")
        assertSame(only, pickCalendarLeg(listOf(only), date, "DEL", "BOM"))
    }

    @Test
    fun `the calendar's departure airport picks among several legs`() {
        val first = leg("a", "AI 101", "DEL", "FRA")
        val second = leg("b", "AI 101", "FRA", "JFK")
        assertSame(first, pickCalendarLeg(listOf(first, second), date, "DEL", "JFK"))
    }

    @Test
    fun `without airports several legs mean pick one`() {
        assertNull(pickCalendarLeg(listOf(leg("a", dep = "DEL", arr = "FRA"), leg("b", dep = "FRA", arr = "JFK")), date, null, null))
    }

    @Test
    fun `legs on the calendar's date come first and the arrival breaks a tie`() {
        val other = leg("x", day = LocalDate.parse("2026-12-13"))
        val right = leg("y")
        assertSame(right, pickCalendarLeg(listOf(other, right), date, null, null))
        val toBom = leg("b1", dep = "DEL", arr = "BOM")
        val toGoi = leg("b2", dep = "DEL", arr = "GOI")
        assertSame(toGoi, pickCalendarLeg(listOf(toBom, toGoi), date, "DEL", "GOI"))
        assertNull(pickCalendarLeg(listOf(toBom, toGoi), date, "DEL", null))
        assertNull(pickCalendarLeg(emptyList(), date, "DEL", null))
    }

    // ---- resolver (5.3) ---------------------------------------------------------------------------

    /** Search answers per flight text, in order; track answers per flight id (default: tracked). */
    private class Scripted(private val base: FakeFlightRepository = FakeFlightRepository()) : FlightRepository by base {
        val searchAnswers = mutableMapOf<String, ArrayDeque<SearchResult>>()
        val trackAnswers = mutableMapOf<String, TrackResult>()
        val searches = mutableListOf<String>()
        val tracks = mutableListOf<Pair<String, TrackExtras>>()

        fun answer(flight: String, vararg results: SearchResult) {
            searchAnswers.getOrPut(flight) { ArrayDeque() }.addAll(results)
        }

        override suspend fun search(flightText: String, date: LocalDate): SearchResult {
            searches += flightText
            return searchAnswers[flightText]?.removeFirstOrNull() ?: SearchResult.NotFound
        }

        override suspend fun track(flightId: String, extras: TrackExtras): TrackResult {
            tracks += flightId to extras
            return trackAnswers[flightId] ?: TrackResult.Tracked(TestData.tracking(flightId = flightId))
        }
    }

    private fun row(n: Int) = UpcomingRow("r$n", "6E $n", date, "DEL", "BOM")

    /** A scripted `tracking_quota()`: null = unknown (offline, old server). Counts its calls. */
    private class FixedQuota(private val answer: TrackingQuota?) : TrackingQuotaRepository {
        var calls = 0
        override suspend fun quota(): TrackingQuota? {
            calls++
            return answer
        }
    }

    private fun freeQuota(active: Int) = TrackingQuota("free", 5, active, (5 - active).coerceAtLeast(0), active > 5)

    private suspend fun run(
        repo: Scripted,
        rows: List<UpcomingRow>,
        stopAfter: Int? = null,
        quota: TrackingQuotaRepository = TrackingQuotaRepository.None,
    ): Map<String, RowStatus> {
        val statuses = LinkedHashMap<String, RowStatus>()
        var finished = 0
        CalendarBulkRunner(repo, LogbookRepository.None, quota).trackUpcoming(
            rows = rows,
            shouldStop = { stopAfter != null && finished >= stopAfter },
            onStatus = { id, s ->
                statuses[id] = s
                if (s != RowStatus.SEARCHING) finished++
            },
        )
        return statuses
    }

    @Test
    fun `rows are searched one by one in order and tracked with source calendar`() = runTest {
        val repo = Scripted()
        (1..3).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        val statuses = run(repo, (1..3).map(::row))
        assertEquals(listOf("6E 1", "6E 2", "6E 3"), repo.searches)
        assertEquals(listOf("f1", "f2", "f3"), repo.tracks.map { it.first })
        assertTrue(repo.tracks.all { it.second.source == TrackSource.CALENDAR && !it.second.archived })
        assertEquals(List(3) { RowStatus.TRACKED_NOW }, statuses.values.toList())
    }

    @Test
    fun `already tracked counts as tracked, unclear results ask for a pick`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        repo.trackAnswers["f1"] = TrackResult.AlreadyTracked(TestData.tracking(flightId = "f1"))
        repo.answer("6E 2", SearchResult.Found(listOf(leg("a", "6E 2", "DEL", "FRA"), leg("b", "6E 2", "DEL", "GOI"))))
        repo.answer("6E 3", SearchResult.Found(emptyList()))
        repo.answer("6E 4", SearchResult.NotFound)
        repo.answer("6E 5", SearchResult.Found(listOf(leg("f5", "6E 5"))))
        repo.trackAnswers["f5"] = TrackResult.FlightNotFound
        val statuses = run(repo, (1..5).map(::row))
        assertEquals(
            listOf(RowStatus.TRACKED_NOW, RowStatus.PICK_ONE, RowStatus.NOT_FOUND, RowStatus.NOT_FOUND, RowStatus.NOT_FOUND),
            statuses.values.toList(),
        )
    }

    @Test
    fun `the daily limit stops the run and marks the rest`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        repo.answer("6E 2", SearchResult.RateLimited)
        val statuses = run(repo, (1..4).map(::row))
        assertEquals(listOf("6E 1", "6E 2"), repo.searches)
        assertEquals(mapOf("r1" to RowStatus.TRACKED_NOW, "r2" to RowStatus.LIMIT, "r3" to RowStatus.LIMIT, "r4" to RowStatus.LIMIT), statuses)
    }

    @Test
    fun `paused flight lookups stop the run with their own status, not the limit`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        repo.answer("6E 2", SearchResult.ProviderBudget)
        val statuses = run(repo, (1..4).map(::row))
        assertEquals("no search after the refusal", listOf("6E 1", "6E 2"), repo.searches)
        assertEquals(mapOf("r1" to RowStatus.TRACKED_NOW, "r2" to RowStatus.BUDGET, "r3" to RowStatus.BUDGET, "r4" to RowStatus.BUDGET), statuses)
        assertTrue("the rows can be tried again later", RowStatus.BUDGET.retry)
        assertFalse(RowStatus.BUDGET.isDone)
    }

    @Test
    fun `offline stops the run`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.Offline)
        val statuses = run(repo, (1..3).map(::row))
        assertEquals(listOf("6E 1"), repo.searches)
        assertTrue(statuses.values.all { it == RowStatus.OFFLINE })
        // Offline while tracking stops it too.
        val again = Scripted()
        again.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        again.trackAnswers["f1"] = TrackResult.Offline
        assertEquals(listOf(RowStatus.OFFLINE, RowStatus.OFFLINE), run(again, (1..2).map(::row)).values.toList())
        assertEquals(1, again.searches.size)
    }

    @Test
    fun `the tracking limit stops the run`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        repo.answer("6E 2", SearchResult.Found(listOf(leg("f2", "6E 2"))))
        repo.trackAnswers["f1"] = TrackResult.TrackingLimitReached()
        val statuses = run(repo, (1..2).map(::row))
        assertEquals(listOf("6E 1"), repo.searches)
        assertEquals(listOf(RowStatus.TRACKING_LIMIT, RowStatus.TRACKING_LIMIT), statuses.values.toList())
    }

    @Test
    fun `free quota with 2 slots left tracks 2 of 4 and marks the rest NEEDS_PRO without searching`() = runTest {
        val repo = Scripted()
        (1..4).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        val quota = FixedQuota(freeQuota(active = 3))
        val statuses = run(repo, (1..4).map(::row), quota = quota)
        assertEquals(1, quota.calls)
        assertEquals(listOf("6E 1", "6E 2"), repo.searches)
        assertEquals(listOf("f1", "f2"), repo.tracks.map { it.first })
        assertEquals(
            mapOf("r1" to RowStatus.TRACKED_NOW, "r2" to RowStatus.TRACKED_NOW, "r3" to RowStatus.NEEDS_PRO, "r4" to RowStatus.NEEDS_PRO),
            statuses,
        )
    }

    @Test
    fun `a grandfathered free user over the limit searches nothing`() = runTest {
        val repo = Scripted()
        val statuses = run(repo, (1..3).map(::row), quota = FixedQuota(freeQuota(active = 7)))
        assertTrue(repo.searches.isEmpty())
        assertEquals(List(3) { RowStatus.NEEDS_PRO }, statuses.values.toList())
    }

    @Test
    fun `a pro quota does not limit the run`() = runTest {
        val repo = Scripted()
        (1..3).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        val statuses = run(repo, (1..3).map(::row), quota = FixedQuota(TrackingQuota("pro", 300, 120, 180, false)))
        assertEquals(3, repo.searches.size)
        assertEquals(List(3) { RowStatus.TRACKED_NOW }, statuses.values.toList())
    }

    @Test
    fun `an unknown quota keeps the old flow`() = runTest {
        val repo = Scripted()
        (1..3).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        val quota = FixedQuota(null)
        val statuses = run(repo, (1..3).map(::row), quota = quota)
        assertEquals(1, quota.calls)
        assertEquals(3, repo.searches.size)
        assertEquals(List(3) { RowStatus.TRACKED_NOW }, statuses.values.toList())
    }

    @Test
    fun `the free limit hit during the run (race) stops it with NEEDS_PRO`() = runTest {
        val repo = Scripted()
        (1..3).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        repo.trackAnswers["f2"] = TrackResult.TrackingLimitReached("free_limit")
        val statuses = run(repo, (1..3).map(::row))
        assertEquals(listOf("6E 1", "6E 2"), repo.searches)
        assertEquals(listOf(RowStatus.TRACKED_NOW, RowStatus.NEEDS_PRO, RowStatus.NEEDS_PRO), statuses.values.toList())
    }

    @Test
    fun `a hintless refusal for a user known to be free is NEEDS_PRO, the abuse cap stays TRACKING_LIMIT`() = runTest {
        val free = Scripted()
        free.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        free.trackAnswers["f1"] = TrackResult.TrackingLimitReached()
        assertEquals(listOf(RowStatus.NEEDS_PRO), run(free, listOf(row(1)), quota = FixedQuota(freeQuota(0))).values.toList())

        val capped = Scripted()
        capped.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        capped.trackAnswers["f1"] = TrackResult.TrackingLimitReached("abuse_cap")
        assertEquals(listOf(RowStatus.TRACKING_LIMIT), run(capped, listOf(row(1)), quota = FixedQuota(freeQuota(0))).values.toList())
    }

    @Test
    fun `NEEDS_PRO is retryable but not a failure, and has its own finish count`() = runTest {
        assertTrue(RowStatus.NEEDS_PRO.retry)
        assertTrue(!RowStatus.NEEDS_PRO.isDone && !RowStatus.NEEDS_PRO.needsPick)
        val counts = finishCounts(listOf(RowStatus.TRACKED_NOW, RowStatus.NEEDS_PRO, RowStatus.NEEDS_PRO, RowStatus.OFFLINE))
        assertEquals(FinishCounts(tracked = 1, added = 0, pick = 0, retry = 1, needsPro = 2), counts)
    }

    @Test
    fun `rows that fail or are not found use no free slot, so later rows still get tracked`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.ProviderError)
        repo.answer("6E 2", SearchResult.NotFound)
        (3..5).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        val statuses = run(repo, (1..5).map(::row), quota = FixedQuota(freeQuota(active = 3)))
        assertEquals(listOf("6E 1", "6E 2", "6E 3", "6E 4"), repo.searches)
        assertEquals(
            mapOf(
                "r1" to RowStatus.FAILED, "r2" to RowStatus.NOT_FOUND, "r3" to RowStatus.TRACKED_NOW,
                "r4" to RowStatus.TRACKED_NOW, "r5" to RowStatus.NEEDS_PRO,
            ),
            statuses,
        )
    }

    @Test
    fun `an already tracked flight uses no free slot`() = runTest {
        val repo = Scripted()
        (1..3).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        repo.trackAnswers["f1"] = TrackResult.AlreadyTracked(TestData.tracking(flightId = "f1"))
        val statuses = run(repo, (1..3).map(::row), quota = FixedQuota(freeQuota(active = 4)))
        assertEquals(listOf("6E 1", "6E 2"), repo.searches)
        assertEquals(listOf(RowStatus.TRACKED_NOW, RowStatus.TRACKED_NOW, RowStatus.NEEDS_PRO), statuses.values.toList())
    }

    @Test
    fun `NEEDS_PRO rows do not count toward three failures in a row`() = runTest {
        val repo = Scripted()
        repo.answer("6E 1", SearchResult.Found(listOf(leg("f1", "6E 1"))))
        repo.answer("6E 2", SearchResult.ProviderError)
        repo.answer("6E 3", SearchResult.ProviderError)
        repo.answer("6E 4", SearchResult.Found(listOf(leg("f4", "6E 4"))))
        val statuses = run(repo, (1..6).map(::row), quota = FixedQuota(freeQuota(active = 3)))
        assertEquals(listOf("6E 1", "6E 2", "6E 3", "6E 4"), repo.searches)
        assertEquals(
            listOf(
                RowStatus.TRACKED_NOW, RowStatus.FAILED, RowStatus.FAILED, RowStatus.TRACKED_NOW,
                RowStatus.NEEDS_PRO, RowStatus.NEEDS_PRO,
            ),
            listOf("r1", "r2", "r3", "r4", "r5", "r6").map { statuses[it] },
        )
    }

    @Test
    fun `three provider errors in a row stop the run, a success in between resets the count`() = runTest {
        val repo = Scripted()
        (1..5).forEach { repo.answer("6E $it", SearchResult.ProviderError) }
        val statuses = run(repo, (1..5).map(::row))
        assertEquals(3, repo.searches.size)
        assertTrue(statuses.values.all { it == RowStatus.FAILED })
        assertEquals(5, statuses.size)

        val mixed = Scripted()
        mixed.answer("6E 1", SearchResult.ProviderError)
        mixed.answer("6E 2", SearchResult.ProviderError)
        mixed.answer("6E 3", SearchResult.Found(listOf(leg("f3", "6E 3"))))
        mixed.answer("6E 4", SearchResult.ProviderError)
        mixed.answer("6E 5", SearchResult.ProviderError)
        run(mixed, (1..5).map(::row))
        assertEquals(5, mixed.searches.size)
    }

    @Test
    fun `stop ends the run after the current row and leaves the rest untouched`() = runTest {
        val repo = Scripted()
        (1..3).forEach { repo.answer("6E $it", SearchResult.Found(listOf(leg("f$it", "6E $it")))) }
        val statuses = run(repo, (1..3).map(::row), stopAfter = 1)
        assertEquals(listOf("6E 1"), repo.searches)
        assertEquals(mapOf("r1" to RowStatus.TRACKED_NOW), statuses)
    }

    // ---- a whole run through the view model -------------------------------------------------------

    private class FakeDeviceCalendar(val events: List<CalendarEvent>) : DeviceCalendar {
        var granted = true
        override fun hasPermission(): Boolean = granted
        override suspend fun events(from: Instant, to: Instant, limit: Int, newestFirst: Boolean): DeviceCalendarResult =
            if (granted) DeviceCalendarResult.Events(events, truncated = false) else DeviceCalendarResult.NoPermission
    }

    private class FakeLogbook(var known: LogbookKnown = LogbookKnown.Empty) : LogbookRepository {
        val calls = mutableListOf<List<LogbookLegRequest>>()
        override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult {
            calls += legs
            return AddLegsResult.Done(legs.map { LogbookLegResult.Inserted("id-${it.date}") }, legs.size * 1138)
        }
        override suspend fun deleteLeg(id: String) = app.flytrack.core.result.ActionResult.Success
        override suspend fun myLogbook(): LogbookResult = LogbookResult.Loaded(Logbook(emptyList(), known))
    }

    private val passportJson = """{"scope":"last12","flights":47,"distance_km":82000,"airports":[{"iata":"DEL","count":3},{"iata":"BOM","count":2}]}"""

    private class FakePassport(val passport: Passport) : PassportRepository {
        override suspend fun passport(year: Int?, fallbackYear: Int): PassportResult = PassportResult.Loaded(passport)
    }

    private fun event(id: String, summary: String, day: String) = CalendarEvent(
        id = id, summary = summary,
        start = EventTime(dateTime = "${day}T06:00:00+05:30"), end = EventTime(dateTime = "${day}T08:00:00+05:30"),
    )

    private fun viewModel(
        events: List<CalendarEvent>,
        repo: FlightRepository,
        logbook: FakeLogbook,
        quota: TrackingQuotaRepository = TrackingQuotaRepository.None,
    ): CalendarImportViewModel {
        val clock = FakeClock(Instant.parse("2026-12-01T04:30:00Z"))
        val catalog = object : AirportCatalog {
            override suspend fun load(): AirportList = CalendarFlightParserTest.catalog
        }
        val scanner = CalendarScanner(
            FakeDeviceCalendar(events), catalog, repo, clock, HomeTimeZone { "Asia/Kolkata" }, UnconfinedTestDispatcher(),
        )
        val passport = FakePassport(parsePassport(Json.parseToJsonElement(passportJson).jsonObject, 2026))
        return CalendarImportViewModel(scanner, repo, logbook, passport, InMemoryCalendarImportStore(), clock, quota)
    }

    @Test
    fun `a run adds the past ones in one call, tracks at most 20 upcoming and ends with the teaser`() = runTest {
        val repo = Scripted()
        val events = (1..25).map { n -> event("u$n", "6E ${100 + n} DEL → BOM", "2026-12-${(n % 28 + 2).toString().padStart(2, '0')}") } +
            (1..3).map { n -> event("p$n", "AI ${200 + n} DEL → BOM", "2026-0$n-10") }
        events.take(25).forEachIndexed { i, _ ->
            val n = i + 1
            repo.answer("6E ${100 + n}", SearchResult.Found(listOf(leg("f$n", "6E ${100 + n}"))))
        }
        val logbook = FakeLogbook()
        val vm = viewModel(events, repo, logbook)
        vm.start()
        val results = vm.state.value as CalendarImportState.Results
        assertEquals(25, results.selectedUpcoming)
        assertEquals(3, results.selectedPast)

        vm.addSelected()

        assertEquals(1, logbook.calls.size)
        assertEquals(3, logbook.calls.single().size)
        assertEquals(MAX_TRACK_PER_RUN, repo.searches.size)
        val after = vm.state.value as CalendarImportState.Results
        val finish = after.finish!!
        assertEquals(FinishCounts(tracked = 20, added = 3, pick = 0, retry = 0), finish.counts)
        assertEquals(PassportTeaser(47, 82000, 2), finish.teaser)
        assertTrue("the 5 left over can be reviewed", finish.moreLeft)
        // The 5 later ones stay selected for "Track all" again; the soonest 20 were the ones searched.
        assertEquals(5, after.selectedUpcoming)
        assertEquals(0, after.selectedPast)
        val tracked = after.upcoming.filter { it.state == FindState.TRACKED }
        assertEquals(after.upcoming.take(20).map { it.id }, tracked.map { it.id })
    }

    @Test
    fun `Track all on the free plan stops at the limit with NEEDS_PRO rows and the finish upsell count`() = runTest {
        val repo = Scripted()
        val events = (1..4).map { n -> event("u$n", "6E ${100 + n} DEL → BOM", "2026-12-0${n + 2}") }
        (1..4).forEach { n -> repo.answer("6E ${100 + n}", SearchResult.Found(listOf(leg("f$n", "6E ${100 + n}")))) }
        val vm = viewModel(events, repo, FakeLogbook(), FixedQuota(freeQuota(active = 3)))
        vm.start()
        vm.addSelected()

        assertEquals(2, repo.searches.size)
        val after = vm.state.value as CalendarImportState.Results
        val finish = after.finish!!
        assertEquals(FinishCounts(tracked = 2, added = 0, pick = 0, retry = 0, needsPro = 2), finish.counts)
        assertTrue("the 2 waiting ones can be reviewed", finish.moreLeft)
        assertEquals(2, after.selectedUpcoming)
        assertEquals(2, after.statuses.values.count { it == RowStatus.NEEDS_PRO })
    }

    @Test
    fun `past finds already in the logbook are not sent`() = runTest {
        val logbook = FakeLogbook(LogbookKnown(setOf("n:AI201:2026-01-10"), emptySet(), emptySet()))
        val vm = viewModel(listOf(event("p1", "AI 201 DEL → BOM", "2026-01-10"), event("p2", "AI 202 DEL → BOM", "2026-02-10")), Scripted(), logbook)
        vm.start()
        val results = vm.state.value as CalendarImportState.Results
        assertEquals(FindState.IN_PASSPORT, results.past.single { it.flight == "AI 201" }.state)
        vm.addSelected()
        assertEquals(listOf("AI 202"), logbook.calls.single().map { "${it.carrier} ${it.number}" })
    }
}
