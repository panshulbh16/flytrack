package app.flytrack.feature.airtime

import app.flytrack.core.result.ActionResult
import app.flytrack.data.remote.BackendException
import app.flytrack.feature.airtime.AirTimeFixtures.json
import app.flytrack.feature.calendarimport.AddLegsResult
import app.flytrack.feature.calendarimport.LogbookLegRequest
import app.flytrack.feature.calendarimport.LogbookRepository
import app.flytrack.feature.calendarimport.LogbookResult
import app.flytrack.feature.passport.FakeTravelApi
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.MainDispatcherRule
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.IOException

/** The Flight log list (docs/AIR_TIME_SPEC.md 11.2, W4): debounce, sort, paging and the free plan's last row. */
@OptIn(ExperimentalCoroutinesApi::class)
class FlightLogViewModelTest {
    @get:Rule val main = MainDispatcherRule()

    /** How many flights the fake server holds, and what it says about the free plan. */
    private var total = 120
    private var proLimited = false
    private var hidden = 0

    private val api = FakeTravelApi().apply {
        pastFlightsAnswer = { year, sort, query, limit, offset -> page(year, sort, query, limit, offset) }
    }
    private val logbook = FakeLogbook()
    private val settings = app.flytrack.testing.FakeSettingsStore()

    private fun vm() = FlightLogViewModel(SupabaseAirTimeRepository(api, FakeAuthRepository(), UnconfinedTestDispatcher()), logbook, settings)

    /** A page as the server builds it: ids by position, one group per sort, counts over the whole set. */
    private fun page(year: Int?, sort: String, query: String?, limit: Int, offset: Int): JsonObject {
        val matching = if (query == "nothing") 0 else total
        val rows = (offset until minOf(offset + limit, matching)).joinToString(",") { i ->
            val src = if (i % 10 == 9) "calendar" else "tracked"
            """{"id":"${if (src == "calendar") "l" else "t"}:$i","src":"$src","flight_id":${if (src == "tracked") "\"f$i\"" else "null"},
               "logbook_id":${if (src == "calendar") "\"leg$i\"" else "null"},"carrier":"6E","number":"$i","date":"2026-01-01",
               "dep":"DEL","arr":"BOM","group":"$sort"}"""
        }
        return json(
            """{"scope":"${if (proLimited) "last12" else if (year == null) "all" else "year"}","year":$year,"sort":"$sort",
                "q":${query?.let { "\"$it\"" }},"pro_limited":$proLimited,"hidden":$hidden,"total":$matching,"limit":$limit,
                "offset":$offset,"has_more":${offset + limit < matching},
                "groups":[{"key":"$sort","count":$matching}],"rows":[$rows]}""",
        ) as JsonObject
    }

    private fun logCalls() = api.calls.filter { it.startsWith("myPastFlights") }

    @Test
    fun `the first chip loads the first page of fifty`() = runTest {
        val vm = vm()
        assertEquals(FlightLogStatus.LOADING, vm.uiState.value.status)
        assertTrue("nothing is asked before the chip is known", api.calls.isEmpty())
        vm.setYear(null)
        val state = vm.uiState.value
        assertEquals(FlightLogStatus.LOADED, state.status)
        assertEquals(50, state.rows.size)
        assertEquals(120, state.total)
        assertTrue(state.hasMore)
        assertEquals(listOf(120), state.sections.map { it.count })
        assertEquals(listOf("myPastFlights(null, date_desc, null, 50, 0)"), logCalls())
        vm.setYear(null)
        assertEquals("the same chip asks nothing", 1, logCalls().size)
    }

    @Test
    fun `W4 the next page is appended and the last page ends the paging`() = runTest {
        val vm = vm()
        vm.setYear(2026)
        vm.loadMore()
        assertEquals(100, vm.uiState.value.rows.size)
        assertEquals("t:0", vm.uiState.value.rows.first().id)
        assertEquals("t:50", vm.uiState.value.rows[50].id)
        assertTrue(vm.uiState.value.hasMore)
        vm.loadMore()
        assertEquals(120, vm.uiState.value.rows.size)
        assertFalse(vm.uiState.value.hasMore)
        vm.loadMore()
        assertEquals(
            listOf(
                "myPastFlights(2026, date_desc, null, 50, 0)",
                "myPastFlights(2026, date_desc, null, 50, 50)",
                "myPastFlights(2026, date_desc, null, 50, 100)",
            ),
            logCalls(),
        )
        assertEquals("no row twice", 120, vm.uiState.value.rows.map { it.id }.toSet().size)
    }

    @Test
    fun `W4 the query is sent 300 ms after the last keystroke and starts again from the first page`() = runTest {
        val vm = vm()
        vm.setYear(null)
        vm.loadMore()
        assertEquals(100, vm.uiState.value.rows.size)

        vm.onQueryChange("in")
        advanceTimeBy(200)
        vm.onQueryChange("  indigo ")
        advanceTimeBy(299)
        runCurrent()
        assertEquals("still waiting for the typing to stop", 2, logCalls().size)
        assertEquals("  indigo ", vm.uiState.value.queryText)
        advanceTimeBy(2)
        runCurrent()
        assertEquals("myPastFlights(null, date_desc, indigo, 50, 0)", logCalls().last())
        assertEquals(3, logCalls().size)
        assertEquals("paging starts over", 50, vm.uiState.value.rows.size)
        assertEquals("indigo", vm.uiState.value.query)

        // The next page keeps the query.
        vm.loadMore()
        assertEquals("myPastFlights(null, date_desc, indigo, 50, 50)", logCalls().last())

        // Clearing the field sends no query; spaces alone change nothing.
        vm.onQueryChange("")
        advanceTimeBy(301)
        runCurrent()
        assertEquals("myPastFlights(null, date_desc, null, 50, 0)", logCalls().last())
        val before = logCalls().size
        vm.onQueryChange("   ")
        advanceTimeBy(301)
        runCurrent()
        assertEquals(before, logCalls().size)
    }

    @Test
    fun `a long query is cut to 40 characters`() = runTest {
        val vm = vm()
        vm.setYear(null)
        vm.onQueryChange("x".repeat(60))
        advanceTimeBy(301)
        runCurrent()
        assertEquals("myPastFlights(null, date_desc, ${"x".repeat(40)}, 50, 0)", logCalls().last())
    }

    @Test
    fun `a search that finds nothing is its own state`() = runTest {
        val vm = vm()
        vm.setYear(null)
        vm.onQueryChange("nothing")
        advanceTimeBy(301)
        runCurrent()
        assertTrue(vm.uiState.value.noResults)
        assertFalse(vm.uiState.value.isEmpty)
    }

    @Test
    fun `W4 a sort change keeps the query and the year and starts again from the first page`() = runTest {
        val vm = vm()
        vm.setYear(2025)
        vm.onQueryChange("del")
        advanceTimeBy(301)
        runCurrent()
        vm.loadMore()
        assertEquals(100, vm.uiState.value.rows.size)

        vm.onSortChip(SortChip.AIRLINE)
        assertEquals(FlightLogSort.AIRLINE, vm.uiState.value.sort)
        assertEquals("myPastFlights(2025, airline, del, 50, 0)", logCalls().last())
        assertEquals(50, vm.uiState.value.rows.size)
        assertEquals(listOf("airline"), vm.uiState.value.sections.map { it.key })

        val before = logCalls().size
        vm.onSortChip(SortChip.AIRLINE)
        assertEquals("the selected chip asks nothing", before, logCalls().size)

        // Date flips its direction when tapped again.
        vm.onSortChip(SortChip.DATE)
        assertEquals("myPastFlights(2025, date_desc, del, 50, 0)", logCalls().last())
        vm.onSortChip(SortChip.DATE)
        assertEquals("myPastFlights(2025, date_asc, del, 50, 0)", logCalls().last())
    }

    @Test
    fun `a new chip starts again and keeps the sort and the query`() = runTest {
        val vm = vm()
        vm.setYear(null)
        vm.onSortChip(SortChip.FROM)
        vm.setYear(2024)
        assertEquals("myPastFlights(2024, from, null, 50, 0)", logCalls().last())
        assertEquals(2024, vm.uiState.value.year)
    }

    @Test
    fun `W4 the older-flights row shows only when the answer was cut, at the end of the list`() = runTest {
        total = 60
        val vm = vm()
        vm.setYear(null)
        assertFalse("not limited", vm.uiState.value.showsHiddenRow)

        proLimited = true
        hidden = 12
        vm.refresh()
        assertEquals(12, vm.uiState.value.hidden)
        assertFalse("more rows to load first", vm.uiState.value.showsHiddenRow)
        vm.loadMore()
        assertTrue(vm.uiState.value.showsHiddenRow)

        // Limited with nothing hidden: no row.
        hidden = 0
        vm.refresh()
        vm.loadMore()
        assertFalse(vm.uiState.value.showsHiddenRow)

        // An old year of a free account: no rows at all, and the row still tells why.
        total = 0
        hidden = 25
        vm.setYear(2023)
        assertTrue(vm.uiState.value.isEmpty)
        assertTrue(vm.uiState.value.showsHiddenRow)
    }

    @Test
    fun `buying Pro loads the list again so the hidden flights appear`() = runTest {
        total = 20
        proLimited = true
        hidden = 12
        val vm = vm()
        vm.onPlan(isPro = false)
        vm.setYear(null)
        assertTrue(vm.uiState.value.showsHiddenRow)
        val before = api.calls.size

        vm.onPlan(isPro = false)
        assertEquals("the same plan loads nothing", before, api.calls.size)

        proLimited = false
        hidden = 0
        vm.onPlan(isPro = true)
        assertEquals(before + 1, api.calls.size)
        assertFalse(vm.uiState.value.showsHiddenRow)
    }

    @Test
    fun `a first page that fails is a typed state and Try again loads it`() = runTest {
        api.pastFlightsFailure = BackendException.Network(IOException("down"))
        val vm = vm()
        vm.setYear(null)
        assertEquals(FlightLogStatus.OFFLINE, vm.uiState.value.status)
        api.pastFlightsFailure = BackendException.Http(500, null, "boom")
        vm.refresh()
        assertEquals(FlightLogStatus.FAILED, vm.uiState.value.status)
        api.pastFlightsFailure = null
        vm.refresh()
        assertEquals(FlightLogStatus.LOADED, vm.uiState.value.status)
        assertEquals(50, vm.uiState.value.rows.size)
    }

    @Test
    fun `a next page that fails keeps the rows and offers Try again`() = runTest {
        val vm = vm()
        vm.setYear(null)
        api.pastFlightsFailure = BackendException.Network(IOException("down"))
        vm.loadMore()
        val failed = vm.uiState.value
        assertEquals(FlightLogStatus.LOADED, failed.status)
        assertEquals(50, failed.rows.size)
        assertTrue(failed.moreFailed)
        assertFalse(failed.loadingMore)
        val before = logCalls().size
        vm.loadMore()
        assertEquals("scrolling does not hammer a failing page", before, logCalls().size)

        api.pastFlightsFailure = null
        vm.retryMore()
        assertEquals(100, vm.uiState.value.rows.size)
        assertFalse(vm.uiState.value.moreFailed)
    }

    @Test
    fun `a failed pull to refresh keeps the rows`() = runTest {
        val vm = vm()
        vm.setYear(null)
        api.pastFlightsFailure = BackendException.Network(IOException("down"))
        vm.refresh()
        assertEquals(FlightLogStatus.LOADED, vm.uiState.value.status)
        assertEquals(50, vm.uiState.value.rows.size)
        assertFalse(vm.uiState.value.refreshing)
    }

    @Test
    fun `removing a calendar flight reloads the list and tells the caller`() = runTest {
        val vm = vm()
        vm.setYear(null)
        var invalidated = 0
        vm.removeCalendarFlight("leg9") { invalidated++ }
        assertEquals(listOf("leg9"), logbook.deleted)
        assertEquals(1, invalidated)
        assertEquals(FlightLogMessage.REMOVED, vm.uiState.value.message)
        assertEquals(2, logCalls().size)
        vm.messageShown()
        assertNull(vm.uiState.value.message)

        logbook.deleteResult = ActionResult.Offline
        vm.removeCalendarFlight("leg19") { invalidated++ }
        assertEquals(FlightLogMessage.REMOVE_FAILED, vm.uiState.value.message)
        assertEquals(1, invalidated)
        assertEquals(2, logCalls().size)
    }

    private class FakeLogbook : LogbookRepository {
        var deleteResult: ActionResult = ActionResult.Success
        val deleted = mutableListOf<String>()

        override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult = AddLegsResult.NotConfigured

        override suspend fun deleteLeg(id: String): ActionResult {
            deleted += id
            return deleteResult
        }

        override suspend fun myLogbook(): LogbookResult = LogbookResult.NotConfigured
    }

    @Test
    fun `the density choice is kept on the phone and needs no new page`() = runTest {
        val vm = vm()
        vm.setYear(null)
        runCurrent()
        val calls = api.calls.size
        assertNull(vm.storedDensity.value)

        vm.setDensity(FlightLogDensity.COMPACT)
        runCurrent()
        assertEquals("compact", vm.storedDensity.value)
        assertEquals("compact", settings.density.value)
        assertEquals("a new view model reads the stored choice", "compact", vm().storedDensity.value)

        vm.setDensity(FlightLogDensity.COMFORTABLE)
        runCurrent()
        assertEquals("comfortable", settings.density.value)
        assertEquals("the server is not asked again", calls, api.calls.size)
    }
}
