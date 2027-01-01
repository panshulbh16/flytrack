package app.flytrack.feature.leave

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import app.flytrack.core.estimate.GeoPoint
import app.flytrack.core.model.FlightStatus
import app.flytrack.feature.radar.CoarseLocationProvider
import app.flytrack.feature.radar.LocationResult
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeFlightRepository
import app.flytrack.testing.MainDispatcherRule
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.cancel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

class FakeTravelTimeStore : TravelTimeStore {
    private val minutes = MutableStateFlow<Map<Triple<String, String, String>, Int?>>(emptyMap())
    override fun travelMinutes(userId: String, flightId: String, iata: String): Flow<Int?> = minutes.map { it[Triple(userId, flightId, iata)] }
    override suspend fun setTravelMinutes(userId: String, flightId: String, iata: String, minutes: Int?) {
        this.minutes.value = this.minutes.value + (Triple(userId, flightId, iata) to minutes)
    }
}

class FakeReminderScheduler : LeaveReminderScheduler {
    val scheduled = mutableMapOf<String, Instant>()
    val cancelled = mutableListOf<String>()
    val owners = mutableMapOf<String, String>()
    override fun schedule(flightId: String, at: Instant, userId: String) {
        owners[flightId] = userId
        scheduled[flightId] = at
    }

    override fun cancel(flightId: String, userId: String) {
        if (owners[flightId] != userId) return
        owners.remove(flightId)
        scheduled.remove(flightId)
        cancelled += flightId
    }
}

private class DriveLocationProvider : CoarseLocationProvider {
    var result: LocationResult = LocationResult.Found(GeoPoint(TestData.DEL.lat + 0.1, TestData.DEL.lon))
    var requests = 0
    override fun hasPermission() = result != LocationResult.NoPermission
    override suspend fun current(): LocationResult {
        requests++
        return result
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class WhenToLeaveTest {
    @get:Rule val main = MainDispatcherRule()
    @get:Rule val folder = TemporaryFolder()

    private val flights = FakeFlightRepository()
    private val travel = FakeTravelTimeStore()
    private val location = DriveLocationProvider()
    private val scheduler = FakeReminderScheduler()
    private val clock = FakeClock()

    /**
     * The view model ticks every 30 s for as long as it lives, and runTest drains the shared scheduler at the
     * end, so the scope is cancelled after each test (also when an assertion fails). [setUp] runs before the
     * view model is created.
     */
    private fun vmTest(setUp: () -> Unit = {}, block: suspend TestScope.(WhenToLeaveViewModel) -> Unit) = runTest {
        setUp()
        val vm = WhenToLeaveViewModel(TestData.FLIGHT_ID, flights, travel, location, scheduler, clock)
        try {
            block(vm)
        } finally {
            vm.viewModelScope.cancel()
        }
    }

    // ---- pure state ------------------------------------------------------------------------------

    @Test fun hiddenUntilProStateIsKnown() {
        assertEquals(WhenToLeaveUiState.Hidden, whenToLeaveState(TestData.tracked(), 60, false, null, TestData.NOW))
        assertEquals(WhenToLeaveUiState.Hidden, whenToLeaveState(null, 60, false, true, TestData.NOW))
    }

    @Test fun availableForFreeUsersOnUpcomingFlightsOnly() {
        assertTrue(whenToLeaveState(TestData.tracked(), 60, false, false, TestData.NOW) is WhenToLeaveUiState.Ready)
        val gone = TestData.flight(status = FlightStatus.CANCELLED)
        assertEquals(WhenToLeaveUiState.Hidden, whenToLeaveState(TestData.tracked(gone), 60, false, false, TestData.NOW))
    }

    @Test fun readyForPro() {
        val state = whenToLeaveState(TestData.tracked(), 45, false, true, TestData.NOW) as WhenToLeaveUiState.Ready
        assertEquals("DEL", state.depIata)
        assertEquals("New Delhi", state.depCity)
        assertEquals(45, state.plan.travelMinutes)
        assertTrue(state.reminderAhead)
    }

    @Test fun reminderActions() {
        val ready = whenToLeaveState(TestData.tracked(), 60, false, true, TestData.NOW) as WhenToLeaveUiState.Ready
        assertEquals(ReminderAction.Schedule(ready.plan.reminderAt, TestData.USER_ID), reminderAction(ready, proKnown = true))
        assertEquals(ReminderAction.Keep, reminderAction(ready.copy(reminderAhead = false), proKnown = true))
        assertEquals(ReminderAction.Cancel, reminderAction(WhenToLeaveUiState.Locked, proKnown = true))
        assertEquals(ReminderAction.Cancel, reminderAction(WhenToLeaveUiState.Hidden, proKnown = true))
        assertEquals(ReminderAction.Keep, reminderAction(WhenToLeaveUiState.Hidden, proKnown = false))
    }

    // ---- worker decision -------------------------------------------------------------------------

    @Test fun workerDecision() {
        val plan = leavePlan(TestData.flight(), 60, false, TestData.NOW)!!
        assertEquals(ReminderDecision.Skip, reminderDecision(null, eligible = true, now = TestData.NOW))
        assertEquals(ReminderDecision.Skip, reminderDecision(plan, eligible = false, now = plan.reminderAt))
        assertEquals(ReminderDecision.Notify(plan), reminderDecision(plan, eligible = true, now = plan.reminderAt))
        assertEquals(ReminderDecision.Notify(plan), reminderDecision(plan, eligible = true, now = plan.reminderAt - 1.minutes))
        // A delay moved the plan: fire later.
        assertEquals(ReminderDecision.Reschedule(plan.reminderAt), reminderDecision(plan, eligible = true, now = plan.reminderAt - 30.minutes))
        // Woken long after "leave by": too late to be useful.
        assertEquals(ReminderDecision.Skip, reminderDecision(plan, eligible = true, now = plan.leaveBy + 31.minutes))
        assertEquals(ReminderDecision.Notify(plan), reminderDecision(plan, eligible = true, now = plan.leaveBy + 10.minutes))
        // An earlier departure moved leaveBy 30 min before the time the job was set for: still sent.
        assertEquals(ReminderDecision.Notify(plan), reminderDecision(plan, eligible = true, now = plan.leaveBy + 31.minutes, scheduledAt = plan.leaveBy + 30.minutes))
    }

    @Test fun workerWaitsForTheStoredSessionBeforeReadingPro() = runTest {
        val session = MutableStateFlow<app.flytrack.data.repo.SessionState>(app.flytrack.data.repo.SessionState.Loading)
        // Still loading: times out (the worker retries instead of treating a Pro user as free).
        assertEquals(false, awaitSessionKnown(session, timeout = 1.minutes))
        session.value = app.flytrack.data.repo.SessionState.SignedIn(TestData.USER_ID, isAnonymous = true, email = null)
        assertEquals(true, awaitSessionKnown(session, timeout = 1.minutes))
        session.value = app.flytrack.data.repo.SessionState.SignedOut
        assertEquals(true, awaitSessionKnown(session, timeout = 1.minutes))
    }

    // ---- view model ------------------------------------------------------------------------------

    @Test fun keepsReminderWhenProExpires() = vmTest({ flights.setTracked(TestData.tracked()) }) { vm ->
        vm.setProAccess(true)
        val ready = vm.uiState.first { it is WhenToLeaveUiState.Ready } as WhenToLeaveUiState.Ready
        assertEquals(ready.plan.reminderAt, scheduler.scheduled[TestData.FLIGHT_ID])

        vm.setProAccess(false)
        assertTrue(vm.uiState.value is WhenToLeaveUiState.Ready)
        assertEquals(ready.plan.reminderAt, scheduler.scheduled[TestData.FLIGHT_ID])
    }

    @Test fun driveEstimateIsOptInAndMovesTheReminder() = vmTest({ flights.setTracked(TestData.tracked()) }) { vm ->
        vm.setProAccess(true)
        val before = vm.uiState.first { it is WhenToLeaveUiState.Ready } as WhenToLeaveUiState.Ready
        assertEquals(60, before.plan.travelMinutes)
        assertEquals(0, location.requests)
        vm.useLocation(granted = true)
        val after = vm.uiState.first { (it as? WhenToLeaveUiState.Ready)?.driveStatus == DriveStatus.ESTIMATED } as WhenToLeaveUiState.Ready
        assertEquals(1, location.requests)
        assertEquals(30, after.plan.travelMinutes)
        assertEquals(30, travel.travelMinutes(TestData.USER_ID, TestData.FLIGHT_ID, "DEL").first())
        assertEquals(before.plan.leaveBy + 30.minutes, after.plan.leaveBy)
        assertEquals(after.plan.reminderAt, scheduler.scheduled[TestData.FLIGHT_ID])
    }

    @Test fun longerDriveCancelsObsoleteFutureReminderIfItIsAlreadyTimeToLeave() = vmTest({
        clock.current = Instant.parse("2026-11-25T10:00:00Z")
        location.result = LocationResult.Found(GeoPoint(TestData.DEL.lat + 0.3, TestData.DEL.lon))
        flights.setTracked(TestData.tracked())
    }) { vm ->
        vm.setProAccess(true)
        vm.uiState.first { it is WhenToLeaveUiState.Ready }
        assertEquals(Instant.parse("2026-11-25T10:15:00Z"), scheduler.scheduled[TestData.FLIGHT_ID])
        vm.useLocation(granted = true)
        val ready = vm.uiState.first { (it as? WhenToLeaveUiState.Ready)?.driveStatus == DriveStatus.ESTIMATED } as WhenToLeaveUiState.Ready
        assertEquals(90, ready.plan.travelMinutes)
        assertEquals(false, ready.reminderAhead)
        assertTrue(scheduler.scheduled.isEmpty())
        assertEquals(listOf(TestData.FLIGHT_ID), scheduler.cancelled)
    }

    @Test fun sameFlightOnAnotherAccountUsesItsOwnEstimateAndReminder() = vmTest({ flights.setTracked(TestData.tracked()) }) { vm ->
        travel.setTravelMinutes(TestData.USER_ID, TestData.FLIGHT_ID, "DEL", 30)
        vm.setProAccess(true)
        val first = vm.uiState.first { it is WhenToLeaveUiState.Ready } as WhenToLeaveUiState.Ready
        assertEquals(30, first.plan.travelMinutes)
        assertEquals(TestData.USER_ID, scheduler.owners[TestData.FLIGHT_ID])
        flights.setTracked(TestData.tracked(tracking = TestData.tracking(userId = "other-user")))
        val second = vm.uiState.first { (it as? WhenToLeaveUiState.Ready)?.userId == "other-user" } as WhenToLeaveUiState.Ready
        assertEquals(60, second.plan.travelMinutes)
        assertEquals(DriveStatus.DEFAULT, second.driveStatus)
        assertEquals("other-user", scheduler.owners[TestData.FLIGHT_ID])
        assertEquals(second.plan.reminderAt, scheduler.scheduled[TestData.FLIGHT_ID])
        assertEquals(0, location.requests)
    }

    @Test fun deniedPermissionRestoresDefaultWithoutReadingLocation() = vmTest({ flights.setTracked(TestData.tracked()) }) { vm ->
        travel.setTravelMinutes(TestData.USER_ID, TestData.FLIGHT_ID, "DEL", 90)
        vm.setProAccess(true)
        vm.uiState.first { (it as? WhenToLeaveUiState.Ready)?.driveStatus == DriveStatus.ESTIMATED }
        vm.useLocation(granted = false)
        val ready = vm.uiState.first { (it as? WhenToLeaveUiState.Ready)?.driveStatus == DriveStatus.UNAVAILABLE } as WhenToLeaveUiState.Ready
        assertEquals(0, location.requests)
        assertEquals(60, ready.plan.travelMinutes)
        assertEquals(ready.plan.reminderAt, scheduler.scheduled[TestData.FLIGHT_ID])
    }

    @Test fun missingFixKeepsFallbackReminder() = vmTest({ flights.setTracked(TestData.tracked()) }) { vm ->
        location.result = LocationResult.Unavailable
        vm.setProAccess(true)
        vm.uiState.first { it is WhenToLeaveUiState.Ready }
        vm.useLocation(granted = true)
        val ready = vm.uiState.first { (it as? WhenToLeaveUiState.Ready)?.driveStatus == DriveStatus.UNAVAILABLE } as WhenToLeaveUiState.Ready
        assertEquals(1, location.requests)
        assertEquals(60, ready.plan.travelMinutes)
        assertEquals(ready.plan.reminderAt, scheduler.scheduled[TestData.FLIGHT_ID])
    }

    @Test fun archivedFlightHasNoCard() = vmTest({ flights.setTracked(TestData.tracked(tracking = TestData.tracking(archivedAt = TestData.NOW))) }) { vm ->
        vm.setProAccess(true)
        assertEquals(WhenToLeaveUiState.Hidden, vm.uiState.value)
    }

    // ---- DataStore -------------------------------------------------------------------------------

    @Test fun dataStoreKeepsOnlyFlightSpecificEstimates() = runTest {
        val dispatcher = UnconfinedTestDispatcher(testScheduler)
        val file = File(folder.root, "leave.preferences_pb")
        val store = DataStoreTravelTimeStore(
            PreferenceDataStoreFactory.create(scope = kotlinx.coroutines.CoroutineScope(backgroundScope.coroutineContext + dispatcher)) { file },
        )
        assertEquals(null, store.travelMinutes(TestData.USER_ID, "flight1", "DEL").first())
        store.setTravelMinutes(TestData.USER_ID, "flight1", "del", 75)
        store.setTravelMinutes(TestData.USER_ID, "flight1", "BOM", 9_999)
        assertEquals(75, store.travelMinutes(TestData.USER_ID, "flight1", "DEL").first())
        assertEquals(LeaveRules.MAX_TRAVEL_MIN, store.travelMinutes(TestData.USER_ID, "flight1", "BOM").first())
        assertEquals(null, store.travelMinutes(TestData.USER_ID, "flight2", "DEL").first())
        assertEquals(null, store.travelMinutes("other-user", "flight1", "DEL").first())
        store.setTravelMinutes(TestData.USER_ID, "flight1", "DEL", null)
        assertEquals(null, store.travelMinutes(TestData.USER_ID, "flight1", "DEL").first())
    }
}
