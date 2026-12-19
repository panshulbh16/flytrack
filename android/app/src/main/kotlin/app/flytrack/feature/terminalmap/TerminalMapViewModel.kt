package app.flytrack.feature.terminalmap

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject

sealed interface TerminalMapContent {
    data object Loading : TerminalMapContent

    /** The server is building this airport's map from OpenStreetMap: "Preparing the map for DEL…". Auto-retried. */
    data object Building : TerminalMapContent

    /** Still building after about a minute of retries: "Try again". */
    data object BuildingSlow : TerminalMapContent

    /** OpenStreetMap has no terminals for this airport: "No terminal map for this airport yet". */
    data object Empty : TerminalMapContent

    /** The server says Pro is needed (a trial flight on a free account): the Pro teaser. */
    data object ProRequired : TerminalMapContent

    /** Unknown airport or no backend: "Terminal map not available yet". */
    data object NotAvailable : TerminalMapContent

    /** No connection and nothing saved. */
    data object Offline : TerminalMapContent

    /** The server or OpenStreetMap failed and nothing is saved. */
    data object Unavailable : TerminalMapContent

    data class Ready(
        val data: TerminalMapData,
        /** The flight's gate on this map, when the map knows it. */
        val myGate: TerminalPlace?,
        /** The arrival belt area, when known and mapped. */
        val myBelt: TerminalPlace?,
        /** A saved copy past its 30 days that could not be refreshed: shown with a note. */
        val stale: Boolean = false,
    ) : TerminalMapContent
}

data class TerminalMapUiState(
    val iata: String = "",
    /** The gate / belt as the flight gives them, shown even when the map does not have them. */
    val gate: String? = null,
    val belt: String? = null,
    val content: TerminalMapContent = TerminalMapContent.Loading,
    val query: String = "",
    val category: TerminalKind? = null,
    val selectedId: String? = null,
)

/**
 * The waits between "building" answers: the server's `retry_after_s` (10 s) or a growing step, whichever is longer,
 * until about [TerminalMapContract.BUILDING_BUDGET_MS] of waiting. Pure, so it is unit-tested.
 */
object TerminalMapBackoff {
    private val STEPS_MS = longArrayOf(3_000, 5_000, 10_000, 15_000, 15_000)
    private const val MAX_STEP_MS = 20_000L

    /** The wait before retry number [attempt] (0-based), or null when the budget is spent. */
    fun nextDelayMs(attempt: Int, retryAfterS: Int, waitedMs: Long, budgetMs: Long = TerminalMapContract.BUILDING_BUDGET_MS): Long? {
        val step = STEPS_MS[attempt.coerceIn(0, STEPS_MS.lastIndex)]
        val delay = maxOf(step, retryAfterS.coerceAtLeast(0) * 1000L).coerceAtMost(MAX_STEP_MS)
        return if (waitedMs + delay > budgetMs) null else delay
    }
}

@HiltViewModel
class TerminalMapViewModel @Inject constructor(
    private val repository: TerminalMapRepository,
) : ViewModel() {
    private val state = MutableStateFlow(TerminalMapUiState())
    val uiState: StateFlow<TerminalMapUiState> = state.asStateFlow()
    private var loadJob: Job? = null
    private var scopeFlightId: String? = null

    fun start(iata: String, gate: String?, belt: String?, flightId: String? = null) {
        val code = iata.uppercase()
        val s = state.value
        if (scopeFlightId == flightId && s.iata == code && s.gate == gate?.trim()?.ifEmpty { null } && s.belt == belt?.trim()?.ifEmpty { null } && loadJob != null) return
        scopeFlightId = flightId
        state.value = TerminalMapUiState(iata = code, gate = gate?.trim()?.ifEmpty { null }, belt = belt?.trim()?.ifEmpty { null })
        load()
    }

    /** "Try again" on the offline, unavailable and slow-build states. */
    fun retry() {
        state.update { it.copy(content = TerminalMapContent.Loading) }
        load()
    }

    private fun load() {
        loadJob?.cancel()
        val code = state.value.iata
        val flightId = scopeFlightId
        loadJob = viewModelScope.launch {
            var attempt = 0
            var waited = 0L
            while (true) {
                when (val load = repository.load(code, flightId)) {
                    is TerminalMapLoad.Building -> {
                        val wait = TerminalMapBackoff.nextDelayMs(attempt, load.retryAfterS, waited)
                        if (wait == null) {
                            setContent(TerminalMapContent.BuildingSlow)
                            return@launch
                        }
                        setContent(TerminalMapContent.Building)
                        delay(wait)
                        waited += wait
                        attempt++
                    }
                    else -> {
                        setContent(content(load))
                        return@launch
                    }
                }
            }
        }
    }

    private fun content(load: TerminalMapLoad): TerminalMapContent {
        val s = state.value
        return when (load) {
            is TerminalMapLoad.Ready -> TerminalMapContent.Ready(
                data = load.data,
                myGate = TerminalMapLogic.findGate(load.data.gates, s.gate),
                myBelt = TerminalMapLogic.findBelt(load.data.beltAreas, s.belt),
                stale = load.stale,
            )
            is TerminalMapLoad.Building -> TerminalMapContent.Building
            TerminalMapLoad.Empty -> TerminalMapContent.Empty
            TerminalMapLoad.ProRequired -> TerminalMapContent.ProRequired
            TerminalMapLoad.Offline -> TerminalMapContent.Offline
            TerminalMapLoad.Unavailable -> TerminalMapContent.Unavailable
            TerminalMapLoad.NotAvailable, TerminalMapLoad.Broken -> TerminalMapContent.NotAvailable
        }
    }

    private fun setContent(content: TerminalMapContent) = state.update { it.copy(content = content) }

    fun setQuery(query: String) = state.update { it.copy(query = query) }

    fun setCategory(category: TerminalKind?) = state.update { it.copy(category = if (it.category == category) null else category) }

    fun select(id: String?) = state.update { it.copy(selectedId = if (it.selectedId == id) null else id) }
}
