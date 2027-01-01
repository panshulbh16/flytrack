package app.flytrack.feature.flights

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import app.flytrack.R
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.feature.flights.presentation.TrackingState
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject

// Entry-scoped. Process recreation drops the return target and cannot replay a tap.
@HiltViewModel
class DetailAlertsNavigation @Inject constructor(val auth: AuthRepository) : ViewModel() {
    private val generation = auth.session.value
    private var returning: String? = null

    fun row(state: FlightDetailUiState, flight: String): String? {
        val owner = (generation as? SessionState.SignedIn)?.userId ?: return null
        if (generation !== auth.session.value || owner.isBlank() || auth.currentUserId != owner ||
            state.upcomingOwner != owner || flight.isBlank() || state.detail?.card?.flightId != flight ||
            state.detail.trackingState != TrackingState.TRACKED || state.isClosed || state.isWorking ||
            state.isLoading || state.isRefreshing || state.isSharing || state.share != null || state.editor != null) return null
        return state.managementRow?.takeIf { it.isNotBlank() }
    }

    // Ignored taps leave any current feedback unchanged.
    fun tap(row: String, valid: () -> Boolean, open: () -> Unit): Boolean? {
        if (returning != null || !valid()) return null
        returning = row
        return try {
            open()
            true
        } catch (_: IllegalStateException) {
            returning = null
            false
        }
    }

    fun takeFocus(row: String): Boolean {
        val previous = returning
        returning = null
        return previous == row
    }
}

@Composable
internal fun ManageNotifications(hasSwitches: Boolean, resumed: Boolean, restore: () -> Boolean, open: () -> Boolean?) {
    var failed by remember { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(resumed) {
        if (resumed && restore()) focus.requestFocus()
    }
    Text(stringResource(if (hasSwitches) R.string.manage_flight_hint else R.string.manage_phone_hint),
        modifier = Modifier.padding(vertical = 8.dp))
    OutlinedButton(onClick = {
        open()?.let { success ->
            failed = !success
            if (failed) focus.requestFocus()
        }
    }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).focusRequester(focus)) {
        Text(stringResource(R.string.manage_app_notifications))
    }
    if (failed) {
        Text(stringResource(R.string.manage_route_failed),
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
    }
}
