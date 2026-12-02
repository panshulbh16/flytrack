package app.flytrack.feature.airtime

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.ui.components.BackendNotConfiguredState
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.components.ErrorState
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.IconAction
import app.flytrack.ui.components.OfflineState
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.motion.pressScale
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter

/**
 * Entry point of the Flight log (docs/AIR_TIME_SPEC.md section 3). [airTime] is the Air Time tab's store:
 * the chip selected there is the one shown here, and changing it here changes it everywhere.
 */
@Composable
fun FlightLogRoute(
    airTime: AirTimeViewModel,
    onOpenFlight: (flightId: String) -> Unit,
    onAddFlight: () -> Unit,
    onBack: () -> Unit,
    viewModel: FlightLogViewModel = hiltViewModel(),
) {
    val shared by airTime.uiState.collectAsStateWithLifecycle()
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    LaunchedEffect(shared.selectedYear) { viewModel.setYear(shared.selectedYear) }
    val paywall = LocalPaywallLauncher.current
    val isPro = LocalProState.current.isPro
    LaunchedEffect(isPro) {
        airTime.onPlan(isPro)
        viewModel.onPlan(isPro)
    }
    val storedDensity by viewModel.storedDensity.collectAsStateWithLifecycle()
    val largeText = isLargeText()
    FlightLogScreen(
        state = state,
        density = effectiveDensity(storedDensity, largeText),
        showDensityToggle = showsDensityToggle(largeText),
        onDensity = viewModel::setDensity,
        chips = shared.chips(isPro),
        chipsKnown = shared.chipsKnown,
        onBack = onBack,
        onSelectYear = airTime::select,
        onQueryChange = viewModel::onQueryChange,
        onSortChip = viewModel::onSortChip,
        onRefresh = viewModel::refresh,
        onLoadMore = viewModel::loadMore,
        onRetryMore = viewModel::retryMore,
        onOpenFlight = onOpenFlight,
        onAddFlight = onAddFlight,
        onUpgrade = paywall::openPaywall,
    )
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun FlightLogScreen(
    state: FlightLogUiState,
    chips: List<AirTimeChip>,
    onBack: () -> Unit,
    onSelectYear: (Int?) -> Unit,
    onQueryChange: (String) -> Unit,
    onSortChip: (SortChip) -> Unit,
    onRefresh: () -> Unit,
    onLoadMore: () -> Unit,
    onRetryMore: () -> Unit,
    onOpenFlight: (String) -> Unit,
    onAddFlight: () -> Unit,
    onUpgrade: () -> Unit,
    chipsKnown: Boolean = true,
    /** What the rows are drawn with (already resolved against the text size). */
    density: FlightLogDensity = FlightLogDensity.COMFORTABLE,
    /** False at accessibility text sizes: compact rows are not offered there. */
    showDensityToggle: Boolean = false,
    onDensity: (FlightLogDensity) -> Unit = {},
) {
    val snackbars = remember { SnackbarHostState() }
    Scaffold(
        topBar = {
            FlyTrackTopBar(
                title = stringResource(R.string.airtime_log_title),
                onBack = onBack,
                actions = {
                    if (showDensityToggle) {
                        // The icon shows the layout the tap switches to; the label names that action.
                        val compact = density == FlightLogDensity.COMPACT
                        IconAction(
                            icon = painterResource(if (compact) R.drawable.ic_density_comfortable else R.drawable.ic_density_compact),
                            contentDescription = stringResource(
                                if (compact) R.string.flightlog_density_comfortable_a11y else R.string.flightlog_density_compact_a11y,
                            ),
                            onClick = { onDensity(density.toggled) },
                        )
                    }
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbars) },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            YearChips(chips, state.year, onSelectYear, known = chipsKnown)
            SearchField(state.queryText, onQueryChange, Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
            SortChips(state.sort, onSortChip)
            val fill = Modifier.fillMaxSize()
            when (state.status) {
                FlightLogStatus.LOADING -> Column(fill.padding(horizontal = 16.dp, vertical = 8.dp)) {
                    repeat(8) { SkeletonRow() }
                }
                FlightLogStatus.OFFLINE -> OfflineState(fill, onRetry = onRefresh)
                FlightLogStatus.NOT_CONFIGURED -> BackendNotConfiguredState(fill)
                FlightLogStatus.FAILED -> ErrorState(
                    title = stringResource(R.string.passport_error_title),
                    modifier = fill,
                    retryLabel = stringResource(R.string.action_retry),
                    onRetry = onRefresh,
                )
                FlightLogStatus.LOADED -> PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = onRefresh, modifier = fill) {
                    when {
                        state.noResults -> Column(fill.verticalScroll(rememberScrollState())) {
                            EmptyState(
                                title = stringResource(R.string.flightlog_no_results_title),
                                message = stringResource(R.string.flightlog_no_results_body),
                                icon = painterResource(R.drawable.ic_search),
                            )
                        }
                        state.isEmpty -> Column(fill.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
                            EmptyState(
                                title = stringResource(R.string.passport_empty_title),
                                message = state.year?.let { stringResource(R.string.passport_empty_year_message, it) }
                                    ?: stringResource(R.string.passport_empty_message),
                                icon = painterResource(R.drawable.ic_plane),
                                actionLabel = stringResource(R.string.action_add_flight),
                                onAction = onAddFlight,
                            )
                            if (state.showsHiddenRow) HiddenFlightsRow(state.hidden, onUpgrade)
                        }
                        else -> FlightList(state, density, onLoadMore, onRetryMore, onOpenFlight, onUpgrade)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FlightList(
    state: FlightLogUiState,
    density: FlightLogDensity,
    onLoadMore: () -> Unit,
    onRetryMore: () -> Unit,
    onOpenFlight: (String) -> Unit,
    onUpgrade: () -> Unit,
) {
    val listState = rememberLazyListState()
    val loadMore by rememberUpdatedState(onLoadMore)
    // The next page is asked for when the last ten rows come into view.
    LaunchedEffect(listState) {
        snapshotFlow {
            val info = listState.layoutInfo
            (info.visibleItemsInfo.lastOrNull()?.index ?: -1) to info.totalItemsCount
        }
            .distinctUntilChanged()
            .filter { (last, total) -> total > 0 && last >= total - 1 - FLIGHT_LOG_PREFETCH_ROWS }
            .collect { loadMore() }
    }
    val sections = state.sections
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
    ) {
        sections.forEach { section ->
            // Keyed by the section's first row: a group key can come back twice ("A320" and "a320" sort together).
            stickyHeader(key = "header:${section.rows.firstOrNull()?.id ?: section.key}", contentType = "header") {
                SectionHeader(section, state.sort)
            }
            itemsIndexed(section.rows, key = { _, row -> row.id }, contentType = { _, _ -> "row" }) { index, row ->
                val radius = 14.dp
                val shape = RoundedCornerShape(
                    topStart = if (index == 0) radius else 0.dp,
                    topEnd = if (index == 0) radius else 0.dp,
                    bottomStart = if (index == section.rows.lastIndex) radius else 0.dp,
                    bottomEnd = if (index == section.rows.lastIndex) radius else 0.dp,
                )
                Column(Modifier.clip(shape).background(MaterialTheme.colorScheme.surfaceContainerLow)) {
                    val compact = density == FlightLogDensity.COMPACT
                    if (index > 0) HairlineDivider(Modifier.padding(start = if (compact) 52.dp else 68.dp))
                    FlightLogRow(row, state.sort, onClick = row.flightId?.let { id -> { onOpenFlight(id) } }, density = density)
                }
            }
        }
        when {
            state.loadingMore -> item(key = "footer:loading", contentType = "footer") {
                Box(Modifier.fillMaxWidth().padding(vertical = 16.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(strokeWidth = 2.dp, modifier = Modifier.size(24.dp))
                }
            }
            state.moreFailed -> item(key = "footer:failed", contentType = "footer") {
                Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        stringResource(R.string.flightlog_more_failed),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = onRetryMore) { Text(stringResource(R.string.action_retry)) }
                }
            }
            state.showsHiddenRow -> item(key = "footer:hidden", contentType = "footer") {
                HiddenFlightsRow(state.hidden, onUpgrade, Modifier.padding(top = 16.dp))
            }
        }
    }
}

/** "12 older flights are in Pro" with "See plans". Crew mode hides Pro offers: there it is the text alone. */
@Composable
private fun HiddenFlightsRow(hidden: Int, onUpgrade: () -> Unit, modifier: Modifier = Modifier) {
    FlyCard(modifier) {
        Text(
            pluralStringResource(R.plurals.flightlog_hidden, hidden, hidden),
            style = MaterialTheme.typography.titleMedium,
            color = MaterialTheme.colorScheme.onSurface,
        )
        if (!LocalUpsellsHidden.current) {
            Spacer(Modifier.height(12.dp))
            SecondaryButton(text = stringResource(R.string.passport_pro_action), onClick = onUpgrade)
        }
    }
}

/** A group header: the group's name on the left, its count over the whole filtered set on the right. */
@Composable
private fun SectionHeader(section: FlightLogSection, sort: FlightLogSort) {
    val first = section.rows.firstOrNull()
    val title = when {
        section.isUnknown -> stringResource(R.string.flightlog_group_unknown)
        sort == FlightLogSort.FROM -> first?.depCity?.let { stringResource(R.string.flightlog_group_place, section.key, it) } ?: section.key
        sort == FlightLogSort.TO -> first?.arrCity?.let { stringResource(R.string.flightlog_group_place, section.key, it) } ?: section.key
        sort == FlightLogSort.AIRLINE -> airlineDisplayName(first?.airlineName, section.key) ?: section.key
        else -> section.key
    }
    Row(
        Modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.background)
            .padding(top = 16.dp, bottom = 8.dp)
            .semantics(mergeDescendants = true) { heading() },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title,
            style = FlyTrackTheme.type.caption,
            color = FlyTrackTheme.accentText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Spacer(Modifier.width(12.dp))
        Text(
            pluralStringResource(R.plurals.airtime_flights_count, section.count, section.count),
            style = FlyTrackTheme.type.caption,
            color = FlyTrackTheme.accentText,
            maxLines = 1,
        )
    }
}

/**
 * One past flight, comfortable layout: the airline tile, "6E 1248 · SIN → BLR" with the date, and the two
 * cities. A flight added from the calendar shows a small calendar glyph. Tappable only with [onClick].
 */
@Composable
fun FlightLogRow(
    row: PastFlight,
    sort: FlightLogSort,
    onClick: (() -> Unit)?,
    modifier: Modifier = Modifier,
    density: FlightLogDensity = FlightLogDensity.COMFORTABLE,
) {
    val route = "${row.dep} → ${row.arr}"
    val extra = when (sort) {
        FlightLogSort.PLANE -> row.aircraftModel
        FlightLogSort.REG -> row.aircraftReg
        else -> null
    }
    val line1 = listOfNotNull(row.designator, route, extra).joinToString(" · ")
    val cities = stringResource(R.string.flightlog_row_cities, row.fromPlace, row.toPlace)
    val date = mediumDateText(row.date)

    // One element for TalkBack: "IndiGo 6E 1248, Singapore to Bengaluru, 29 November 2026".
    val flightName = listOfNotNull(airlineDisplayName(row.airlineName, row.carrier)?.takeIf { it != row.carrier }, row.designator).joinToString(" ")
    val longDate = longDateText(row.date)
    val spoken = buildString {
        if (flightName.isEmpty()) {
            append(cities).append(", ").append(longDate)
        } else {
            append(stringResource(R.string.flightlog_row_a11y, flightName, row.fromPlace, row.toPlace, longDate))
        }
        if (row.isCalendar) append(", ").append(stringResource(R.string.flightlog_from_calendar_a11y))
    }
    val interaction = remember { MutableInteractionSource() }
    val large = isLargeText()
    // Compact is never drawn at accessibility text sizes, whatever the caller passes.
    val compact = density == FlightLogDensity.COMPACT && !large
    Row(
        modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = if (compact) 48.dp else 64.dp)
            .then(
                if (onClick != null) {
                    Modifier.pressScale(interaction).clickable(interactionSource = interaction, indication = ripple(), role = Role.Button, onClick = onClick)
                } else {
                    Modifier
                },
            )
            .clearAndSetSemantics { contentDescription = spoken }
            .padding(horizontal = 12.dp, vertical = if (compact) 6.dp else 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (compact) {
            CompactRowContent(row, route, compactDateText(row.date, withYear = compactDateHasYear(sort)))
            return@Row
        }
        AirlineMonogramTile(row.carrier, size = 40.dp)
        Spacer(Modifier.width(16.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    line1,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                // At large text sizes the date gets a line of its own, below.
                if (!large) {
                    Spacer(Modifier.width(8.dp))
                    DateLabel(date, row.isCalendar)
                }
            }
            Text(cities, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface)
            if (large) DateLabel(date, row.isCalendar)
        }
    }
}

/** The compact row, one line: small tile, "6E 1248", "SIN → BLR", and the short date at the end. */
@Composable
private fun RowScope.CompactRowContent(row: PastFlight, route: String, date: String) {
    AirlineMonogramTile(row.carrier, size = 28.dp)
    Spacer(Modifier.width(12.dp))
    row.designator?.let {
        Text(
            it,
            style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold),
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
            softWrap = false,
        )
        Spacer(Modifier.width(8.dp))
    }
    Text(
        route,
        style = MaterialTheme.typography.bodyLarge,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
        modifier = Modifier.weight(1f),
    )
    Spacer(Modifier.width(8.dp))
    DateLabel(date, row.isCalendar)
}

@Composable
private fun DateLabel(date: String, fromCalendar: Boolean) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (fromCalendar) {
            Icon(painterResource(R.drawable.ic_calendar), contentDescription = null, tint = FlyTrackTheme.pearl.faint, modifier = Modifier.size(14.dp))
            Spacer(Modifier.width(4.dp))
        }
        Text(date, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, softWrap = false)
    }
}

@Composable
private fun SkeletonRow() {
    Row(Modifier.fillMaxWidth().height(64.dp), verticalAlignment = Alignment.CenterVertically) {
        SkeletonBlock(width = 40.dp, height = 40.dp, shape = RoundedCornerShape(8.dp))
        Spacer(Modifier.width(16.dp))
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SkeletonBlock(width = 160.dp, height = 12.dp)
            SkeletonBlock(width = 220.dp, height = 16.dp)
        }
    }
}

/** The search field: a leading search glyph, the placeholder, and a clear button while there is text. */
@Composable
private fun SearchField(text: String, onChange: (String) -> Unit, modifier: Modifier = Modifier) {
    OutlinedTextField(
        value = text,
        onValueChange = onChange,
        modifier = modifier.fillMaxWidth(),
        placeholder = { Text(stringResource(R.string.flightlog_search_hint), maxLines = 1, overflow = TextOverflow.Ellipsis) },
        leadingIcon = { Icon(painterResource(R.drawable.ic_search), contentDescription = null) },
        trailingIcon = if (text.isNotEmpty()) {
            { IconAction(painterResource(R.drawable.ic_close), stringResource(R.string.action_close), onClick = { onChange("") }) }
        } else {
            null
        },
        singleLine = true,
        shape = MaterialTheme.shapes.medium,
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Search),
    )
}

/** The sort chips in one scrolling row. Exactly one is selected; Date shows its direction and flips when tapped again. */
@Composable
private fun SortChips(sort: FlightLogSort, onChip: (SortChip) -> Unit) {
    LazyRow(
        Modifier.fillMaxWidth(),
        contentPadding = PaddingValues(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        items(SortChip.entries, key = { it.name }) { chip ->
            val selected = sort.chip == chip
            val label = stringResource(
                when (chip) {
                    SortChip.DATE -> R.string.flightlog_sort_date
                    SortChip.FROM -> R.string.flightlog_sort_from
                    SortChip.TO -> R.string.flightlog_sort_to
                    SortChip.AIRLINE -> R.string.flightlog_sort_airline
                    SortChip.PLANE -> R.string.flightlog_sort_plane
                    SortChip.REG -> R.string.flightlog_sort_reg
                },
            )
            val spoken = when {
                chip != SortChip.DATE || !selected -> label
                sort == FlightLogSort.DATE_ASC -> stringResource(R.string.flightlog_sort_oldest_a11y)
                else -> stringResource(R.string.flightlog_sort_newest_a11y)
            }
            val shown = when {
                chip != SortChip.DATE || !selected -> label
                sort == FlightLogSort.DATE_ASC -> "$label ↑"
                else -> "$label ↓"
            }
            Box(
                Modifier
                    .height(48.dp)
                    .selectable(selected = selected, role = Role.Tab, onClick = { onChip(chip) })
                    .clearAndSetSemantics { contentDescription = spoken }
                    .padding(vertical = 6.dp)
                    .clip(MaterialTheme.shapes.small)
                    .background(if (selected) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent)
                    .border(BorderStroke(1.dp, if (selected) Color.Transparent else MaterialTheme.colorScheme.outlineVariant), MaterialTheme.shapes.small)
                    .padding(horizontal = 12.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    shown,
                    style = MaterialTheme.typography.labelLarge,
                    color = if (selected) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    softWrap = false,
                )
            }
        }
    }
}
