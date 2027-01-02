package app.flytrack.feature.leave

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.feature.billing.FlightProAccess
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.forecast.ProFeatureTeaser
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.NumeralTimeText
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.theme.FlyTrackTheme
import kotlin.time.Instant

/**
 * "When to leave" on the flight detail screen (P2 wave 2, section 5): "Leave by 05:40", what it is made of,
 * a location-based drive estimate on request, directions and a local reminder at the leave time.
 */
@Composable
fun WhenToLeaveCard(flightId: String, modifier: Modifier = Modifier) {
    val viewModel = hiltViewModel<WhenToLeaveViewModel, WhenToLeaveViewModel.Factory>(key = "leave:$flightId") { it.create(flightId) }
    val pro = LocalProState.current.accessFor(flightId) != FlightProAccess.LOCKED
    LaunchedEffect(pro) { viewModel.setProAccess(pro) }
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission(), viewModel::useLocation)
    WhenToLeaveContent(
        state = state,
        onUseLocation = { request.launch(Manifest.permission.ACCESS_COARSE_LOCATION) },
        modifier = modifier,
    )
}

@Composable
fun WhenToLeaveContent(state: WhenToLeaveUiState, onUseLocation: () -> Unit, modifier: Modifier = Modifier) {
    if (state == WhenToLeaveUiState.Hidden) return
    Column(modifier) {
        Spacer(Modifier.height(20.dp))
        HairlineDivider()
        Spacer(Modifier.height(16.dp))
        SectionCaption(stringResource(R.string.leave_title))
        Spacer(Modifier.height(12.dp))
        when (state) {
            WhenToLeaveUiState.Hidden -> Unit
            WhenToLeaveUiState.Locked -> ProFeatureTeaser(
                title = stringResource(R.string.leave_teaser_title),
                body = stringResource(R.string.leave_teaser_body),
            )
            is WhenToLeaveUiState.Ready -> ReadyContent(state, onUseLocation)
        }
    }
}

@Composable
private fun ReadyContent(state: WhenToLeaveUiState.Ready, onUseLocation: () -> Unit) {
    val plan = state.plan
    val context = LocalContext.current
    val leaveAt = FlightTimeFormat.time(plan.leaveBy, plan.depTz)
    val leaveDay = FlightTimeFormat.weekdayDayMonth(plan.leaveBy, plan.depTz)

    Text(stringResource(R.string.leave_by), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    NumeralTimeText(time = leaveAt, contentDescription = stringResource(R.string.leave_cd_leave_by, leaveAt, leaveDay))
    Text(leaveDay, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    Spacer(Modifier.height(8.dp))
    Text(
        stringResource(
            R.string.leave_breakdown,
            FlightTimeFormat.time(plan.departure, plan.depTz),
            pluralStringResource(R.plurals.leave_minutes, plan.travelMinutes, plan.travelMinutes),
        ),
        style = MaterialTheme.typography.bodyMedium,
    )
    Spacer(Modifier.height(4.dp))
    val driveHint = when (state.driveStatus) {
        DriveStatus.DEFAULT -> R.string.leave_drive_default
        DriveStatus.ESTIMATED -> R.string.leave_drive_estimated
        DriveStatus.LOCATING -> R.string.leave_drive_locating
        DriveStatus.UNAVAILABLE -> R.string.leave_drive_unavailable
        DriveStatus.SAVE_FAILED -> R.string.leave_drive_save_failed
    }
    Text(stringResource(driveHint), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    Text(stringResource(R.string.leave_guidance), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    TextButton(onClick = onUseLocation, enabled = state.driveStatus != DriveStatus.LOCATING) {
        Text(stringResource(R.string.leave_action_location))
    }
    if (state.reminderAhead) {
        var enabled by remember(context) { mutableStateOf(LeaveNotifier.notificationsEnabled(context)) }
        LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { enabled = LeaveNotifier.notificationsEnabled(context) }
        Text(
            stringResource(
                if (enabled) R.string.leave_reminder else R.string.leave_reminder_disabled,
                FlightTimeFormat.time(plan.reminderAt, plan.depTz),
            ),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
    Spacer(Modifier.height(12.dp))
    SecondaryButton(
        text = stringResource(R.string.leave_action_directions),
        onClick = {
            try {
                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(state.directionsUrl)))
            } catch (_: SecurityException) {
                Toast.makeText(context, R.string.leave_no_maps, Toast.LENGTH_LONG).show()
            } catch (_: ActivityNotFoundException) {
                Toast.makeText(context, R.string.leave_no_maps, Toast.LENGTH_LONG).show()
            }
        },
        icon = painterResource(R.drawable.ic_map_route),
    )
}

@Preview(showBackground = true)
@Composable
private fun WhenToLeavePreview() {
    FlyTrackTheme {
        Column(Modifier.padding(16.dp)) {
            WhenToLeaveContent(
                WhenToLeaveUiState.Ready(
                    userId = "preview",
                    plan = LeavePlan(
                        leaveBy = Instant.parse("2026-11-25T00:40:00Z"),
                        departure = Instant.parse("2026-11-25T03:20:00Z"),
                        depTz = "Europe/London",
                        travelMinutes = 60,
                        bufferMinutes = LeaveRules.AIRPORT_MIN,
                        international = false,
                        fog = false,
                        peak = false,
                    ),
                    depIata = "LHR",
                    depCity = "London",
                    directionsUrl = "https://www.google.com/maps/dir/?api=1&travelmode=driving&destination=LHR",
                    reminderAhead = true,
                ),
                onUseLocation = {},
            )
            WhenToLeaveContent(WhenToLeaveUiState.Locked, onUseLocation = {})
        }
    }
}
