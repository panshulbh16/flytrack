package app.flytrack.feature.calendarimport

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.TrackingQuotaRepository
import app.flytrack.feature.passport.PassportRepository
import app.flytrack.feature.passport.PassportResult
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject
import kotlin.time.Clock
import kotlin.time.Duration.Companion.days

/** The import screen, from the first tap to the finish state. */
sealed interface CalendarImportState {
    /** Nothing read yet: the explainer with "Find my flights" (which asks for the permission). */
    data object Intro : CalendarImportState

    /** The user said no to READ_CALENDAR; [permanently] = Android will not ask again (open app settings). */
    data class PermissionDenied(val permanently: Boolean) : CalendarImportState
    data object Scanning : CalendarImportState
    data object Unavailable : CalendarImportState

    /**
     * The finds of one scan. [statuses] are the live row statuses of bulk runs; [run] is set while one runs and
     * [finish] once it ended (until "Review the rest").
     */
    data class Results(
        val upcoming: List<CalendarFind>,
        val past: List<CalendarFind>,
        val eventsRead: Int,
        val truncated: Boolean,
        val statuses: Map<String, RowStatus> = emptyMap(),
        val run: BulkProgress? = null,
        val finish: FinishState? = null,
    ) : CalendarImportState {
        val isEmpty: Boolean get() = upcoming.isEmpty() && past.isEmpty()

        /** Tickable now: new, not lacking details, not finished or waiting for a pick. */
        fun canSelect(f: CalendarFind): Boolean {
            if (!f.selectable) return false
            val status = statuses[f.id] ?: return true
            return !status.isDone && !status.needsPick
        }

        val selectedUpcoming: Int get() = upcoming.count { it.selected && canSelect(it) }
        val selectedPast: Int get() = past.count { it.selected && canSelect(it) }

        /** What tapping a row opens: PICK_ONE / NOT_FOUND rows open Add flight by number. */
        fun actionOf(f: CalendarFind): FindAction {
            val status = statuses[f.id]
            if (status != null && status.needsPick && f.flight != null) return FindAction.ByNumber(f.flight, f.date)
            return if (f.confidence == FindConfidence.NEEDS_DETAILS && f.state == FindState.NEW) f.action else FindAction.None
        }
    }
}

enum class BulkPhase { PAST, UPCOMING }

data class BulkProgress(val phase: BulkPhase, val done: Int, val total: Int, val stopping: Boolean = false)

/** "47 flights · 82,000 km · 19 airports" after a run. */
data class PassportTeaser(val flights: Int, val distanceKm: Int, val airports: Int)

/** [moreLeft]: selected rows are still waiting (more than 20 upcoming were selected), so "Review the rest" shows too. */
data class FinishState(val counts: FinishCounts, val teaser: PassportTeaser?, val moreLeft: Boolean = false)

/** "Find my flights": a year back and a year ahead of the device calendar, then bulk add (contract sections 3, 5, 7). */
@HiltViewModel
class CalendarImportViewModel @Inject constructor(
    private val scanner: CalendarScanner,
    private val flights: FlightRepository,
    private val logbook: LogbookRepository,
    private val passport: PassportRepository,
    private val store: CalendarImportStore,
    private val clock: Clock,
    quota: TrackingQuotaRepository = TrackingQuotaRepository.None,
) : ViewModel() {

    private val _state = MutableStateFlow<CalendarImportState>(CalendarImportState.Intro)
    val state: StateFlow<CalendarImportState> = _state.asStateFlow()

    private val runner = CalendarBulkRunner(flights, logbook, quota)
    private var started = false
    private var stopRequested = false

    /** The permission is already granted: no need to show the explainer. */
    val canScanWithoutAsking: Boolean get() = scanner.hasPermission

    /** First composition: scans at once when the permission is already granted. */
    fun start() {
        if (started) return
        started = true
        if (canScanWithoutAsking) scan()
    }

    /** Called after the permission was granted (or was already). */
    fun scan() {
        val current = _state.value
        if (current == CalendarImportState.Scanning || (current is CalendarImportState.Results && current.run != null)) return
        _state.value = CalendarImportState.Scanning
        viewModelScope.launch {
            val now = clock.now()
            val (outcome, known) = coroutineScope {
                // my_logbook() runs while the calendar is read; offline means an empty `known`.
                val known = async {
                    (logbook.myLogbook() as? LogbookResult.Loaded)?.logbook?.known ?: LogbookKnown.Empty
                }
                val read = async { scanner.scan(now - SCAN_BACK_DAYS.days, now + SCAN_AHEAD_DAYS.days, LogbookKnown.Empty) }
                read.await() to known.await()
            }
            when (outcome) {
                CalendarScanOutcome.NoPermission -> _state.value = CalendarImportState.PermissionDenied(permanently = false)
                CalendarScanOutcome.Unavailable -> _state.value = CalendarImportState.Unavailable
                is CalendarScanOutcome.Finds -> {
                    val finds = outcome.finds.withKnown(known)
                    _state.value = CalendarImportState.Results(finds.upcoming, finds.past, outcome.eventsRead, outcome.truncated)
                    runCatching {
                        store.update(scanner.today()) { it.withFullScan(finds.all, now.epochSeconds) }
                    }
                }
            }
        }
    }

    fun permissionDenied(permanently: Boolean) {
        _state.value = CalendarImportState.PermissionDenied(permanently)
    }

    /**
     * Back on screen. From the system settings with the permission now granted: scan (the user granted it there).
     * After Add flight: re-check the tracked flights and, when a past row was opened there, the logbook.
     */
    fun onResume() {
        val s = _state.value
        if (s is CalendarImportState.PermissionDenied && scanner.hasPermission) {
            scan()
            return
        }
        refreshTracked()
    }

    /** Back on screen (e.g. after Add flight): mark newly tracked flights, and past flights added there. */
    fun refreshTracked() {
        val s = _state.value as? CalendarImportState.Results ?: return
        // A past row that needs details opens Add flight in past mode (P3 B6); what it added shows in `known`.
        val pastOpened = s.run == null && s.past.any { it.state == FindState.NEW && it.action is FindAction.PastByNumber }
        viewModelScope.launch {
            val tracked = flights.observeTrackedFlights().first().map { it.flight }
            _state.update { st -> if (st is CalendarImportState.Results) st.copy(upcoming = st.upcoming.withTracked(tracked)) else st }
            if (!pastOpened) return@launch
            val known = (logbook.myLogbook() as? LogbookResult.Loaded)?.logbook?.known ?: return@launch
            _state.update { st ->
                if (st is CalendarImportState.Results && st.run == null) {
                    val past = CalendarFinds(emptyList(), st.past).withKnown(known).past
                    st.copy(past = past)
                } else {
                    st
                }
            }
        }
    }

    fun toggle(id: String) = updateResults { s ->
        fun List<CalendarFind>.flip() = map { if (it.id == id && s.canSelect(it)) it.copy(selected = !it.selected) else it }
        s.copy(upcoming = s.upcoming.flip(), past = s.past.flip())
    }

    /** "Select all" / "Unselect all" of one list. */
    fun selectAll(kind: FindKind, select: Boolean) = updateResults { s ->
        fun List<CalendarFind>.set() = map { if (s.canSelect(it)) it.copy(selected = select) else it }
        if (kind == FindKind.UPCOMING) s.copy(upcoming = s.upcoming.set()) else s.copy(past = s.past.set())
    }

    /** "Track all" / "Add … to Passport" / "Add all": past first, then up to 20 upcoming, then the finish state. */
    fun addSelected() {
        val start = _state.value as? CalendarImportState.Results ?: return
        if (start.run != null) return
        val past = start.past.filter { it.selected && start.canSelect(it) }
        if (past.isEmpty() && start.selectedUpcoming == 0) return
        stopRequested = false
        val runStatuses = LinkedHashMap<String, RowStatus>()
        val onStatus = { id: String, status: RowStatus ->
            runStatuses[id] = status
            setStatus(id, status)
        }
        viewModelScope.launch {
            if (past.isNotEmpty()) {
                setRun(BulkProgress(BulkPhase.PAST, 0, past.size))
                runner.addPast(past, onStatus)
            }
            // Before the upcoming part: a flight tracked meanwhile is skipped.
            val tracked = flights.observeTrackedFlights().first().map { it.flight }
            updateResults { it.copy(upcoming = it.upcoming.withTracked(tracked)) }
            val now = _state.value as? CalendarImportState.Results
            val rows = now?.upcoming.orEmpty()
                .filter { it.selected && now!!.canSelect(it) }
                .sortedWith(UPCOMING_FIND_ORDER)
                .take(MAX_TRACK_PER_RUN)
                .mapNotNull { it.toUpcomingRow() }
            if (rows.isNotEmpty() && !stopRequested) {
                setRun(BulkProgress(BulkPhase.UPCOMING, 0, rows.size, stopping = stopRequested))
                runner.trackUpcoming(
                    rows = rows,
                    shouldStop = { stopRequested },
                    onProgress = { done, total ->
                        updateResults { s -> s.copy(run = BulkProgress(BulkPhase.UPCOMING, done, total, stopRequested)) }
                    },
                    onStatus = onStatus,
                )
            }
            val counts = finishCounts(runStatuses.values)
            val teaser = when (val p = passport.passport(null, scanner.today().year)) {
                is PassportResult.Loaded -> PassportTeaser(p.passport.flights, p.passport.distanceKm, p.passport.airports.size)
                else -> null
            }
            updateResults { it.copy(run = null, finish = FinishState(counts, teaser, moreLeft = it.selectedUpcoming + it.selectedPast > 0)) }
        }
    }

    /** "Stop": ends the run after the current row. */
    fun stop() {
        stopRequested = true
        updateResults { s -> s.copy(run = s.run?.copy(stopping = true)) }
    }

    /** "Review the rest": back to the list, statuses kept. */
    fun reviewRest() = updateResults { it.copy(finish = null) }

    private fun setRun(progress: BulkProgress) = updateResults { it.copy(run = progress) }

    private fun setStatus(id: String, status: RowStatus) = updateResults { s ->
        fun List<CalendarFind>.apply() = map { f ->
            if (f.id != id) return@map f
            when {
                status == RowStatus.TRACKED_NOW -> f.copy(state = FindState.TRACKED, selected = false)
                status == RowStatus.ADDED || status == RowStatus.IN_PASSPORT -> f.copy(state = FindState.IN_PASSPORT, selected = false)
                status.needsPick || status == RowStatus.FAILED_PAST -> f.copy(selected = false)
                else -> f
            }
        }
        s.copy(upcoming = s.upcoming.apply(), past = s.past.apply(), statuses = s.statuses + (id to status))
    }

    private fun updateResults(change: (CalendarImportState.Results) -> CalendarImportState.Results) {
        _state.update { s -> if (s is CalendarImportState.Results) change(s) else s }
    }

    companion object {
        /** Section 2: instances that start in [now − 366 days, now + 366 days). */
        const val SCAN_BACK_DAYS = 366
        const val SCAN_AHEAD_DAYS = 366
    }
}
