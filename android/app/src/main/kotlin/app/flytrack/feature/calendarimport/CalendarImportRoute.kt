package app.flytrack.feature.calendarimport

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.ui.text.style.TextAlign
import app.flytrack.ui.theme.FlyTrackTheme
import app.flytrack.ui.nav.LocalAppNavigator
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.components.ErrorState
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.LoadingState
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption

/**
 * Entry point of "Find my flights" (calendar import v2, free for everyone). [onOpen] opens Add flight for a row
 * that needs details or a pick; [onOpenPassport] and [onDone] are the finish state's buttons.
 */
@Composable
fun CalendarImportRoute(
    onOpen: (FindAction) -> Unit,
    onOpenPassport: () -> Unit,
    onDone: () -> Unit,
    onBack: () -> Unit,
) {
    val viewModel = hiltViewModel<CalendarImportViewModel>()
    val state by viewModel.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            viewModel.scan()
        } else {
            val activity = context.findActivity()
            val canAskAgain = activity != null && ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.READ_CALENDAR)
            viewModel.permissionDenied(permanently = !canAskAgain)
        }
    }
    LaunchedEffect(viewModel) { viewModel.start() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.onResume() }
    val startScan = {
        // The permission is asked for here, on the user's tap, and nowhere else.
        if (viewModel.canScanWithoutAsking) viewModel.scan() else launcher.launch(Manifest.permission.READ_CALENDAR)
    }
    CalendarImportScreen(
        state = state,
        onScan = startScan,
        onOpenAppSettings = { openAppSettings(context) },
        onToggle = viewModel::toggle,
        onSelectAll = viewModel::selectAll,
        onAdd = viewModel::addSelected,
        onStop = viewModel::stop,
        onOpen = onOpen,
        onOpenPassport = onOpenPassport,
        onDone = onDone,
        onReviewRest = viewModel::reviewRest,
        onBack = onBack,
    )
}

/** The activity behind a (possibly wrapped) Compose context. */
internal tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

internal fun openAppSettings(context: Context) {
    context.startActivity(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
    )
}

@Composable
fun CalendarImportScreen(
    state: CalendarImportState,
    onScan: () -> Unit,
    onOpenAppSettings: () -> Unit,
    onToggle: (String) -> Unit,
    onSelectAll: (FindKind, Boolean) -> Unit,
    onAdd: () -> Unit,
    onStop: () -> Unit,
    onOpen: (FindAction) -> Unit,
    onOpenPassport: () -> Unit,
    onDone: () -> Unit,
    onReviewRest: () -> Unit,
    onBack: () -> Unit,
) {
    Scaffold(
        topBar = { FlyTrackTopBar(title = stringResource(R.string.calendarimport_title), onBack = onBack) },
        bottomBar = {
            if (state is CalendarImportState.Results && !state.isEmpty && state.finish == null) BottomBar(state, onAdd, onStop)
        },
    ) { padding ->
        val modifier = Modifier.fillMaxSize().padding(padding)
        when (state) {
            CalendarImportState.Intro -> Intro(modifier, onScan)
            is CalendarImportState.PermissionDenied -> ErrorState(
                title = stringResource(R.string.calendarimport_denied_title),
                message = stringResource(R.string.calendarimport_denied_message),
                icon = painterResource(R.drawable.ic_calendar),
                modifier = modifier,
                retryLabel = stringResource(if (state.permanently) R.string.calendarimport_open_settings else R.string.calendarimport_try_again),
                onRetry = if (state.permanently) onOpenAppSettings else onScan,
            )
            CalendarImportState.Scanning -> LoadingState(modifier, label = stringResource(R.string.calendarimport_scanning))
            CalendarImportState.Unavailable -> ErrorState(
                title = stringResource(R.string.calendarimport_unavailable),
                modifier = modifier,
                retryLabel = stringResource(R.string.action_retry),
                onRetry = onScan,
            )
            is CalendarImportState.Results -> when {
                state.finish != null -> CalendarImportFinish(
                    finish = state.finish,
                    modifier = modifier,
                    onOpenPassport = onOpenPassport,
                    onDone = onDone,
                    onReviewRest = onReviewRest,
                )
                state.isEmpty -> NoCalendarFlights(state.eventsRead, modifier, onScan)
                else -> Results(state, modifier, onToggle, onSelectAll, onOpen, onScan)
            }
        }
    }
}

/** Nothing found (spec 5.6): a calm, centred block with ways forward instead of a dead end. */
@Composable
private fun NoCalendarFlights(eventsRead: Int, modifier: Modifier, onScan: () -> Unit) {
    val navigator = LocalAppNavigator.current
    Column(
        modifier.verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(
            painterResource(R.drawable.ic_calendar),
            contentDescription = null,
            tint = FlyTrackTheme.pearl.accentLine,
            modifier = Modifier.size(48.dp),
        )
        Spacer(Modifier.height(16.dp))
        Text(
            stringResource(R.string.calendarimport_none_title),
            style = MaterialTheme.typography.headlineSmall,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics { heading() },
        )
        Spacer(Modifier.height(8.dp))
        Text(
            pluralStringResource(R.plurals.calendarimport_empty_message, eventsRead, eventsRead),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(24.dp))
        PrimaryButton(
            text = stringResource(R.string.calendarimport_none_add_number),
            onClick = { navigator.openAddFlight() },
            icon = painterResource(R.drawable.ic_add),
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(10.dp))
        SecondaryButton(
            text = stringResource(R.string.flights_action_import_ticket),
            onClick = navigator::openImportTicket,
            icon = painterResource(R.drawable.ic_ticket),
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(10.dp))
        SecondaryButton(
            text = stringResource(R.string.calendarimport_scan_again),
            onClick = onScan,
            icon = painterResource(R.drawable.ic_refresh),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun Intro(modifier: Modifier, onScan: () -> Unit) {
    Column(modifier.verticalScroll(rememberScrollState()).padding(20.dp)) {
        Icon(painterResource(R.drawable.ic_calendar), contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(40.dp))
        Spacer(Modifier.height(12.dp))
        Text(
            stringResource(R.string.calendarimport_explainer_title),
            style = MaterialTheme.typography.headlineSmall,
            modifier = Modifier.semantics { heading() },
        )
        Spacer(Modifier.height(8.dp))
        Text(stringResource(R.string.calendarimport_intro), style = MaterialTheme.typography.bodyLarge)
        Spacer(Modifier.height(12.dp))
        Text(
            stringResource(R.string.calendarimport_privacy),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(20.dp))
        PrimaryButton(
            text = stringResource(R.string.calendarimport_cta_find),
            onClick = onScan,
            icon = painterResource(R.drawable.ic_calendar),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun Results(
    state: CalendarImportState.Results,
    modifier: Modifier,
    onToggle: (String) -> Unit,
    onSelectAll: (FindKind, Boolean) -> Unit,
    onOpen: (FindAction) -> Unit,
    onScan: () -> Unit,
) {
    val running = state.run != null
    LazyColumn(modifier, contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp)) {
        item(key = "summary") {
            Text(
                summaryText(state.upcoming.size, state.past.size),
                style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.padding(top = 8.dp, bottom = 4.dp).semantics { heading() },
            )
            if (state.truncated) {
                Text(
                    stringResource(R.string.calendarimport_truncated),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(bottom = 8.dp),
                )
            }
        }
        section(FindKind.UPCOMING, state.upcoming, state, running, onToggle, onSelectAll, onOpen)
        section(FindKind.PAST, state.past, state, running, onToggle, onSelectAll, onOpen)
        item(key = "footer") {
            HairlineDivider()
            SecondaryButton(
                text = stringResource(R.string.calendarimport_scan_again),
                onClick = onScan,
                enabled = !running,
                icon = painterResource(R.drawable.ic_refresh),
                modifier = Modifier.padding(vertical = 16.dp),
            )
        }
    }
}

@Composable
private fun summaryText(upcoming: Int, past: Int): String = when {
    upcoming > 0 && past > 0 -> stringResource(
        R.string.calendarimport_summary_both,
        pluralStringResource(R.plurals.calendarimport_summary_upcoming, upcoming, upcoming),
        pluralStringResource(R.plurals.calendarimport_summary_past, past, past),
    )
    upcoming > 0 -> pluralStringResource(R.plurals.calendarimport_summary_only_upcoming, upcoming, upcoming)
    else -> pluralStringResource(R.plurals.calendarimport_summary_only_past, past, past)
}

private fun LazyListScope.section(
    kind: FindKind,
    finds: List<CalendarFind>,
    state: CalendarImportState.Results,
    running: Boolean,
    onToggle: (String) -> Unit,
    onSelectAll: (FindKind, Boolean) -> Unit,
    onOpen: (FindAction) -> Unit,
) {
    if (finds.isEmpty()) return
    item(key = "header-$kind") {
        val selectable = finds.filter { state.canSelect(it) }
        val allOn = selectable.isNotEmpty() && selectable.all { it.selected }
        Row(Modifier.fillMaxWidth().padding(top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            SectionCaption(
                stringResource(if (kind == FindKind.UPCOMING) R.string.calendarimport_section_upcoming else R.string.calendarimport_section_past),
                modifier = Modifier.weight(1f),
            )
            if (selectable.isNotEmpty()) {
                TextButton(onClick = { onSelectAll(kind, !allOn) }, enabled = !running) {
                    Text(stringResource(if (allOn) R.string.calendarimport_select_none else R.string.calendarimport_select_all))
                }
            }
        }
    }
    items(finds, key = { it.id }) { find ->
        HairlineDivider()
        FindRow(find, state, running, onToggle, onOpen)
    }
}

@Composable
private fun FindRow(
    f: CalendarFind,
    state: CalendarImportState.Results,
    running: Boolean,
    onToggle: (String) -> Unit,
    onOpen: (FindAction) -> Unit,
) {
    val status = state.statuses[f.id]
    val canSelect = state.canSelect(f)
    val action = state.actionOf(f)
    val title = findTitle(f)
    val rowModifier = when {
        running -> Modifier
        // The whole row (at least 56 dp) is the checkbox for touch and TalkBack; it reads the row's title and details.
        canSelect -> Modifier.toggleable(value = f.selected, role = Role.Checkbox) { onToggle(f.id) }
        action != FindAction.None -> Modifier.clickable(role = Role.Button) { onOpen(action) }
        else -> Modifier
    }
    Row(
        rowModifier.semantics(mergeDescendants = true) {}.fillMaxWidth().defaultMinSize(minHeight = 56.dp).padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            val details = listOfNotNull(
                FlightTimeFormat.fullDate(f.date),
                f.departTime?.let { stringResource(R.string.calendarimport_departs_at, it) },
                f.flight?.takeIf { f.from != null || f.to != null },
            ).joinToString(" · ")
            Text(details, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (f.leg != null && f.legCount != null) {
                Text(
                    stringResource(R.string.calendarimport_leg_of, f.leg, f.legCount),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (status == null && f.state == FindState.NEW) {
                issueText(f)?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 2.dp))
                }
            }
            rowNote(f, status, action)?.let { (text, strong) ->
                Text(
                    text,
                    style = MaterialTheme.typography.bodySmall,
                    color = if (strong) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 2.dp).semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
        }
        when {
            f.state == FindState.TRACKED || f.state == FindState.IN_PASSPORT ->
                Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(24.dp))
            // The row is the click target (toggleable above); the box only shows the state.
            canSelect -> Checkbox(checked = f.selected, onCheckedChange = null, enabled = !running)
        }
    }
}

/** The one line under a row: its live status, else what it needs. Second value: show it in the accent colour. */
@Composable
private fun rowNote(f: CalendarFind, status: RowStatus?, action: FindAction): Pair<String, Boolean>? {
    // A row tracked another way since its failed attempt shows its new state, not the old failure.
    status?.takeUnless { it.retry && f.state != FindState.NEW }?.let {
        return when (it) {
            RowStatus.SEARCHING -> stringResource(R.string.calendarimport_status_searching) to false
            RowStatus.TRACKED_NOW -> stringResource(R.string.calendarimport_status_tracked) to true
            RowStatus.ADDED -> stringResource(R.string.calendarimport_status_added) to true
            RowStatus.IN_PASSPORT -> stringResource(R.string.calendarimport_row_in_passport) to true
            RowStatus.PICK_ONE -> stringResource(R.string.calendarimport_status_pick) to true
            RowStatus.NOT_FOUND -> stringResource(R.string.calendarimport_status_not_found) to false
            RowStatus.LIMIT -> stringResource(R.string.calendarimport_status_limit) to false
            RowStatus.BUDGET -> stringResource(R.string.import_budget_notice) to false
            RowStatus.OFFLINE -> stringResource(R.string.calendarimport_status_offline) to false
            RowStatus.FAILED -> stringResource(R.string.calendarimport_status_failed) to false
            RowStatus.TRACKING_LIMIT -> stringResource(R.string.calendarimport_status_tracking_limit) to false
            // Pro tiers: the free plan is full; accent colour, not a failure. Crew mode never mentions Pro.
            RowStatus.NEEDS_PRO -> if (LocalUpsellsHidden.current) {
                stringResource(R.string.calendarimport_status_tracking_limit) to false
            } else {
                stringResource(R.string.calendarimport_status_needs_pro) to true
            }
            RowStatus.FAILED_PAST -> stringResource(R.string.calendarimport_status_failed_past) to false
        }
    }
    return when {
        f.state == FindState.TRACKED -> stringResource(R.string.calendarimport_tracked) to true
        f.state == FindState.IN_PASSPORT -> stringResource(R.string.calendarimport_row_in_passport) to true
        f.confidence == FindConfidence.NEEDS_DETAILS ->
            stringResource(if (action != FindAction.None) R.string.calendarimport_row_needs_details else R.string.calendarimport_row_no_action) to false
        f.confidence == FindConfidence.UNSURE -> stringResource(R.string.calendarimport_row_unsure) to false
        else -> null
    }
}

@Composable
private fun BottomBar(state: CalendarImportState.Results, onAdd: () -> Unit, onStop: () -> Unit) {
    Surface(tonalElevation = 3.dp, shadowElevation = 6.dp) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp)) {
            val run = state.run
            if (run != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
                        Text(
                            stringResource(if (run.phase == BulkPhase.PAST) R.string.calendarimport_progress_passport else R.string.calendarimport_progress_title),
                            style = MaterialTheme.typography.titleSmall,
                        )
                        if (run.phase == BulkPhase.UPCOMING) {
                            Text(
                                stringResource(R.string.calendarimport_progress_count, run.done, run.total),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    if (run.phase == BulkPhase.UPCOMING) {
                        TextButton(onClick = onStop, enabled = !run.stopping) { Text(stringResource(R.string.calendarimport_stop)) }
                    }
                }
                Spacer(Modifier.height(8.dp))
                if (run.phase == BulkPhase.UPCOMING && run.total > 0) {
                    LinearProgressIndicator(progress = { run.done.toFloat() / run.total }, modifier = Modifier.fillMaxWidth())
                } else {
                    LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                }
                return@Column
            }
            val u = state.selectedUpcoming
            val p = state.selectedPast
            if (u > MAX_TRACK_PER_RUN) {
                Text(
                    stringResource(R.string.calendarimport_cap_note, MAX_TRACK_PER_RUN),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(bottom = 8.dp),
                )
            }
            val label = when {
                u > 0 && p > 0 -> stringResource(R.string.calendarimport_add_all, u + p)
                u > 0 -> stringResource(R.string.calendarimport_track_all, u)
                p > 0 -> pluralStringResource(R.plurals.calendarimport_add_past, p, p)
                else -> stringResource(R.string.calendarimport_nothing_selected)
            }
            PrimaryButton(text = label, onClick = onAdd, enabled = u + p > 0, modifier = Modifier.fillMaxWidth())
        }
    }
}

@Composable
private fun findTitle(f: CalendarFind): String {
    val from = f.from
    val to = f.to
    return when {
        from != null && to != null -> stringResource(R.string.calendarimport_title_route, from.iata, to.iata, from.city, to.city)
        to != null -> stringResource(R.string.calendarimport_title_to, to.city)
        from != null -> stringResource(R.string.calendarimport_title_from, from.city)
        f.flight != null -> f.flight
        else -> stringResource(R.string.calendarimport_title_unknown)
    }
}

/** The first thing worth checking, in words. */
@Composable
private fun issueText(f: CalendarFind): String? = when {
    ReviewIssue.CONFLICT in f.issues -> stringResource(R.string.calendarimport_issue_conflict)
    ReviewIssue.SAME_AIRPORT in f.issues -> stringResource(R.string.calendarimport_issue_same_airport)
    f.flight == null && f.action is FindAction.ByRoute -> stringResource(R.string.calendarimport_issue_no_number)
    ReviewIssue.UNTIMED in f.issues -> stringResource(R.string.calendarimport_issue_untimed)
    ReviewIssue.STATED_TIMES in f.issues -> stringResource(R.string.calendarimport_issue_stated_times)
    else -> null
}
