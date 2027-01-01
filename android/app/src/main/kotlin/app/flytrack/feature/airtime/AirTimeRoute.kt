package app.flytrack.feature.airtime

import android.icu.text.MeasureFormat
import android.icu.util.Measure
import android.icu.util.MeasureUnit
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.feature.profile.ProfileButton
import app.flytrack.ui.components.BackendNotConfiguredState
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.components.ErrorState
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.IconAction
import app.flytrack.ui.components.OfflineState
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.motion.RollingText
import app.flytrack.ui.nav.LocalBottomBarClearance
import app.flytrack.ui.nav.LocalShellChrome
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.coroutines.flow.drop
import java.text.NumberFormat
import java.util.Locale

/** Entry point of the Air Time tab (docs/AIR_TIME_SPEC.md section 2). */
@Composable
fun AirTimeRoute(
    onOpenFlightLog: () -> Unit,
    onOpenRouteMap: () -> Unit,
    onOpenDelayReport: () -> Unit,
    onOpenFlight: (flightId: String) -> Unit,
    onAddFlight: () -> Unit,
    viewModel: AirTimeViewModel = hiltViewModel(),
) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    // Back on the tab after a while (a flight may have landed since): reload quietly.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.onShown() }
    val paywall = LocalPaywallLauncher.current
    val share = rememberAirTimeShare()
    val isPro = LocalProState.current.isPro
    LaunchedEffect(isPro) { viewModel.onPlan(isPro) }
    AirTimeScreen(
        state = state,
        isPro = isPro,
        onSelect = viewModel::select,
        onRefresh = viewModel::refresh,
        onUpgrade = paywall::openPaywall,
        onOpenFlightLog = onOpenFlightLog,
        onOpenRouteMap = onOpenRouteMap,
        onOpenDelayReport = onOpenDelayReport,
        onOpenFlight = onOpenFlight,
        onAddFlight = onAddFlight,
        onNoticeShown = viewModel::noticeShown,
        onShare = { airTime -> share.share(ShareCardKind.SUMMARY, airTime) },
        profileAction = { ProfileButton() },
        map = { routes, airports, description, modifier -> RouteMapView(routes, airports, description, modifier) },
    )
}

/**
 * The tab without the map engine: [map] draws the routes and dots (MapLibre in the app; previews pass a plain
 * stand-in, since the native map cannot run in a unit test). The map comes first; the cards sit under "Your stats",
 * closed unless [initiallyExpanded] (screenshots) or the user opened it.
 */
@Composable
fun AirTimeScreen(
    state: AirTimeUiState,
    isPro: Boolean,
    onSelect: (Int?) -> Unit,
    onRefresh: () -> Unit,
    onUpgrade: () -> Unit,
    onOpenFlightLog: () -> Unit,
    onOpenRouteMap: () -> Unit,
    onOpenDelayReport: () -> Unit,
    onOpenFlight: (String) -> Unit,
    onAddFlight: () -> Unit,
    onNoticeShown: () -> Unit = {},
    onShare: (AirTime) -> Unit = {},
    profileAction: @Composable () -> Unit = {},
    initiallyExpanded: Boolean = false,
    map: @Composable (routes: List<FlownRoute>, airports: List<RouteAirport>, description: String, modifier: Modifier) -> Unit,
) {
    var statsExpanded by rememberSaveable { mutableStateOf(initiallyExpanded) }
    val mapHeight = airTimeMapHeight(LocalConfiguration.current.screenHeightDp)
    val snackbars = remember { SnackbarHostState() }
    AirTimeNoticeSnackbar(state.notice, snackbars, onRetry = onRefresh, onShown = onNoticeShown)
    val clearance = LocalBottomBarClearance.current
    val scroll = rememberScrollState()
    // The tab was tapped again while it is shown: back to the top.
    val chrome = LocalShellChrome.current
    LaunchedEffect(chrome) {
        snapshotFlow { chrome.reselected }.drop(1).collect { scroll.animateScrollTo(0) }
    }
    AnnounceChipChange(state)
    val shareable = state.airTime?.takeIf { !it.isEmpty }
    Scaffold(
        topBar = {
            FlyTrackTopBar(
                title = stringResource(R.string.passport_title),
                large = true,
                actions = {
                    // Hidden while Air Time is empty or still loading.
                    if (shareable != null) {
                        IconAction(
                            icon = painterResource(R.drawable.ic_share),
                            contentDescription = stringResource(R.string.shell_share_airtime_a11y),
                            onClick = { onShare(shareable) },
                        )
                    }
                    profileAction()
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbars, Modifier.padding(bottom = clearance)) },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            // The chips stay pinned under the title while the cards scroll.
            YearChips(state.chips(isPro), state.selectedYear, onSelect, known = state.chipsKnown || state.content !is AirTimeContent.Loading)
            val skeleton: @Composable ColumnScope.() -> Unit = {
                SkeletonBlock(width = null, height = mapHeight, shape = RoundedCornerShape(20.dp))
                if (statsExpanded) AirTimeSkeleton()
            }
            // A chip without numbers loads: the map stays (with the last routes) instead of being torn down and
            // built again when the answer arrives; only what is below it turns into skeletons.
            val loadingOver = state.lastAirTime.takeIf { state.content is AirTimeContent.Loading }
            val shown = if (loadingOver != null) state.copy(content = AirTimeContent.Loaded(loadingOver)) else state
            AirTimeStates(shown, onRefresh, scrollClearance = clearance, scroll = scroll, skeleton = skeleton) { airTime ->
                // Owner decision O3: no globe on Android; the flat offline route map stands in for it.
                RouteMapBox(airTime, mapHeight, map)
                if (loadingOver != null) {
                    SkeletonBlock(width = 220.dp, height = 20.dp)
                    StatsHeader(statsExpanded) { statsExpanded = !statsExpanded }
                    if (statsExpanded) AirTimeSkeleton()
                    return@AirTimeStates
                }
                if (!airTime.isEmpty) SummaryLine(airTime)
                if (airTime.core.proLimited && !isPro) AirTimeProLine(onUpgrade)
                if (airTime.isEmpty) {
                    AirTimeEmpty(state, onAddFlight)
                } else {
                    airTime.reviewYear(state.selectedYear, state.today)?.let { year ->
                        if (state.selectedYear == null) {
                            TextButton(onClick = { onSelect(year) }) {
                                Text(stringResource(R.string.review_open, year))
                            }
                        } else {
                            AirTimeReview(airTime, year, state.today)
                        }
                    }
                    StatsHeader(statsExpanded) { statsExpanded = !statsExpanded }
                    if (statsExpanded) {
                        SummaryCard(airTime, onShare = { onShare(airTime) }, onOpenRouteMap = onOpenRouteMap)
                        DelayCard(airTime, onOpenDelayReport)
                        PlaneCard(airTime)
                        FlightLogPreview(state.preview, onOpenFlightLog, onOpenFlight)
                    }
                }
            }
        }
    }
}

/**
 * 340dp, or 260dp on short phones. In landscape and small split-screen windows 0.4 × the height, so the line of
 * numbers starts above the bottom bar; there a drag on the map scrolls the page ([scrollPageOnShortWindows]).
 */
internal fun airTimeMapHeight(screenHeightDp: Int): Dp = when {
    screenHeightDp < SHORT_WINDOW_DP -> (screenHeightDp * 0.4f).dp.coerceAtLeast(140.dp)
    screenHeightDp < 700 -> 260.dp
    else -> 340.dp
}

/** Gutter: 16dp, 20dp on screens 400dp wide and up. */
@Composable
fun airTimeGutter(): Dp = if (LocalConfiguration.current.screenWidthDp >= 400) 20.dp else 16.dp

/**
 * The loading, error and loaded states every Air Time screen shares. [loaded] is one scrolling column with
 * the gutter and 16dp between cards, inside pull-to-refresh.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AirTimeStates(
    state: AirTimeUiState,
    onRefresh: () -> Unit,
    modifier: Modifier = Modifier,
    scrollClearance: Dp = 0.dp,
    scroll: androidx.compose.foundation.ScrollState = rememberScrollState(),
    skeleton: @Composable ColumnScope.() -> Unit = { AirTimeSkeleton() },
    loaded: @Composable ColumnScope.(AirTime) -> Unit,
) {
    val fill = modifier.fillMaxSize()
    val gutter = airTimeGutter()
    // "Try again" has to be reachable in landscape too.
    val page = fill.verticalScroll(scroll).padding(bottom = scrollClearance)
    when (val content = state.content) {
        AirTimeContent.Loading -> Column(
            page.padding(horizontal = gutter, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            content = skeleton,
        )
        AirTimeContent.Offline -> OfflineState(page, onRetry = onRefresh)
        AirTimeContent.NotConfigured -> BackendNotConfiguredState(page)
        AirTimeContent.Failed -> ErrorState(
            title = stringResource(R.string.passport_error_title),
            modifier = page,
            retryLabel = stringResource(R.string.action_retry),
            onRetry = onRefresh,
        )
        is AirTimeContent.Loaded -> PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = onRefresh, modifier = fill) {
            Column(
                Modifier
                    .fillMaxSize()
                    .verticalScroll(scroll)
                    .padding(start = gutter, end = gutter, top = 8.dp, bottom = 24.dp + scrollClearance),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                loaded(content.airTime)
            }
        }
    }
}

/** Three card skeletons: the cards keep their frame while a chip without numbers loads. */
@Composable
fun ColumnScope.AirTimeSkeleton() {
    SkeletonCard(lines = 4, hero = true)
    SkeletonCard(lines = 1, hero = true)
    SkeletonCard(lines = 1)
}

/** "Couldn't load your Air Time" with "Try again" while older numbers stay on screen, and the removal messages. */
@Composable
fun AirTimeNoticeSnackbar(notice: AirTimeNotice?, snackbars: SnackbarHostState, onRetry: () -> Unit, onShown: () -> Unit) {
    val text = when (notice) {
        null -> null
        AirTimeNotice.LOAD_FAILED -> stringResource(R.string.passport_error_title)
        AirTimeNotice.LEG_REMOVED -> stringResource(R.string.calendarimport_passport_removed)
        AirTimeNotice.LEG_REMOVE_FAILED -> stringResource(R.string.calendarimport_passport_remove_failed)
    }
    val retry = stringResource(R.string.action_retry)
    LaunchedEffect(notice) {
        if (notice == null || text == null) return@LaunchedEffect
        val retryable = notice == AirTimeNotice.LOAD_FAILED
        val result = snackbars.showSnackbar(
            message = text,
            actionLabel = retry.takeIf { retryable },
            // Long: the action must stay reachable for TalkBack and switch users.
            duration = if (retryable) SnackbarDuration.Long else SnackbarDuration.Short,
        )
        onShown()
        if (result == SnackbarResult.ActionPerformed && retryable) onRetry()
    }
}

/** One polite announcement after a chip change has loaded: "2025, 18 flights". Nothing while numbers roll. */
@Composable
private fun AnnounceChipChange(state: AirTimeUiState) {
    val view = LocalView.current
    val airTime = state.airTime
    var announcedFor by remember { mutableStateOf(state.selectedYear) }
    val text = airTime?.let {
        scopeLine(it.scope, it.core.year) + ", " + pluralStringResource(R.plurals.airtime_flights_count, it.core.flights, it.core.flights)
    }
    LaunchedEffect(state.selectedYear, text) {
        if (text == null || announcedFor == state.selectedYear) return@LaunchedEffect
        announcedFor = state.selectedYear
        view.announceForAccessibility(text)
    }
}

/** "11 days, 15 hours" for TalkBack, from the platform's formatter in its wide style. */
fun spokenDuration(minutes: Int, locale: Locale = Locale.getDefault()): String {
    val m = minutes.coerceAtLeast(0)
    val measures = buildList {
        if (m >= 1440) add(Measure(m / 1440, MeasureUnit.DAY))
        if (m >= 60 && (m % 1440) / 60 > 0) add(Measure((m % 1440) / 60, MeasureUnit.HOUR))
        // Days and hours drop the minutes, as the number on screen does.
        if (m < 1440 && (m % 60 > 0 || m < 60)) add(Measure(m % 60, MeasureUnit.MINUTE))
    }
    return try {
        MeasureFormat.getInstance(locale, MeasureFormat.FormatWidth.WIDE).formatMeasures(*measures.toTypedArray())
    } catch (_: RuntimeException) {
        airTimeText(m)
    }
}

@Composable
private fun AirTimeEmpty(state: AirTimeUiState, onAddFlight: () -> Unit) {
    val year = state.selectedYear
    EmptyState(
        title = stringResource(R.string.passport_empty_title),
        message = if (year != null) {
            stringResource(R.string.passport_empty_year_message, year)
        } else {
            stringResource(R.string.passport_empty_message)
        },
        icon = painterResource(R.drawable.ic_plane),
        actionLabel = stringResource(R.string.action_add_flight),
        onAction = onAddFlight,
    )
}

/** "53 flights · 196,901 km · 11d 15h" under the map, so the key numbers show while "Your stats" is closed. */
@Composable
private fun SummaryLine(airTime: AirTime) {
    val numbers = remember { NumberFormat.getIntegerInstance() }
    val core = airTime.core
    Text(
        stringResource(
            R.string.airtime_summary_line,
            pluralStringResource(R.plurals.airtime_flights_count, core.flights, core.flights),
            stringResource(R.string.airtime_distance_km, numbers.format(core.distanceKm)),
            airTimeText(core.airborneMinutes, rememberAirTimeWords()),
        ),
        style = MaterialTheme.typography.titleMedium,
        color = MaterialTheme.colorScheme.onSurface,
    )
}

/** The free plan covers the last 12 months (2.7): one line under the map that opens the plans. Hidden in crew mode. */
@Composable
private fun AirTimeProLine(onUpgrade: () -> Unit) {
    if (LocalUpsellsHidden.current) return
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClickLabel = stringResource(R.string.passport_pro_action), onClick = onUpgrade),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            stringResource(R.string.airtime_pro_title),
            style = MaterialTheme.typography.titleSmall,
            color = FlyTrackTheme.accentText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = FlyTrackTheme.accentText)
    }
}

/** "Your stats": closed by default, with a chevron that turns when open (like Past flights on My flights). */
@Composable
private fun StatsHeader(expanded: Boolean, onToggle: () -> Unit) {
    val stateText = stringResource(if (expanded) R.string.flights_section_expanded else R.string.flights_section_collapsed)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics(mergeDescendants = true) { stateDescription = stateText },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SectionCaption(stringResource(R.string.airtime_stats_title), Modifier.weight(1f))
        Icon(
            painter = painterResource(R.drawable.ic_chevron_right),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.rotate(if (expanded) 90f else 0f),
        )
    }
}

// ---- cards ---------------------------------------------------------------------------------------------

/** The summary stub card: time in the air on top, the field grid and the Route map button below. */
@Composable
private fun SummaryCard(airTime: AirTime, onShare: () -> Unit, onOpenRouteMap: () -> Unit) {
    val words = rememberAirTimeWords()
    val core = airTime.core
    val scope = scopeLine(core.scope, core.year)
    val label = stringResource(R.string.airtime_time_label)
    val spoken = "$label, ${spokenDuration(core.airborneMinutes)}, $scope"
    StubCard(
        top = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                // The caption, the number and the scope line read as one sentence.
                Column(Modifier.weight(1f).clearAndSetSemantics { contentDescription = spoken }) {
                    Text(label, style = FlyTrackTheme.type.caption, color = FlyTrackTheme.accentText)
                }
                IconButton(onClick = onShare, modifier = Modifier.size(48.dp)) {
                    Icon(
                        painterResource(R.drawable.ic_share),
                        contentDescription = stringResource(R.string.shell_share_airtime_a11y),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            Column(Modifier.clearAndSetSemantics {}) {
                FittedNumber(airTimeText(core.airborneMinutes, words), FlyTrackTheme.type.numeralHero, MaterialTheme.colorScheme.onSurface)
                Text(scope, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        bottom = {
            FieldGrid(airTimeFields(airTime))
            Spacer(Modifier.height(20.dp))
            RowButton(stringResource(R.string.airtime_open_routemap), onOpenRouteMap)
        },
    )
}

/** A card with a 3dp leading rule in [rule]. */
@Composable
fun RuledCard(rule: Color, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    FlyCard(modifier, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
        Row(Modifier.height(IntrinsicSize.Min)) {
            Box(Modifier.width(3.dp).fillMaxHeight().background(rule))
            Column(Modifier.weight(1f).padding(start = 13.dp, top = 16.dp, end = 16.dp, bottom = 16.dp), content = content)
        }
    }
}

/** The big "12 h" / "52 min": the number in the hero numeral, its unit smaller beside it. */
@Composable
fun LostTimeNumber(minutes: Int, modifier: Modifier = Modifier) {
    val words = rememberAirTimeWords()
    val parts = lostTimeParts(minutes)
    val whole = lostTimeText(minutes, words)
    // The unit word is what is left of the phrase without its number ("12 h" → "h").
    val unit = whole.replace(parts.value.toString(), "").trim()
    Row(modifier.clearAndSetSemantics {}, verticalAlignment = Alignment.Bottom) {
        RollingText(parts.value.toString(), style = FlyTrackTheme.type.numeralHero, color = MaterialTheme.colorScheme.onSurface)
        Spacer(Modifier.width(6.dp))
        Text(
            unit,
            style = MaterialTheme.typography.headlineSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(bottom = 11.dp),
        )
    }
}

/** The delay card of the tab: time lost, the average, and the way into the Delay report. */
@Composable
private fun DelayCard(airTime: AirTime, onOpenDelayReport: () -> Unit) {
    val delayed = airTime.delayed
    val status = FlyTrackTheme.statusColors
    val words = rememberAirTimeWords()
    val caption = stringResource(R.string.passport_total_delay)
    val rule = when {
        delayed.known == 0 -> MaterialTheme.colorScheme.outlineVariant
        delayed.count == 0 -> status.onTime.dot
        else -> status.delayed.dot
    }
    RuledCard(rule) {
        when {
            delayed.known == 0 -> Column(Modifier.semantics(mergeDescendants = true) {}) {
                CardCaption(caption)
                Spacer(Modifier.height(8.dp))
                Text(
                    stringResource(R.string.airtime_delay_unknown),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            delayed.count == 0 -> {
                Column(Modifier.semantics(mergeDescendants = true) {}) {
                    CardCaption(caption)
                    Spacer(Modifier.height(8.dp))
                    Text(stringResource(R.string.airtime_delay_none), style = FlyTrackTheme.type.statusWord, color = status.onTime.content)
                }
                Spacer(Modifier.height(16.dp))
                RowButton(stringResource(R.string.delayreport_title), onOpenDelayReport)
            }
            else -> {
                val average = airTime.avgDelayMin?.let { stringResource(R.string.airtime_delay_avg, durationText(it, words)) }
                val spoken = listOfNotNull(caption, spokenDuration(lostTimeSpokenMinutes(delayed.totalMin)), average).joinToString(", ")
                Column(Modifier.clearAndSetSemantics { contentDescription = spoken }) {
                    CardCaption(caption)
                    LostTimeNumber(delayed.totalMin)
                    if (average != null) {
                        Text(average, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Spacer(Modifier.height(16.dp))
                RowButton(stringResource(R.string.delayreport_title), onOpenDelayReport)
            }
        }
    }
}

/** The minutes TalkBack reads for the rounded time lost: whole hours from an hour up, as the number shows. */
fun lostTimeSpokenMinutes(minutes: Int): Int {
    val parts = lostTimeParts(minutes)
    return if (parts.unit == LostTimeUnit.HOURS) parts.value * 60 else parts.value
}

/** Most-flown plane: the model and how many flights. No tap action; hidden when no flight has a model. */
@Composable
private fun PlaneCard(airTime: AirTime) {
    val top = airTime.aircraftTop ?: return
    FlyCard {
        Row(Modifier.semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                CardCaption(stringResource(R.string.airtime_plane_caption))
                Spacer(Modifier.height(4.dp))
                Text(top.model, style = MaterialTheme.typography.headlineMedium, color = MaterialTheme.colorScheme.onSurface)
                Text(
                    pluralStringResource(R.plurals.airtime_flights_count, top.count, top.count),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Icon(painterResource(R.drawable.ic_plane), contentDescription = null, tint = FlyTrackTheme.pearl.faint, modifier = Modifier.size(28.dp))
        }
    }
}

/** "Flight log" with "See all" and the first five rows; hidden when there are no rows. */
@Composable
private fun FlightLogPreview(rows: List<PastFlight>, onOpenFlightLog: () -> Unit, onOpenFlight: (String) -> Unit) {
    if (rows.isEmpty()) return
    Column {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                stringResource(R.string.airtime_log_title),
                style = MaterialTheme.typography.titleLarge,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f).clickable(onClick = onOpenFlightLog).padding(vertical = 8.dp).semantics { heading() },
            )
            TextButton(onClick = onOpenFlightLog) { Text(stringResource(R.string.airtime_log_see_all)) }
        }
        Column(Modifier.clip(MaterialTheme.shapes.medium).background(MaterialTheme.colorScheme.surfaceContainerLow)) {
            rows.forEachIndexed { index, row ->
                if (index > 0) HairlineDivider(Modifier.padding(start = 68.dp))
                FlightLogRow(row, FlightLogSort.DATE_DESC, onClick = row.flightId?.let { id -> { onOpenFlight(id) } })
            }
        }
    }
}
