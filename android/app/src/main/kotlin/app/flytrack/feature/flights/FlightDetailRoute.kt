package app.flytrack.feature.flights

import app.flytrack.BuildConfig
import app.flytrack.feature.status.ProviderStatusNotice
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.feature.intel.rememberFlightIntelRefresh

/** Entry point of the flight detail screen; [flightId] is `flights.id`. */
@Composable
fun FlightDetailRoute(
    flightId: String,
    onBack: () -> Unit,
) {
    val viewModel = hiltViewModel<FlightDetailViewModel, FlightDetailViewModel.Factory>(key = flightId) { factory ->
        factory.create(flightId)
    }
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    // P3: the timeline, prediction, aircraft and connection blocks are asked again on pull-to-refresh.
    val refreshIntel = rememberFlightIntelRefresh(flightId)

    LaunchedEffect(state.isClosed) {
        if (state.isClosed) onBack()
    }

    FlightDetailScreen(
        state = state,
        onBack = onBack,
        onRefresh = {
            viewModel.refresh()
            refreshIntel()
        },
        onAlertChange = viewModel::setAlertEnabled,
        onTrack = viewModel::track,
        onArchiveChange = viewModel::setArchived,
        onUntrack = viewModel::untrack,
        onEditBooking = viewModel::openBookingEditor,
        onPnrChange = viewModel::onPnrChange,
        onSeatChange = viewModel::onSeatChange,
        onSaveBooking = viewModel::saveBooking,
        onDismissBookingEditor = viewModel::dismissBookingEditor,
        onMessageShown = viewModel::messageShown,
        onCabinChange = viewModel::onCabinChange,
        onShare = viewModel::share,
        onShareHandled = viewModel::shareHandled,
        // Launch core A.9: asked when the detail opens (at most once per ten minutes per app session).
        notice = {
            ProviderStatusNotice()
            if (BuildConfig.PLAY_BILLING_ENABLED && state.detail?.trackingState == app.flytrack.feature.flights.presentation.TrackingState.TRACKED) {
                SingleFlightPass(flightId, viewModel)
            }
        },
    )
}
