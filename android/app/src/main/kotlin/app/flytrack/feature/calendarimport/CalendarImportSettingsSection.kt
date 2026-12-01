package app.flytrack.feature.calendarimport

import android.Manifest
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import app.flytrack.R
import app.flytrack.feature.addflight.HomeTimeZone
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.nav.LocalAppNavigator
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import javax.inject.Inject
import kotlin.time.Clock

data class CalendarImportSettingsUi(
    val autoPickup: Boolean = true,
    val lastScanAt: Long? = null,
    val permissionGranted: Boolean = false,
)

@HiltViewModel
class CalendarImportSettingsViewModel @Inject constructor(
    private val store: CalendarImportStore,
    private val scanner: CalendarScanner,
    private val clock: Clock,
    private val homeTimeZone: HomeTimeZone,
) : ViewModel() {
    private val permission = MutableStateFlow(scanner.hasPermission)

    val uiState: StateFlow<CalendarImportSettingsUi> = combine(store.state, permission) { s, granted ->
        CalendarImportSettingsUi(s.autoPickup, s.lastScanAt, granted)
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), CalendarImportSettingsUi(permissionGranted = scanner.hasPermission))

    fun onResume() {
        permission.value = scanner.hasPermission
    }

    fun setAutoPickup(on: Boolean) {
        viewModelScope.launch { store.update(scanner.today()) { it.copy(autoPickup = on) } }
    }

    /** "today, 09:30" / "yesterday, 21:10" / "12 Dec, 09:30" parts: the day word key (or null) and the texts. */
    fun lastChecked(epochSeconds: Long): LastChecked {
        val zone = runCatching { ZoneId.of(homeTimeZone.id) }.getOrDefault(ZoneId.of("Asia/Kolkata"))
        val at = Instant.ofEpochSecond(epochSeconds).atZone(zone)
        val today = Instant.ofEpochMilli(clock.now().toEpochMilliseconds()).atZone(zone).toLocalDate()
        val time = at.format(DateTimeFormatter.ofPattern("HH:mm"))
        val day = when (at.toLocalDate()) {
            today -> LastChecked.Day.TODAY
            today.minusDays(1) -> LastChecked.Day.YESTERDAY
            else -> LastChecked.Day.DATE
        }
        return LastChecked(day, at.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)), time)
    }
}

data class LastChecked(val day: Day, val date: String, val time: String) {
    enum class Day { TODAY, YESTERDAY, DATE }
}

/** Settings, "Calendar import" (section 7.6): auto-pickup switch, last check, permission and "Scan again". */
@Composable
fun CalendarImportSettingsSection(modifier: Modifier = Modifier) {
    val viewModel = hiltViewModel<CalendarImportSettingsViewModel>()
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val navigator = LocalAppNavigator.current
    val context = LocalContext.current
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.onResume() }
    // Whether Android said "explain first" before the tap: with it false before and after a refusal, Android did
    // not show its prompt at all (it will not ask again), so the app's system settings are the only way left. When
    // the user has just said no in the prompt, nothing else opens.
    var rationaleBefore by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        viewModel.onResume()
        if (!granted && !rationaleBefore && !calendarRationale(context)) openAppSettings(context)
    }

    Column(modifier) {
        SectionCaption(stringResource(R.string.calendarimport_settings_title))
        val title = stringResource(R.string.calendarimport_settings_auto)
        Row(
            modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f).padding(end = 12.dp)) {
                Text(title, style = MaterialTheme.typography.bodyLarge)
                Text(
                    stringResource(R.string.calendarimport_settings_auto_hint),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(
                checked = state.autoPickup,
                onCheckedChange = viewModel::setAutoPickup,
                modifier = Modifier.semantics { contentDescription = title },
            )
        }
        if (state.permissionGranted) {
            val last = state.lastScanAt
            Text(
                if (last == null) {
                    stringResource(R.string.calendarimport_settings_never)
                } else {
                    stringResource(R.string.calendarimport_settings_last, lastCheckedText(viewModel.lastChecked(last)))
                },
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        } else {
            Text(
                stringResource(R.string.calendarimport_denied_title),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(8.dp))
            SecondaryButton(
                text = stringResource(R.string.calendarimport_try_again),
                onClick = {
                    rationaleBefore = calendarRationale(context)
                    launcher.launch(Manifest.permission.READ_CALENDAR)
                },
                modifier = Modifier.fillMaxWidth(),
            )
        }
        Spacer(Modifier.height(8.dp))
        SecondaryButton(
            text = stringResource(R.string.calendarimport_scan_again),
            onClick = navigator::openCalendarImport,
            icon = painterResource(R.drawable.ic_refresh),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

private fun calendarRationale(context: Context): Boolean {
    val activity = context.findActivity() ?: return false
    return ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.READ_CALENDAR)
}

@Composable
private fun lastCheckedText(last: LastChecked): String = when (last.day) {
    LastChecked.Day.TODAY -> stringResource(R.string.calendarimport_relative_today, last.time)
    LastChecked.Day.YESTERDAY -> stringResource(R.string.calendarimport_relative_yesterday, last.time)
    LastChecked.Day.DATE -> stringResource(R.string.calendarimport_relative_date, last.date, last.time)
}
