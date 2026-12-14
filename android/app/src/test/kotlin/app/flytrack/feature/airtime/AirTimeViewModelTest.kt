package app.flytrack.feature.airtime

import app.flytrack.core.result.ActionResult
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.data.repo.SessionState
import app.flytrack.feature.airtime.AirTimeFixtures.json
import app.flytrack.feature.airtime.AirTimeFixtures.with
import app.flytrack.feature.calendarimport.AddLegsResult
import app.flytrack.feature.calendarimport.Logbook
import app.flytrack.feature.calendarimport.LogbookKnown
import app.flytrack.feature.calendarimport.LogbookLeg
import app.flytrack.feature.calendarimport.LogbookLegRequest
import app.flytrack.feature.calendarimport.LogbookRepository
import app.flytrack.feature.calendarimport.LogbookResult
import app.flytrack.feature.passport.FakeTravelApi
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeClock
import app.flytrack.testing.MainDispatcherRule
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.LocalDate
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.IOException
import kotlin.time.Duration.Companion.minutes

/** The Air Time tab's store (docs/AIR_TIME_SPEC.md 11.2, W4), with the cases of the old stats screen's store. */
@OptIn(ExperimentalCoroutinesApi::class)
class AirTimeViewModelTest {
    @get:Rule val main = MainDispatcherRule()

    private val base = AirTimeFixtures.airTime
    private val api = FakeTravelApi().apply {
        passportAnswer = { year ->
            if (year == null) base else base.with("scope" to JsonPrimitive("year"), "year" to JsonPrimitive(year))
        }
        pastFlightsAnswer = { _, _, _, _, _ -> AirTimeFixtures.pastFlights }
    }
    private val auth = FakeAuthRepository()
    private val clock = FakeClock()
    private val logbook = FakeLogbook()

    private fun vm(io: CoroutineDispatcher = UnconfinedTestDispatcher()) =
        AirTimeViewModel(SupabaseAirTimeRepository(api, auth, io), clock, logbook)

    /** A store whose backend answers only when the test lets time run: what is shown in between can be looked at. */
    private fun TestScope.slowVm() = vm(StandardTestDispatcher(testScheduler))

    private fun passportCalls() = api.calls.filter { it.startsWith("myPassport") }

    @Test
    fun `buying Pro drops the answers that were cut to 12 months and loads again`() = runTest {
        var pro = false
        api.passportAnswer = { _ ->
            if (pro) base else base.with("scope" to JsonPrimitive("last12"), "pro_limited" to JsonPrimitive(true))
        }
        val vm = vm()
        vm.onPlan(isPro = false)
        assertTrue(vm.uiState.value.airTime!!.core.proLimited)
        assertEquals(1, passportCalls().size)

        // The same plan seen again (the tab came back on screen) loads nothing.
        vm.onPlan(isPro = false)
        assertEquals(1, passportCalls().size)

        pro = true
        vm.onPlan(isPro = true)
        assertEquals(2, passportCalls().size)
        assertFalse(vm.uiState.value.airTime!!.core.proLimited)
        assertTrue(vm.uiState.value.overviewIsAllTime)
    }

    @Test
    fun `a Pro account whose plan is only now known keeps its full answer`() = runTest {
        val vm = vm()
        vm.onPlan(isPro = false)
        vm.onPlan(isPro = true)
        assertEquals("nothing on screen was cut, so nothing is loaded again", 1, passportCalls().size)
    }

    @Test
    fun `opens on the overview, loads it once and then the flight log preview`() = runTest {
        val state = vm().uiState.value
        assertNull(state.selectedYear)
        assertEquals(2026, state.currentYear)
        assertTrue(state.content is AirTimeContent.Loaded)
        assertTrue("the server said all time", state.overviewIsAllTime)
        assertTrue(state.chipsKnown)
        assertEquals(listOf(2026, 2025, 2024, 2023), state.years)
        assertEquals(listOf(null, 2026, 2025, 2024, 2023), state.chips(isPro = false).map { it.year })
        assertEquals(ChipKind.ALL, state.chips(isPro = false).first().kind)
        assertEquals(2, state.preview.size)
        assertNull("no card outside the current year's chip", state.yearCard)
        assertEquals(listOf("myPassport(null)", "myPastFlights(null, date_desc, null, 5, 0)"), api.calls)
    }

    @Test
    fun `a year chip asks for that year and the current year shows the year card`() = runTest {
        val vm = vm()
        vm.select(2026)
        assertEquals(2026, vm.uiState.value.selectedYear)
        assertNotNull(vm.uiState.value.yearCard)
        vm.select(2025)
        assertNull("only the current year has the card", vm.uiState.value.yearCard)
        assertEquals(listOf("myPassport(null)", "myPassport(2026)", "myPassport(2025)"), passportCalls())
        assertTrue("myPastFlights(2025, date_desc, null, 5, 0)" in api.calls)
    }

    @Test
    fun `W4 a chip change uses the cache at once and then refreshes`() = runTest {
        val vm = slowVm()
        assertEquals("a chip without numbers shows skeletons", AirTimeContent.Loading, vm.uiState.value.content)
        advanceUntilIdle()
        vm.select(2025)
        assertEquals(AirTimeContent.Loading, vm.uiState.value.content)
        advanceUntilIdle()
        assertEquals(2, passportCalls().size)

        // Back to the overview: its numbers are there before the backend answers again.
        vm.select(null)
        val shown = vm.uiState.value
        assertNull(shown.selectedYear)
        assertEquals(53, shown.airTime?.core?.flights)
        assertEquals(2, shown.preview.size)
        assertFalse("a background refresh shows no pull indicator", shown.refreshing)
        assertEquals("nothing asked yet", 2, passportCalls().size)

        api.passportAnswer = { base.with("flights" to JsonPrimitive(54)) }
        advanceUntilIdle()
        assertEquals(listOf("myPassport(null)", "myPassport(2025)", "myPassport(null)"), passportCalls())
        assertEquals("the refreshed numbers replace the cached ones", 54, vm.uiState.value.airTime?.core?.flights)
    }

    @Test
    fun `the last answer stays for the map while a chip loads, but not for another account`() = runTest {
        val vm = slowVm()
        assertNull(vm.uiState.value.lastAirTime)
        advanceUntilIdle()
        val overview = vm.uiState.value.airTime
        vm.select(2025)
        assertEquals(AirTimeContent.Loading, vm.uiState.value.content)
        assertEquals(overview, vm.uiState.value.lastAirTime)
        advanceUntilIdle()
        assertEquals(vm.uiState.value.airTime, vm.uiState.value.lastAirTime)

        auth.setSession(SessionState.SignedIn("someone-else", isAnonymous = false, email = "other@example.com"))
        assertEquals(AirTimeContent.Loading, vm.uiState.value.content)
        assertNull("nothing of the previous account is drawn", vm.uiState.value.lastAirTime)
    }

    @Test
    fun `selecting the chip that is already selected asks nothing`() = runTest {
        val vm = vm()
        vm.select(null)
        assertEquals(1, passportCalls().size)
    }

    @Test
    fun `W4 an error with cached numbers keeps them and says so once`() = runTest {
        val vm = vm()
        api.failure = BackendException.Network(IOException("down"))
        vm.refresh()
        val state = vm.uiState.value
        assertTrue(state.content is AirTimeContent.Loaded)
        assertFalse(state.refreshing)
        assertEquals(AirTimeNotice.LOAD_FAILED, state.notice)
        vm.noticeShown()
        assertNull(vm.uiState.value.notice)

        // The same when a cached chip is selected again and its background refresh fails.
        api.failure = null
        vm.select(2025)
        api.failure = BackendException.Http(500, null, "boom")
        vm.select(null)
        assertEquals(53, vm.uiState.value.airTime?.core?.flights)
        assertEquals(AirTimeNotice.LOAD_FAILED, vm.uiState.value.notice)
    }

    @Test
    fun `W4 an error without cached numbers is a typed state`() = runTest {
        api.failure = BackendException.Network(IOException("down"))
        assertEquals(AirTimeContent.Offline, vm().uiState.value.content)

        api.failure = null
        auth.nextResult = AuthResult.NotConfigured
        assertEquals(AirTimeContent.NotConfigured, vm().uiState.value.content)

        auth.nextResult = null
        api.failure = BackendException.Http(500, null, "boom")
        val failed = vm()
        assertEquals(AirTimeContent.Failed, failed.uiState.value.content)
        assertNull("the error block says it; no snackbar on top", failed.uiState.value.notice)

        // "Try again" loads it.
        api.failure = null
        failed.refresh()
        assertTrue(failed.uiState.value.content is AirTimeContent.Loaded)
    }

    @Test
    fun `a chip that fails to load does not hide the chips`() = runTest {
        val vm = vm()
        api.failure = BackendException.Network(IOException("down"))
        vm.select(2024)
        assertEquals(AirTimeContent.Offline, vm.uiState.value.content)
        assertEquals(2024, vm.uiState.value.selectedYear)
        assertEquals(listOf(2026, 2025, 2024, 2023), vm.uiState.value.years)
    }

    @Test
    fun `an unreadable answer is a failure, not a crash`() = runTest {
        api.passportAnswer = { json("""{"flights": "many"}""").jsonObject }
        assertEquals(AirTimeContent.Failed, vm().uiState.value.content)
    }

    @Test
    fun `a failed preview keeps the numbers and hides nothing else`() = runTest {
        api.pastFlightsFailure = BackendException.Network(IOException("down"))
        val state = vm().uiState.value
        assertTrue(state.content is AirTimeContent.Loaded)
        assertTrue(state.preview.isEmpty())
        assertNull(state.notice)
    }

    @Test
    fun `W4 removing a calendar flight forgets every cached answer`() = runTest {
        val vm = slowVm()
        advanceUntilIdle()
        vm.select(2025)
        advanceUntilIdle()
        vm.select(null)
        advanceUntilIdle()
        val before = passportCalls().size

        vm.removeLogbookLeg("leg-1")
        advanceUntilIdle()
        assertEquals(listOf("leg-1"), logbook.deleted)
        assertEquals(AirTimeNotice.LEG_REMOVED, vm.uiState.value.notice)
        assertEquals("the selected chip was loaded again", before + 1, passportCalls().size)
        assertEquals(2, logbook.reads)

        // 2025 was cached before the removal; now it has to be loaded again.
        vm.select(2025)
        assertEquals(AirTimeContent.Loading, vm.uiState.value.content)
        advanceUntilIdle()
        assertTrue(vm.uiState.value.content is AirTimeContent.Loaded)
    }

    @Test
    fun `a failed removal says so and keeps the cache`() = runTest {
        val vm = vm()
        logbook.deleteResult = ActionResult.Offline
        val before = api.calls.size
        vm.removeLogbookLeg("leg-1")
        assertEquals(AirTimeNotice.LEG_REMOVE_FAILED, vm.uiState.value.notice)
        assertEquals(before, api.calls.size)

        // Gone already on another device counts as removed.
        logbook.deleteResult = ActionResult.NotFound
        vm.removeLogbookLeg("leg-1")
        assertEquals(AirTimeNotice.LEG_REMOVED, vm.uiState.value.notice)
    }

    @Test
    fun `the calendar flights are loaded for the route map`() = runTest {
        logbook.legs = listOf(leg("leg-1"))
        assertEquals(listOf("leg-1"), vm().uiState.value.logbook.map { it.id })
    }

    @Test
    fun `C7 a selected year the server no longer lists falls back to the overview`() = runTest {
        val vm = vm()
        vm.select(2023)
        assertEquals(2023, vm.uiState.value.selectedYear)
        // The flights of 2023 are gone (removed on another device).
        api.passportAnswer = { year ->
            val gone = base.with("years" to json("[2026, 2025]"))
            if (year == null) gone else gone.with("scope" to JsonPrimitive("year"), "year" to JsonPrimitive(year), "flights" to JsonPrimitive(0))
        }
        vm.refresh()
        assertNull(vm.uiState.value.selectedYear)
        assertEquals(listOf(2026, 2025), vm.uiState.value.years)
        assertEquals(53, vm.uiState.value.airTime?.core?.flights)
    }

    @Test
    fun `a free account gets the last 12 months chip and locked years`() = runTest {
        api.passportAnswer = {
            base.with("scope" to JsonPrimitive("last12"), "pro_limited" to JsonPrimitive(true), "locked_years" to json("[2025, 2024, 2023]"))
        }
        val state = vm().uiState.value
        assertFalse(state.overviewIsAllTime)
        val chips = state.chips(isPro = false)
        assertEquals(ChipKind.LAST12, chips.first().kind)
        assertEquals(listOf(false, false, true, true, true), chips.map { it.locked })
        assertTrue(state.airTime!!.core.proLimited)
    }

    @Test
    fun `coming back to the tab reloads numbers that are old or failed`() = runTest {
        val vm = vm()
        vm.onShown()
        assertEquals("fresh numbers are left alone", 1, passportCalls().size)
        clock.advance(2.minutes)
        vm.onShown()
        assertEquals(2, passportCalls().size)

        api.failure = BackendException.Network(IOException("down"))
        vm.select(2024)
        assertEquals(AirTimeContent.Offline, vm.uiState.value.content)
        api.failure = null
        vm.onShown()
        assertTrue(vm.uiState.value.content is AirTimeContent.Loaded)
    }

    @Test
    fun `another account signing in forgets everything`() = runTest {
        val vm = vm()
        vm.select(2025)
        api.passportAnswer = { base.with("flights" to JsonPrimitive(7), "years" to json("[2026]")) }
        auth.setSession(SessionState.SignedIn("someone-else", isAnonymous = false, email = "other@example.com"))
        val state = vm.uiState.value
        assertNull(state.selectedYear)
        assertEquals(7, state.airTime?.core?.flights)
        assertEquals(listOf(2026), state.years)
    }

    private fun leg(id: String) = LogbookLeg(id, "6E", "2341", "6E 2341", "DEL", "BOM", LocalDate(2026, 3, 1), null, 1148, "calendar")

    private class FakeLogbook : LogbookRepository {
        var legs: List<LogbookLeg> = emptyList()
        var deleteResult: ActionResult = ActionResult.Success
        val deleted = mutableListOf<String>()
        var reads = 0

        override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult = AddLegsResult.NotConfigured

        override suspend fun deleteLeg(id: String): ActionResult {
            deleted += id
            return deleteResult
        }

        override suspend fun myLogbook(): LogbookResult {
            reads++
            return LogbookResult.Loaded(Logbook(legs, LogbookKnown.Empty))
        }
    }
}
