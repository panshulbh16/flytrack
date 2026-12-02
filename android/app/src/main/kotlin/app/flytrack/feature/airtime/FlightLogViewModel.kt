package app.flytrack.feature.airtime

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.result.ActionResult
import app.flytrack.data.repo.SettingsStore
import app.flytrack.feature.calendarimport.LogbookRepository
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject

enum class FlightLogStatus { LOADING, LOADED, OFFLINE, NOT_CONFIGURED, FAILED }

/** One-off feedback of removing a calendar flight, shown as a snackbar. */
enum class FlightLogMessage { REMOVED, REMOVE_FAILED }

data class FlightLogUiState(
    /** The selected chip, shared with the Air Time tab: null = the overview. */
    val year: Int? = null,
    val sort: FlightLogSort = FlightLogSort.DATE_DESC,
    /** The search field as typed; it is cleaned and sent 300 ms after the last keystroke. */
    val queryText: String = "",
    /** The query of the rows on screen (cleaned), null for none. */
    val query: String? = null,
    /** State of the first page. */
    val status: FlightLogStatus = FlightLogStatus.LOADING,
    val rows: List<PastFlight> = emptyList(),
    val groups: List<FlightLogGroup> = emptyList(),
    val total: Int = 0,
    val hasMore: Boolean = false,
    val loadingMore: Boolean = false,
    /** The next page failed: a footer row offers "Try again". */
    val moreFailed: Boolean = false,
    val refreshing: Boolean = false,
    val proLimited: Boolean = false,
    /** Older flights the free plan hides in this scope. */
    val hidden: Int = 0,
    val message: FlightLogMessage? = null,
) {
    val sections: List<FlightLogSection> get() = flightLogSections(rows, groups)

    /** "12 older flights are in Pro": only when the answer was cut, and only at the end of the list. */
    val showsHiddenRow: Boolean get() = status == FlightLogStatus.LOADED && proLimited && hidden > 0 && !hasMore

    /** A search that found nothing. */
    val noResults: Boolean get() = status == FlightLogStatus.LOADED && rows.isEmpty() && query != null

    /** No flights at all in this scope (and nothing hidden either way is told by [showsHiddenRow]). */
    val isEmpty: Boolean get() = status == FlightLogStatus.LOADED && rows.isEmpty() && query == null
}

/**
 * The Flight log list: one page of 50 at a time, the next when the end comes near. A new chip, sort or
 * query cancels the request in flight and starts again from the first page.
 */
@HiltViewModel
class FlightLogViewModel @Inject constructor(
    private val repository: AirTimeRepository,
    private val logbook: LogbookRepository = LogbookRepository.None,
    private val settings: SettingsStore,
) : ViewModel() {

    /**
     * The stored row density (`flight_log_density`): `comfortable`, `compact`, or null before the first choice.
     * The screen turns it into what it draws with [effectiveDensity], which also knows the text size.
     */
    val storedDensity: StateFlow<String?> =
        settings.flightLogDensity.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    /** The toggle in the top bar. Kept on this phone. */
    fun setDensity(density: FlightLogDensity) {
        viewModelScope.launch { settings.setFlightLogDensity(density.wire) }
    }

    private val _uiState = MutableStateFlow(FlightLogUiState())
    val uiState: StateFlow<FlightLogUiState> = _uiState.asStateFlow()

    private var started = false
    private var plan: Boolean? = null
    private var loadJob: Job? = null
    private var debounceJob: Job? = null

    /** The chip selected on the Air Time tab (or changed here). The first call loads the first page. */
    fun setYear(year: Int?) {
        if (started && year == _uiState.value.year) return
        started = true
        _uiState.update { it.copy(year = year) }
        reload()
    }

    fun onQueryChange(text: String) {
        _uiState.update { it.copy(queryText = text) }
        debounceJob?.cancel()
        debounceJob = viewModelScope.launch {
            delay(FLIGHT_LOG_DEBOUNCE_MS)
            if (cleanLogQuery(text) != _uiState.value.query) reload()
        }
    }

    /** A sort chip was tapped: keeps the query and the year, starts again from the first page. */
    fun onSortChip(chip: SortChip) {
        val next = nextSort(_uiState.value.sort, chip)
        if (next == _uiState.value.sort) return
        _uiState.update { it.copy(sort = next) }
        reload()
    }

    /** The plan changed (Pro was just bought, or ended): the rows on screen were cut for the other plan. */
    fun onPlan(isPro: Boolean) {
        val before = plan
        plan = isPro
        if (started && before != null && before != isPro) reload()
    }

    /** Pull to refresh and the error block's "Try again". */
    fun refresh() = reload(pull = true)

    /** The last rows came into view. */
    fun loadMore() {
        val state = _uiState.value
        if (state.status != FlightLogStatus.LOADED || !state.hasMore || state.loadingMore || state.moreFailed) return
        loadNextPage()
    }

    /** "Try again" of the footer row. */
    fun retryMore() {
        val state = _uiState.value
        if (state.status != FlightLogStatus.LOADED || !state.hasMore || state.loadingMore) return
        loadNextPage()
    }

    /**
     * "Remove from Air Time" on a calendar flight (after the confirm dialog). [onRemoved] lets the caller drop
     * the Air Time numbers it keeps, since they counted this flight.
     */
    fun removeCalendarFlight(logbookId: String, onRemoved: () -> Unit) {
        viewModelScope.launch {
            val result = logbook.deleteLeg(logbookId)
            val ok = result == ActionResult.Success || result == ActionResult.NotFound
            _uiState.update { it.copy(message = if (ok) FlightLogMessage.REMOVED else FlightLogMessage.REMOVE_FAILED) }
            if (ok) {
                onRemoved()
                reload()
            }
        }
    }

    fun messageShown() {
        _uiState.update { it.copy(message = null) }
    }

    private fun reload(pull: Boolean = false) {
        debounceJob?.cancel()
        loadJob?.cancel()
        val before = _uiState.value
        val query = cleanLogQuery(before.queryText)
        val keep = pull && before.status == FlightLogStatus.LOADED
        _uiState.update {
            it.copy(
                query = query,
                status = if (keep) it.status else FlightLogStatus.LOADING,
                rows = if (keep) it.rows else emptyList(),
                groups = if (keep) it.groups else emptyList(),
                hasMore = if (keep) it.hasMore else false,
                loadingMore = false,
                moreFailed = false,
                refreshing = keep,
            )
        }
        loadJob = viewModelScope.launch {
            val result = repository.pastFlights(PastFlightsRequest(year = before.year, sort = before.sort, query = query))
            _uiState.update { state ->
                when (result) {
                    is PastFlightsResult.Loaded -> state.withFirstPage(result.page)
                    // A failed pull keeps the rows on screen.
                    else -> if (keep) state.copy(refreshing = false) else state.copy(status = result.toStatus(), refreshing = false)
                }
            }
        }
    }

    private fun loadNextPage() {
        val before = _uiState.value
        val offset = before.rows.size
        if (offset > FLIGHT_LOG_MAX_OFFSET) {
            _uiState.update { it.copy(hasMore = false) }
            return
        }
        loadJob?.cancel()
        _uiState.update { it.copy(loadingMore = true, moreFailed = false) }
        loadJob = viewModelScope.launch {
            val result = repository.pastFlights(
                PastFlightsRequest(year = before.year, sort = before.sort, query = before.query, offset = offset),
            )
            _uiState.update { state ->
                when (result) {
                    is PastFlightsResult.Loaded -> {
                        val page = result.page
                        val known = state.rows.mapTo(HashSet()) { it.id }
                        val added = page.rows.filterNot { it.id in known }
                        state.copy(
                            rows = state.rows + added,
                            groups = page.groups.ifEmpty { state.groups },
                            total = page.total,
                            // A page that adds nothing would ask for itself again for ever.
                            hasMore = page.hasMore && added.isNotEmpty() && offset + page.rows.size <= FLIGHT_LOG_MAX_OFFSET,
                            loadingMore = false,
                            proLimited = page.proLimited,
                            hidden = page.hidden,
                        )
                    }
                    else -> state.copy(loadingMore = false, moreFailed = true)
                }
            }
        }
    }

    private fun FlightLogUiState.withFirstPage(page: PastFlightsPage) = copy(
        status = FlightLogStatus.LOADED,
        // The id is the list key: a repeated id would crash the list.
        rows = page.rows.distinctBy { it.id },
        groups = page.groups,
        total = page.total,
        hasMore = page.hasMore && page.rows.isNotEmpty(),
        loadingMore = false,
        moreFailed = false,
        refreshing = false,
        proLimited = page.proLimited,
        hidden = page.hidden,
    )

    private fun PastFlightsResult.toStatus(): FlightLogStatus = when (this) {
        is PastFlightsResult.Loaded -> FlightLogStatus.LOADED
        PastFlightsResult.Offline -> FlightLogStatus.OFFLINE
        PastFlightsResult.NotConfigured -> FlightLogStatus.NOT_CONFIGURED
        is PastFlightsResult.Failed -> FlightLogStatus.FAILED
    }
}
