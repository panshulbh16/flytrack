package app.flytrack.feature.status

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.di.ApplicationScope
import app.flytrack.feature.friends.RemoteResult
import app.flytrack.feature.friends.Wave2Caller
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

// The quiet "live updates are slower / paused" line (docs/LAUNCH_CORE_SPEC.md A.9, after the MVP line).
// The server decides: the app only reads the RPC `provider_status` and shows what it says. No numbers
// leave the server and the app counts nothing.

/** `provider_status().state`. */
enum class ProviderState {
    OK,

    /** Free polls are stretched or paused: "Live updates are slower than usual right now." */
    LIMITED,

    /** Every poll is paused: "Live updates are paused for now. Times may be out of date." */
    PAUSED,
}

/** Reads `{ "state": "ok" | "limited" | "paused", ... }`. Anything unreadable or unknown is [ProviderState.OK]: no notice. */
fun parseProviderState(json: JsonElement?): ProviderState {
    val state = ((json as? JsonObject)?.get("state") as? JsonPrimitive)?.takeIf { it.isString }?.content
    return when (state) {
        "limited" -> ProviderState.LIMITED
        "paused" -> ProviderState.PAUSED
        else -> ProviderState.OK
    }
}

/** True when a new check may start: never, or at least [minGap] after the last one began. */
fun providerStatusDue(lastCheck: Instant?, now: Instant, minGap: Duration = PROVIDER_STATUS_MIN_GAP): Boolean =
    lastCheck == null || now - lastCheck >= minGap || now < lastCheck

/** At most one `provider_status` call per ten minutes per app session. */
val PROVIDER_STATUS_MIN_GAP: Duration = 10.minutes

/**
 * Holds the last known state for the whole app session. [checkIfDue] is called when My flights refreshes and
 * when a flight detail opens; it asks the server at most once per ten minutes, and a failure changes nothing.
 */
@Singleton
class ProviderStatusMonitor @Inject constructor(
    private val caller: Wave2Caller,
    private val clock: Clock,
    @ApplicationScope private val scope: CoroutineScope,
) {
    private val _state = MutableStateFlow(ProviderState.OK)
    val state: StateFlow<ProviderState> = _state.asStateFlow()

    private val lock = Any()
    private var lastCheck: Instant? = null

    fun checkIfDue() {
        val now = clock.now()
        synchronized(lock) {
            if (!providerStatusDue(lastCheck, now)) return
            // Stamped before the call: a failing server is not asked again for ten minutes either.
            lastCheck = now
        }
        scope.launch {
            val result = caller.call { api, _ -> parseProviderState(api.rpc(RPC_PROVIDER_STATUS)) }
            if (result is RemoteResult.Ok) _state.value = result.value
        }
    }

    private companion object {
        const val RPC_PROVIDER_STATUS = "provider_status"
    }
}

@HiltViewModel
class ProviderStatusViewModel @Inject constructor(private val monitor: ProviderStatusMonitor) : ViewModel() {
    val state: StateFlow<ProviderState> = monitor.state

    fun checkIfDue() = monitor.checkIfDue()
}

/**
 * The notice under the top bar of My flights and the flight detail. Draws nothing while the state is ok.
 * [checkOnOpen]: the flight detail asks when it opens; My flights asks from its refresh instead.
 */
@Composable
fun ProviderStatusNotice(modifier: Modifier = Modifier, checkOnOpen: Boolean = true) {
    val viewModel: ProviderStatusViewModel = hiltViewModel()
    if (checkOnOpen) LaunchedEffect(Unit) { viewModel.checkIfDue() }
    val state by viewModel.state.collectAsStateWithLifecycle()
    ProviderStatusBanner(state, modifier)
}

/** Same shape as the "not configured" banner, in a calm colour: this is information, not an error. */
@Composable
fun ProviderStatusBanner(state: ProviderState, modifier: Modifier = Modifier) {
    val text = when (state) {
        ProviderState.OK -> return
        ProviderState.LIMITED -> stringResource(R.string.state_budget_limited)
        ProviderState.PAUSED -> stringResource(R.string.state_budget_paused)
    }
    Surface(
        modifier = modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        contentColor = MaterialTheme.colorScheme.onSurfaceVariant,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(painter = painterResource(R.drawable.ic_info), contentDescription = null, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(10.dp))
            Text(text = text, style = MaterialTheme.typography.bodySmall)
        }
    }
}
