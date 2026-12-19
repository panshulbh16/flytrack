package app.flytrack.feature.calendarimport

import android.widget.Toast
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import app.flytrack.R
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.TrackingQuotaRepository
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.nav.LocalAppNavigator
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import javax.inject.Inject

/** The calendar cards of the Flights screen: the "New flight found" banner and the one-time promo card. */
data class CalendarCardsUiState(
    /** Pending finds to show (section 6.4); empty hides the banner. */
    val banner: List<PendingFind> = emptyList(),
    val promoDone: Boolean = true,
    val permissionGranted: Boolean = true,
    /** The banner entry whose Track is running. */
    val trackingId: String? = null,
) {
    /** Section 7.1: the promo shows once, without the permission, above a non-empty list. */
    fun showPromo(listEmpty: Boolean): Boolean = !promoDone && !permissionGranted && !listEmpty
}

sealed interface CalendarCardsEvent {
    data class Tracked(val flight: String) : CalendarCardsEvent
    data class Open(val action: FindAction) : CalendarCardsEvent
    data class Problem(val status: RowStatus) : CalendarCardsEvent
}

@HiltViewModel
class CalendarCardsViewModel @Inject constructor(
    private val store: CalendarImportStore,
    private val scanner: CalendarScanner,
    private val flights: FlightRepository,
    logbook: LogbookRepository,
    quota: TrackingQuotaRepository = TrackingQuotaRepository.None,
) : ViewModel() {

    private val permission = MutableStateFlow(scanner.hasPermission)
    private val tracking = MutableStateFlow<String?>(null)
    private val runner = CalendarBulkRunner(flights, logbook, quota)

    private val _events = Channel<CalendarCardsEvent>(Channel.BUFFERED)
    val events: Flow<CalendarCardsEvent> = _events.receiveAsFlow()

    val uiState: StateFlow<CalendarCardsUiState> = combine(
        store.state,
        flights.observeTrackedFlights(),
        permission,
        tracking,
    ) { state, tracked, granted, trackingId ->
        CalendarCardsUiState(
            banner = visibleBannerEntries(state.pending, scanner.today(), tracked.map { it.flight }),
            promoDone = state.promoDone,
            permissionGranted = granted,
            trackingId = trackingId,
        )
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), CalendarCardsUiState())

    /** Back on screen: the permission may have changed in Settings. */
    fun onResume() {
        permission.value = scanner.hasPermission
    }

    /** "Track" on a one-entry banner: the resolver of section 5.3 for that row alone. */
    fun track(entry: PendingFind) {
        if (tracking.value != null) return
        tracking.value = entry.id
        viewModelScope.launch {
            var final: RowStatus? = null
            runner.trackUpcoming(listOf(entry.toUpcomingRow())) { _, status -> if (status != RowStatus.SEARCHING) final = status }
            val status = final ?: RowStatus.FAILED
            when {
                status == RowStatus.TRACKED_NOW -> {
                    store.update(scanner.today()) { it.withoutPending(entry.id) }
                    _events.send(CalendarCardsEvent.Tracked(entry.flight))
                }
                status.needsPick -> {
                    store.update(scanner.today()) { it.withoutPending(entry.id) }
                    _events.send(CalendarCardsEvent.Open(FindAction.ByNumber(entry.flight, entry.date)))
                }
                else -> _events.send(CalendarCardsEvent.Problem(status))
            }
            tracking.value = null
        }
    }

    /** "Dismiss": never shown again. */
    fun dismiss(entries: List<PendingFind>) {
        viewModelScope.launch { store.update(scanner.today()) { it.dismiss(entries) } }
    }

    /** Either button of the promo card. */
    fun promoSeen() {
        viewModelScope.launch { store.update(scanner.today()) { it.copy(promoDone = true) } }
    }
}

/** Banner and promo, placed under the Gmail card. [listEmpty]: the empty state has its own "Find my flights". */
@Composable
fun CalendarFlightsCards(listEmpty: Boolean, onOpen: (FindAction) -> Unit) {
    val viewModel = hiltViewModel<CalendarCardsViewModel>()
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val navigator = LocalAppNavigator.current
    val context = LocalContext.current
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.onResume() }
    val upsellsHidden = LocalUpsellsHidden.current
    val paywall = LocalPaywallLauncher.current
    LaunchedEffect(viewModel) {
        viewModel.events.collect { event ->
            when (event) {
                is CalendarCardsEvent.Tracked ->
                    Toast.makeText(context, context.getString(R.string.calendarimport_banner_tracked, event.flight), Toast.LENGTH_SHORT).show()
                is CalendarCardsEvent.Open -> onOpen(event.action)
                // Pro tiers: the free plan is full. Not an error: say so and open the plans (crew mode: no Pro).
                is CalendarCardsEvent.Problem -> if (event.status == RowStatus.NEEDS_PRO && !upsellsHidden) {
                    Toast.makeText(context, R.string.calendarimport_status_needs_pro, Toast.LENGTH_LONG).show()
                    paywall.openPaywall()
                } else {
                    Toast.makeText(context, problemText(event.status), Toast.LENGTH_LONG).show()
                }
            }
        }
    }
    if (state.banner.isNotEmpty()) {
        CalendarImportBanner(
            entries = state.banner,
            trackingId = state.trackingId,
            onTrack = viewModel::track,
            onReview = navigator::openCalendarImport,
            onDismiss = viewModel::dismiss,
        )
    }
    if (state.showPromo(listEmpty)) {
        CalendarImportPromoCard(
            onFind = {
                viewModel.promoSeen()
                navigator.openCalendarImport()
            },
            onDismiss = viewModel::promoSeen,
        )
    }
}

@Composable
fun CalendarImportBanner(
    entries: List<PendingFind>,
    trackingId: String?,
    onTrack: (PendingFind) -> Unit,
    onReview: () -> Unit,
    onDismiss: (List<PendingFind>) -> Unit,
) {
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
    ) {
        Column(Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
                Icon(painterResource(R.drawable.ic_calendar), contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(8.dp))
                val one = entries.singleOrNull()
                Text(
                    if (one != null) {
                        stringResource(R.string.calendarimport_banner_one, one.flight, FlightTimeFormat.dayMonth(one.date))
                    } else {
                        pluralStringResource(R.plurals.calendarimport_banner_many, entries.size, entries.size)
                    },
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onBackground,
                )
            }
            Spacer(Modifier.height(12.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val one = entries.singleOrNull()
                if (one != null) {
                    PrimaryButton(
                        text = stringResource(R.string.calendarimport_banner_track),
                        onClick = { onTrack(one) },
                        loading = trackingId == one.id,
                        modifier = Modifier.weight(1f),
                    )
                } else {
                    PrimaryButton(text = stringResource(R.string.calendarimport_banner_review), onClick = onReview, modifier = Modifier.weight(1f))
                }
                SecondaryButton(
                    text = stringResource(R.string.calendarimport_banner_dismiss),
                    onClick = { onDismiss(entries) },
                    enabled = trackingId == null,
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
}

private fun problemText(status: RowStatus): Int = when (status) {
    RowStatus.LIMIT -> R.string.calendarimport_status_limit
    RowStatus.BUDGET -> R.string.import_budget_notice
    RowStatus.OFFLINE -> R.string.calendarimport_status_offline
    RowStatus.TRACKING_LIMIT -> R.string.calendarimport_status_tracking_limit
    RowStatus.NEEDS_PRO -> R.string.addflight_free_month_used
    else -> R.string.calendarimport_status_failed
}
