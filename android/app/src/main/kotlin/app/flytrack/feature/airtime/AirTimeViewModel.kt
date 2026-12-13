package app.flytrack.feature.airtime

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.result.ActionResult
import app.flytrack.feature.calendarimport.LogbookLeg
import app.flytrack.feature.calendarimport.LogbookRepository
import app.flytrack.feature.calendarimport.LogbookResult
import app.flytrack.feature.passport.PassportScope
import app.flytrack.feature.passport.YearInReviewCardModel
import app.flytrack.feature.passport.passportToday
import app.flytrack.feature.passport.toYearInReviewCard
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.LocalDate
import javax.inject.Inject
import kotlin.time.Clock
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

/** What the cards of the selected chip show. */
sealed interface AirTimeContent {
    /** No answer for this chip yet: card skeletons. */
    data object Loading : AirTimeContent
    data class Loaded(val airTime: AirTime) : AirTimeContent
    data object Offline : AirTimeContent
    data object NotConfigured : AirTimeContent
    data object Failed : AirTimeContent
}

/** One-off feedback shown as a snackbar. */
enum class AirTimeNotice {
    /** A reload failed while older numbers stay on screen: "Couldn't load your Air Time" with "Try again". */
    LOAD_FAILED,
    LEG_REMOVED,
    LEG_REMOVE_FAILED,
}

data class AirTimeUiState(
    /** The selected chip: null = the overview ("All time" / "Last 12 months"), else a year. */
    val selectedYear: Int? = null,
    val today: LocalDate,
    /** Years with flights, newest first, as the server last listed them. */
    val years: List<Int> = emptyList(),
    val lockedYears: List<Int> = emptyList(),
    /** The server answered the overview with scope `all`: the account is Pro. */
    val overviewIsAllTime: Boolean = false,
    /** False until the first answer arrived: the chip row is drawn as placeholders. */
    val chipsKnown: Boolean = false,
    val content: AirTimeContent = AirTimeContent.Loading,
    /** The last answer shown, whatever its chip: the tab keeps drawing its map while another chip loads. */
    val lastAirTime: AirTime? = null,
    /** True while a pull-to-refresh reloads numbers that are already shown. */
    val refreshing: Boolean = false,
    /** The first rows of the flight log for the selected chip, newest first. */
    val preview: List<PastFlight> = emptyList(),
    val notice: AirTimeNotice? = null,
    /** Flights added from the calendar (`my_logbook`), newest first. */
    val logbook: List<LogbookLeg> = emptyList(),
) {
    val currentYear: Int get() = today.year

    val airTime: AirTime? get() = (content as? AirTimeContent.Loaded)?.airTime

    /** The Year in Review card: only for the current year's chip, as on the old screen. */
    val yearCard: YearInReviewCardModel?
        get() = airTime?.core?.takeIf { it.scope == PassportScope.YEAR && it.year == currentYear }?.toYearInReviewCard(today)

    fun chips(isPro: Boolean): List<AirTimeChip> = airTimeChips(years, lockedYears, isPro || overviewIsAllTime)
}

/**
 * The Air Time tab's store. One instance is shared by the tab, the Flight log, the Route map and the Delay
 * report (it is scoped to the tab's navigation entry), so they all show the same chip. Each chip's answer is
 * kept in memory for the session: a cached chip shows at once and is refreshed in the background.
 */
@HiltViewModel
class AirTimeViewModel @Inject constructor(
    private val repository: AirTimeRepository,
    private val clock: Clock,
    private val logbook: LogbookRepository = LogbookRepository.None,
) : ViewModel() {

    private val cache = mutableMapOf<Int?, AirTime>()
    private val previews = mutableMapOf<Int?, List<PastFlight>>()
    private val loadedAt = mutableMapOf<Int?, Instant>()
    private var job: Job? = null
    private var plan: Boolean? = null

    private val _uiState = MutableStateFlow(AirTimeUiState(today = passportToday(clock.now())))
    val uiState: StateFlow<AirTimeUiState> = _uiState.asStateFlow()

    init {
        load(year = null, pull = false)
        loadLogbook()
        viewModelScope.launch {
            // Another account signed in: nothing kept in memory is theirs.
            repository.userId.drop(1).collect { reset() }
        }
    }

    /** A chip was tapped. [year] null = the overview chip. */
    fun select(year: Int?) {
        if (year == _uiState.value.selectedYear) return
        load(year, pull = false)
    }

    /** Pull to refresh, and "Try again". */
    fun refresh() {
        load(_uiState.value.selectedYear, pull = true)
        loadLogbook()
    }

    /** The tab came back on screen: reload quietly when the numbers are older than [STALE_AFTER] or failed to load. */
    fun onShown() {
        val state = _uiState.value
        val year = state.selectedYear
        val at = loadedAt[year]
        val failed = state.content !is AirTimeContent.Loaded && state.content != AirTimeContent.Loading
        if (job?.isActive == true) return
        if (failed || (at != null && clock.now() - at > STALE_AFTER)) load(year, pull = false)
    }

    /** Something changed the flights elsewhere (a calendar flight was removed from the log): forget every answer. */
    fun invalidate() {
        cache.clear()
        previews.clear()
        loadedAt.clear()
        load(_uiState.value.selectedYear, pull = false)
        loadLogbook()
    }

    /**
     * The plan as the app knows it right now. When it changes while answers are kept (the user just bought Pro
     * on the paywall, or Pro ended), those answers were cut for the other plan: forget them and load again.
     */
    fun onPlan(isPro: Boolean) {
        val before = plan
        plan = isPro
        if (before == null || before == isPro) return
        val cutForOldPlan = if (isPro) cache.values.any { it.core.proLimited } else cache.isNotEmpty()
        if (cutForOldPlan) invalidate()
    }

    /** "Remove from Air Time" on a calendar flight (after the confirm dialog). */
    fun removeLogbookLeg(id: String) {
        viewModelScope.launch {
            val result = logbook.deleteLeg(id)
            // NotFound: it is gone already (another device), which is what the user wanted.
            val ok = result == ActionResult.Success || result == ActionResult.NotFound
            _uiState.update { it.copy(notice = if (ok) AirTimeNotice.LEG_REMOVED else AirTimeNotice.LEG_REMOVE_FAILED) }
            if (ok) invalidate()
        }
    }

    fun noticeShown() {
        _uiState.update { it.copy(notice = null) }
    }

    private fun reset() {
        job?.cancel()
        cache.clear()
        previews.clear()
        loadedAt.clear()
        _uiState.value = AirTimeUiState(today = passportToday(clock.now()))
        load(year = null, pull = false)
        loadLogbook()
    }

    private fun loadLogbook() {
        viewModelScope.launch {
            // A failure keeps what is shown; the section is an extra.
            val result = logbook.myLogbook() as? LogbookResult.Loaded ?: return@launch
            _uiState.update { it.copy(logbook = result.logbook.legs) }
        }
    }

    private fun load(year: Int?, pull: Boolean) {
        job?.cancel()
        val cached = cache[year]
        val today = passportToday(clock.now())
        _uiState.update {
            it.copy(
                selectedYear = year,
                today = today,
                content = cached?.let(AirTimeContent::Loaded) ?: AirTimeContent.Loading,
                lastAirTime = cached ?: it.lastAirTime,
                preview = previews[year].orEmpty(),
                refreshing = pull && cached != null,
            )
        }
        job = viewModelScope.launch {
            when (val result = repository.airTime(year, today.year)) {
                is AirTimeResult.Loaded -> {
                    val airTime = result.airTime
                    cache[year] = airTime
                    loadedAt[year] = clock.now()
                    _uiState.update { state ->
                        state.copy(
                            content = AirTimeContent.Loaded(airTime),
                            lastAirTime = airTime,
                            refreshing = false,
                            years = airTime.years,
                            lockedYears = airTime.lockedYears,
                            chipsKnown = true,
                            overviewIsAllTime = if (year == null) airTime.scope == PassportScope.ALL else state.overviewIsAllTime,
                        )
                    }
                    // The selected year has no flights any more (they were removed): back to the overview.
                    if (resolveSelectedYear(year, airTime.years) != year) {
                        cache.remove(year)
                        previews.remove(year)
                        loadedAt.remove(year)
                        launchOverview()
                        return@launch
                    }
                    loadPreview(year)
                }
                else -> _uiState.update { state ->
                    if (cached != null) {
                        // The older numbers stay; say so once.
                        state.copy(
                            refreshing = false,
                            notice = if (result == AirTimeResult.NotConfigured) state.notice else AirTimeNotice.LOAD_FAILED,
                        )
                    } else {
                        state.copy(
                            refreshing = false,
                            content = when (result) {
                                AirTimeResult.Offline -> AirTimeContent.Offline
                                AirTimeResult.NotConfigured -> AirTimeContent.NotConfigured
                                else -> AirTimeContent.Failed
                            },
                        )
                    }
                }
            }
        }
    }

    /** Leaves the running job first, so the new load is not cancelled together with it. */
    private fun launchOverview() {
        viewModelScope.launch { load(year = null, pull = false) }
    }

    private suspend fun loadPreview(year: Int?) {
        val result = repository.pastFlights(PastFlightsRequest(year = year, limit = FLIGHT_LOG_PREVIEW_ROWS))
        // A failure keeps the rows that are shown (or the section hidden): the numbers above are what matters.
        val rows = (result as? PastFlightsResult.Loaded)?.page?.rows?.take(FLIGHT_LOG_PREVIEW_ROWS) ?: return
        previews[year] = rows
        _uiState.update { if (it.selectedYear == year) it.copy(preview = rows) else it }
    }

    private companion object {
        val STALE_AFTER = 1.minutes
    }
}
