package app.flytrack.feature.leave

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.model.TrackedFlightDetails
import app.flytrack.data.repo.FlightRepository
import app.flytrack.feature.flights.ticks
import app.flytrack.feature.radar.CoarseLocationProvider
import app.flytrack.feature.radar.LocationResult
import dagger.assisted.Assisted
import dagger.assisted.AssistedFactory
import dagger.assisted.AssistedInject
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.io.IOException
import kotlin.time.Clock
import kotlin.time.Instant

enum class DriveStatus { DEFAULT, LOCATING, ESTIMATED, UNAVAILABLE, SAVE_FAILED }

/** The "When to leave" card. */
sealed interface WhenToLeaveUiState {
    /** No card: not tracked (or archived), already gone, cancelled, or Pro state not known yet. */
    data object Hidden : WhenToLeaveUiState

    /** Free user on a flight without the trial: the teaser. */
    data object Locked : WhenToLeaveUiState

    data class Ready(
        val plan: LeavePlan,
        val userId: String,
        val depIata: String,
        /** City (or code) of the departure airport, for "to reach Delhi airport". */
        val depCity: String,
        val directionsUrl: String,
        /** The notification is (or will be) scheduled: its time is still ahead. */
        val reminderAhead: Boolean,
        val driveStatus: DriveStatus = DriveStatus.DEFAULT,
    ) : WhenToLeaveUiState
}

@OptIn(ExperimentalCoroutinesApi::class)
@HiltViewModel(assistedFactory = WhenToLeaveViewModel.Factory::class)
class WhenToLeaveViewModel @AssistedInject constructor(
    @Assisted private val flightId: String,
    flights: FlightRepository,
    private val travel: TravelTimeStore,
    private val location: CoarseLocationProvider,
    private val scheduler: LeaveReminderScheduler,
    private val clock: Clock,
) : ViewModel() {

    @AssistedFactory
    interface Factory {
        fun create(flightId: String): WhenToLeaveViewModel
    }

    /** Pro on this flight (Pro, or the trial flight); null until the screen says. */
    private val proAccess = MutableStateFlow<Boolean?>(null)

    private val trackedFlight = flights.observeTrackedFlight(flightId)
        .map { tracked -> tracked?.takeUnless { it.tracking.isArchived } }
        .distinctUntilChanged()

    private val requestStatus = MutableStateFlow<Pair<String, DriveStatus>?>(null)
    private val planInput: Flow<Pair<TrackedFlightDetails?, Int?>> = trackedFlight.flatMapLatest { f ->
        if (f == null) flowOf(null to null)
        else travel.travelMinutes(f.tracking.userId, flightId, f.flight.depIata).map { f to it }
    }

    val uiState: StateFlow<WhenToLeaveUiState> = combine(planInput, requestStatus, proAccess, clock.ticks()) { (f, estimate), status, pro, now ->
        val minutes = estimate ?: LeaveRules.DEFAULT_TRAVEL_MIN
        val card = whenToLeaveState(f, minutes, fogAtDep = false, proAccess = pro, now = now)
        if (card is WhenToLeaveUiState.Ready) {
            val currentStatus = status?.takeIf { it.first == card.userId }?.second
            card.copy(driveStatus = currentStatus ?: if (estimate == null) DriveStatus.DEFAULT else DriveStatus.ESTIMATED)
        } else {
            card
        }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, WhenToLeaveUiState.Hidden)

    init {
        // The reminder follows the plan while the screen is open; the worker re-checks it when it fires.
        viewModelScope.launch {
            var scheduledAt: Instant? = null
            var scheduledOwner: String? = null
            fun cancelOwned() {
                scheduledOwner?.let { scheduler.cancel(flightId, it) }
                scheduledOwner = null
                scheduledAt = null
            }
            uiState.map { state -> reminderAction(state, proKnown = proAccess.value != null) }
                .distinctUntilChanged()
                .collect { action ->
                    when (action) {
                        is ReminderAction.Schedule -> {
                            if (scheduledOwner != action.userId) cancelOwned()
                            scheduledOwner = action.userId
                            scheduler.schedule(flightId, action.at, action.userId)
                            scheduledAt = action.at
                        }
                        ReminderAction.Cancel -> {
                            cancelOwned()
                        }
                        ReminderAction.Keep -> {
                            // A longer drive can move leave-by into the past. Cancel the obsolete
                            // future job, but never interrupt a reminder that is already due.
                            if (scheduledAt?.let { it > clock.now() } == true) cancelOwned()
                            scheduledAt = null
                        }
                    }
                }
        }
    }

    fun setProAccess(pro: Boolean) {
        proAccess.value = pro
    }

    /** Called only after the user taps "Use current location". No background location access. */
    fun useLocation(granted: Boolean) {
        val state = uiState.value as? WhenToLeaveUiState.Ready ?: return
        if (requestStatus.value?.second == DriveStatus.LOCATING) return
        requestStatus.value = state.userId to DriveStatus.LOCATING
        viewModelScope.launch {
            val airport = trackedFlight.first()?.takeIf {
                it.tracking.userId == state.userId && it.flight.depIata == state.depIata
            }?.flight?.depAirport
            val estimate = if (granted && airport != null) {
                try {
                    (location.current() as? LocationResult.Found)?.let { estimatedDriveMinutes(it.point, airport) }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: RuntimeException) {
                    // Revoked permission or a provider failure. Keep location details out of logs.
                    null
                }
            } else {
                null
            }
            try {
                travel.setTravelMinutes(state.userId, flightId, state.depIata, estimate)
                requestStatus.value = if (estimate == null) state.userId to DriveStatus.UNAVAILABLE else null
            } catch (_: IOException) {
                requestStatus.value = state.userId to DriveStatus.SAVE_FAILED
            }
        }
    }
}

/** The card for [tracked] at [now]; pure so it can be tested without a ViewModel. */
fun whenToLeaveState(tracked: TrackedFlightDetails?, travelMinutes: Int, fogAtDep: Boolean, proAccess: Boolean?, now: Instant): WhenToLeaveUiState {
    if (tracked == null || proAccess == null) return WhenToLeaveUiState.Hidden
    val flight = tracked.flight
    val plan = leavePlan(flight, travelMinutes, fogAtDep, now) ?: return WhenToLeaveUiState.Hidden
    return WhenToLeaveUiState.Ready(
        plan = plan,
        userId = tracked.tracking.userId,
        depIata = flight.depIata,
        depCity = flight.depAirport?.displayCity ?: flight.depIata,
        directionsUrl = directionsUrl(flight.depAirport, flight.depIata, flight.depTerminal),
        reminderAhead = plan.reminderAt > now,
    )
}

/** What the open screen does with the reminder job. */
sealed interface ReminderAction {
    data class Schedule(val at: Instant, val userId: String) : ReminderAction
    data object Cancel : ReminderAction
    data object Keep : ReminderAction
}

/** Schedule while the reminder time is ahead; cancel when there is no card for a known Pro state; else keep. */
fun reminderAction(state: WhenToLeaveUiState, proKnown: Boolean): ReminderAction = when (state) {
    is WhenToLeaveUiState.Ready -> if (state.reminderAhead) ReminderAction.Schedule(state.plan.reminderAt, state.userId) else ReminderAction.Keep
    WhenToLeaveUiState.Locked -> ReminderAction.Cancel
    WhenToLeaveUiState.Hidden -> if (proKnown) ReminderAction.Cancel else ReminderAction.Keep
}
