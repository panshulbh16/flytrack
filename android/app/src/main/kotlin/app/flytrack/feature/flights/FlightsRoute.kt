package app.flytrack.feature.flights

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.core.model.UserProfile
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.feature.status.ProviderStatusBanner
import app.flytrack.feature.status.ProviderStatusViewModel
import app.flytrack.feature.calendarimport.CalendarCardsViewModel
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.feature.calendarimport.CalendarFlightsCards
import app.flytrack.feature.onboarding.FirstRunLaunch
import app.flytrack.feature.onboarding.FirstRunTourScreen
import app.flytrack.feature.onboarding.FirstRunTourViewModel
import app.flytrack.feature.onboarding.TourDecision
import app.flytrack.feature.onboarding.tourDecision
import app.flytrack.feature.calendarimport.FindAction
import app.flytrack.feature.flights.presentation.FlightCardUiModel
import app.flytrack.feature.flights.presentation.ArrivalMoment
import app.flytrack.feature.flights.ui.FlightRow
import app.flytrack.feature.flights.ui.NextFlightCard
import app.flytrack.feature.flights.ui.RouteArcIllustration
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.motion.rememberReducedMotion
import app.flytrack.BuildConfig
import androidx.compose.foundation.background
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.TextButton
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.stateDescription
import app.flytrack.feature.flights.ui.PreviewFlights
import app.flytrack.feature.intel.ConnectionsUiState
import app.flytrack.feature.intel.connectionsItems
import app.flytrack.feature.intel.rememberConnections
import app.flytrack.feature.profile.ProfileButton
import app.flytrack.ui.nav.LocalBottomBarClearance
import app.flytrack.ui.nav.LocalShellChrome
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import app.flytrack.feature.account.SaveAccountCard
import app.flytrack.feature.account.SaveAccountHost
import app.flytrack.feature.account.SaveAccountViewModel
import app.flytrack.feature.gmailimport.GmailSuggestion
import app.flytrack.feature.gmailimport.ImportChooserSheet
import app.flytrack.feature.gmailimport.isGmailImportAvailable
import app.flytrack.feature.importticket.ScanBoardingPassButton
import app.flytrack.push.NotificationPermissionPrompt
import app.flytrack.ui.components.BackendNotConfiguredState
import app.flytrack.ui.components.DestructiveConfirmDialog
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.IconAction
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.ui.components.LoadingState
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.nav.LocalAppNavigator
import app.flytrack.ui.theme.FlyTrackTheme

/** Entry point of the start destination: the list of tracked flights. */
@Composable
fun FlightsRoute(
    onAddFlight: () -> Unit,
    onOpenFlight: (flightId: String) -> Unit,
    onOpenCalendarFind: (FindAction) -> Unit = {},
) {
    val viewModel: FlightsViewModel = hiltViewModel()
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val navigator = LocalAppNavigator.current
    var choosingImport by rememberSaveable { mutableStateOf(false) }

    val providerStatus: ProviderStatusViewModel = hiltViewModel()
    val providerState by providerStatus.state.collectAsStateWithLifecycle()
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.onScreenResumed()
        // The list refreshes when the screen comes back; the status is asked with it (throttled).
        providerStatus.checkIfDue()
    }

    // First-run tour: once per install, only with no flights, never on a launch from a link or a push.
    val tourViewModel: FirstRunTourViewModel = hiltViewModel()
    val calendarCards: CalendarCardsViewModel = hiltViewModel()
    val tourSeen by tourViewModel.seen.collectAsStateWithLifecycle()
    val trackedCount = if (state.isLoading) null else listOfNotNull(state.next).size + state.today.size + state.upcoming.size + state.past.size
    val tour = when (val seen = tourSeen) {
        null -> TourDecision.WAIT
        else -> tourDecision(seen, trackedCount, FirstRunLaunch.openedFromLink)
    }
    LaunchedEffect(tour) {
        if (tour == TourDecision.MARK_SEEN_SILENTLY) tourViewModel.markSeen()
    }
    // The tour covers the whole screen, the bottom bar included.
    val chrome = LocalShellChrome.current
    DisposableEffect(tour == TourDecision.SHOW) {
        chrome.barCovered = tour == TourDecision.SHOW
        onDispose { chrome.barCovered = false }
    }
    // P3: connection assistant (Pro; a teaser for free users who track a connecting trip).
    val connections = rememberConnections()

    // Save your account (accounts spec A.4.5): a gentle card for guests once they track a flight.
    val save: SaveAccountViewModel = hiltViewModel()
    val saveCard by save.saveCard.collectAsStateWithLifecycle()
    var saveSheetOpen by rememberSaveable { mutableStateOf(false) }
    val snackbars = remember { SnackbarHostState() }
    SaveAccountHost(save, sheetRequested = saveSheetOpen, onSheetClosed = { saveSheetOpen = false }, snackbars = snackbars)

    if (choosingImport) {
        ImportChooserSheet(
            onFromFile = navigator::openImportTicket,
            onFromGmail = navigator::openGmailImport,
            onDismiss = { choosingImport = false },
        )
    }

    // The tour is an overlay on this screen, not a destination: the back stack does not change.
    Box(Modifier.fillMaxSize()) {
        // While the tour covers the screen, TalkBack must not reach the list behind it.
        val behindTour = if (tour == TourDecision.SHOW) Modifier.clearAndSetSemantics {} else Modifier
        Box(Modifier.fillMaxSize().then(behindTour)) {
            FlightsScreen(
                state = state,
                onAddFlight = onAddFlight,
                // Without Gmail there is only one way to import, so the chooser is skipped.
                onImportTicket = { if (isGmailImportAvailable) choosingImport = true else navigator.openImportTicket() },
                onOpenFlight = onOpenFlight,
                // Re-fetch: the top-left button and pull-to-refresh run exactly this (flights, then Gmail and calendar).
                onRefresh = {
                    viewModel.refresh()
                    connections.refresh()
                    // Launch core A.9: at most one status call per ten minutes; failures are ignored.
                    providerStatus.checkIfDue()
                },
                onDismissRefetch = viewModel::dismissRefetchSummary,
                // Nothing connected: the result line opens the import screen (never a jump on its own).
                onConnectSources = { if (isGmailImportAvailable) navigator.openGmailImport() else navigator.openCalendarImport() },
                onArchive = viewModel::archive,
                onUntrack = viewModel::untrack,
                onUndo = viewModel::undo,
                onMessageShown = viewModel::messageShown,
                onAddGmailSuggestion = navigator::openAddFlightFromGmail,
                onDismissGmailSuggestion = viewModel::dismissGmailSuggestion,
                // The notification ask waits until the tour is closed (or known not to show).
                topContent = {
                    // "Live updates are slower / paused": nothing while the server says ok.
                    ProviderStatusBanner(providerState)
                    NotificationPermissionPrompt(suppressed = tour != TourDecision.NONE)
                },
                // Calendar import v2: "New flight found" banner and the one-time "Find my flights" card.
                calendarCards = { listEmpty -> CalendarFlightsCards(listEmpty = listEmpty, onOpen = onOpenCalendarFind) },
                onFindMyFlights = navigator::openCalendarImport,
                connections = connections.state.value,
                profileAction = { ProfileButton() },
                snackbars = snackbars,
                saveCard = {
                    if (saveCard.visible) {
                        SaveAccountCard(
                            onSave = { saveSheetOpen = true },
                            onDismiss = save::dismissCard,
                            modifier = Modifier.padding(bottom = 16.dp),
                        )
                    }
                },
            )
        }
        if (tour == TourDecision.SHOW) {
            FirstRunTourScreen(
                onSkip = tourViewModel::markSeen,
                onFindMyFlights = {
                    // Same as the promo card's button: the promo is done, then Find my flights opens.
                    tourViewModel.markSeen()
                    calendarCards.promoSeen()
                    navigator.openCalendarImport()
                },
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FlightsScreen(
    state: FlightsUiState,
    onAddFlight: () -> Unit,
    onImportTicket: () -> Unit,
    onOpenFlight: (flightId: String) -> Unit,
    onRefresh: () -> Unit,
    onArchive: (flightId: String) -> Unit,
    onUntrack: (flightId: String) -> Unit,
    onUndo: (FlightsMessage) -> Unit,
    onMessageShown: (FlightsMessage) -> Unit,
    onDismissRefetch: () -> Unit = {},
    onConnectSources: () -> Unit = {},
    onAddGmailSuggestion: (GmailSuggestion) -> Unit = {},
    onDismissGmailSuggestion: (suggestionId: String) -> Unit = {},
    topContent: @Composable () -> Unit = {},
    calendarCards: @Composable (listEmpty: Boolean) -> Unit = {},
    onFindMyFlights: () -> Unit = {},
    connections: ConnectionsUiState = ConnectionsUiState.Hidden,
    /** The profile button of the tab root (it needs the signed-in user, so the Route passes it in). */
    profileAction: @Composable () -> Unit = {},
    /** Shared with the save-account flow so its messages show here. */
    snackbars: SnackbarHostState = remember { SnackbarHostState() },
    /** "Save your account" card, below the next-flight hero. */
    saveCard: @Composable () -> Unit = {},
) {
    FlightsSnackbar(state.message, snackbars, onUndo, onMessageShown, onRetry = onRefresh)
    // Stop tracking deletes the PNR and seat saved for the flight, so it asks first (Undo still follows).
    var confirmUntrackId by rememberSaveable { mutableStateOf<String?>(null) }
    confirmUntrackId?.let { id ->
        DestructiveConfirmDialog(
            title = stringResource(R.string.flights_untrack_confirm_title),
            message = stringResource(R.string.flights_untrack_confirm_message),
            confirmLabel = stringResource(R.string.flights_action_untrack),
            onConfirm = {
                confirmUntrackId = null
                onUntrack(id)
            },
            onDismiss = { confirmUntrackId = null },
        )
    }
    val askUntrack: (String) -> Unit = { id -> confirmUntrackId = id }
    // Friends' flights live on the Friends tab: with no flights of the user's own, this tab is empty.
    val showEmpty = state.isEmpty
    // Room for the floating bottom bar: below the last row and under the snackbars.
    val clearance = LocalBottomBarClearance.current

    Scaffold(
        topBar = {
            FlyTrackTopBar(
                // No title, as iOS: the tab bar says "My flights", and Re-fetch needs the room on narrow phones.
                title = "",
                navigationIcon = { RefetchButton(running = state.isRefreshing, onClick = onRefresh) },
                actions = {
                    // Import a ticket, then the profile button. Settings and "Planes near me" are in the profile menu;
                    // adding a flight is the round Search button of the bottom bar.
                    IconAction(
                        icon = painterResource(R.drawable.ic_ticket),
                        contentDescription = stringResource(R.string.flights_action_import_ticket),
                        onClick = onImportTicket,
                    )
                    profileAction()
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbars, Modifier.padding(bottom = clearance)) },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            state.refetchSummary?.let { RefetchResultLine(it, onConnect = onConnectSources, onDismiss = onDismissRefetch) }
            topContent()
            if (isGmailImportAvailable && state.gmailSuggestions.isNotEmpty()) {
                FoundInGmailCard(state.gmailSuggestions, onAddGmailSuggestion, onDismissGmailSuggestion)
            }
            if (!state.isLoading && state.isBackendConfigured) calendarCards(showEmpty)
            // ponytail: the pull spinner shows only for a pull, as iOS .refreshable; the button shows its own "Checking…".
            var pulled by remember { mutableStateOf(false) }
            LaunchedEffect(state.isRefreshing) { if (!state.isRefreshing) pulled = false }
            PullToRefreshBox(
            isRefreshing = pulled && state.isRefreshing,
            onRefresh = { if (!state.isRefreshing) { pulled = true; onRefresh() } },
            modifier = Modifier.fillMaxSize().weight(1f),
        ) {
            when {
                state.isLoading -> LoadingState(modifier = Modifier.fillMaxSize())
                showEmpty -> EmptyFlights(state.isBackendConfigured, onAddFlight, onImportTicket, onFindMyFlights, clearance)
                else -> FlightList(state, onOpenFlight, onArchive, askUntrack, connections, clearance, saveCard)
            }
            }
        }
    }
}

@Composable
private fun FlightsSnackbar(
    message: FlightsMessage?,
    snackbars: SnackbarHostState,
    onUndo: (FlightsMessage) -> Unit,
    onMessageShown: (FlightsMessage) -> Unit,
    onRetry: () -> Unit,
) {
    val text = when (message) {
        null -> null
        is FlightsMessage.Archived -> stringResource(R.string.flights_message_archived)
        is FlightsMessage.Untracked -> stringResource(R.string.flights_message_untracked)
        FlightsMessage.Offline -> stringResource(R.string.flights_message_offline)
        FlightsMessage.RefreshFailed -> stringResource(R.string.flights_message_refresh_failed)
        FlightsMessage.ActionFailed -> stringResource(R.string.flights_message_action_failed)
        FlightsMessage.TrackingLimitReached -> trackingLimitMessage()
    }
    val undoLabel = stringResource(R.string.flights_action_undo)
    val retryLabel = stringResource(R.string.action_retry)
    // Pro tiers: the free plan's limit offers "Go Pro" (never in crew mode).
    val goProLabel = stringResource(R.string.billing_settings_go_pro).takeIf { trackingLimitOffersPro() }
    val paywall = LocalPaywallLauncher.current
    LaunchedEffect(message) {
        if (message == null || text == null) return@LaunchedEffect
        val undoable = message is FlightsMessage.Archived || message is FlightsMessage.Untracked
        // Offline and a failed refresh say what to do next: one "Try again" action.
        val retryable = message == FlightsMessage.Offline || message == FlightsMessage.RefreshFailed
        val goPro = message == FlightsMessage.TrackingLimitReached && goProLabel != null
        val result = snackbars.showSnackbar(
            message = text,
            actionLabel = when {
                undoable -> undoLabel
                retryable -> retryLabel
                goPro -> goProLabel
                else -> null
            },
            // Long, not Short: the action must stay reachable for TalkBack and switch users.
            duration = if (undoable || retryable || goPro) SnackbarDuration.Long else SnackbarDuration.Short,
        )
        if (result == SnackbarResult.ActionPerformed) {
            when {
                undoable -> onUndo(message)
                retryable -> onRetry()
                goPro -> paywall.openPaywall()
            }
        }
        onMessageShown(message)
    }
}

/** The free plan's tracking limit is an upsell: the user is not Pro and crew mode does not hide upsells. */
@Composable
internal fun trackingLimitOffersPro(): Boolean = !LocalProState.current.isPro && !LocalUpsellsHidden.current

/**
 * Restoring or re-tracking a flight hit the active-flight limit: "Free tracks 5 flights per month" on the
 * free plan, the archive-only text for Pro (anti-abuse cap) and in crew mode.
 */
@Composable
internal fun trackingLimitMessage(): String =
    if (trackingLimitOffersPro()) {
        pluralStringResource(R.plurals.flights_message_tracking_limit_free, UserProfile.FREE_TRACKING_LIMIT, UserProfile.FREE_TRACKING_LIMIT)
    } else {
        if (LocalProState.current.isPro) stringResource(R.string.flights_message_tracking_limit)
        else stringResource(R.string.addflight_free_month_used)
    }

/** Scrollable so that pull-to-refresh also works on the empty list. */
@Composable
private fun EmptyFlights(
    isBackendConfigured: Boolean,
    onAddFlight: () -> Unit,
    onImportTicket: () -> Unit,
    onFindMyFlights: () -> Unit,
    bottomClearance: Dp = 0.dp,
) {
    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = bottomClearance),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        if (isBackendConfigured || !BuildConfig.DEBUG) {
            Spacer(Modifier.height(24.dp))
            // Decorative: a calm arc with the plane on its way.
            RouteArcIllustration(Modifier.fillMaxWidth(0.8f).height(120.dp))
            Spacer(Modifier.height(16.dp))
            Text(
                text = stringResource(R.string.flights_empty_title),
                style = MaterialTheme.typography.headlineSmall,
                color = MaterialTheme.colorScheme.onBackground,
                textAlign = TextAlign.Center,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = stringResource(R.string.flights_empty_message),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(6.dp))
            // Calendar import v2: one tap asks for the calendar (only then) and lists the flights it holds.
            Text(
                text = stringResource(R.string.calendarimport_empty_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(20.dp))
            PrimaryButton(
                text = stringResource(R.string.calendarimport_cta_find),
                onClick = onFindMyFlights,
                icon = painterResource(R.drawable.ic_calendar),
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SecondaryButton(
                    text = stringResource(R.string.flights_action_import_ticket),
                    onClick = onImportTicket,
                    modifier = Modifier.weight(1f),
                )
                ScanBoardingPassButton(Modifier.weight(1f))
            }
            Spacer(Modifier.height(4.dp))
            TextButton(onClick = onAddFlight) { Text(stringResource(R.string.action_add_flight)) }
            Spacer(Modifier.height(40.dp))
        } else {
            // Developer builds without a server address explain it; release builds never show this.
            BackendNotConfiguredState()
        }
    }
}

@Composable
private fun FlightList(
    state: FlightsUiState,
    onOpenFlight: (String) -> Unit,
    onArchive: (String) -> Unit,
    onUntrack: (String) -> Unit,
    connections: ConnectionsUiState = ConnectionsUiState.Hidden,
    bottomClearance: Dp = 0.dp,
    saveCard: @Composable () -> Unit = {},
) {
    val navigator = LocalAppNavigator.current
    val reduced = rememberReducedMotion()
    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()
    // Collapsed by default; not kept across launches.
    var pastExpanded by rememberSaveable { mutableStateOf(false) }
    // The tab was tapped again while it is shown: back to the top.
    val chrome = LocalShellChrome.current
    LaunchedEffect(chrome) {
        snapshotFlow { chrome.reselected }.drop(1).collect { listState.animateScrollToItem(0) }
    }
    // Past flights is always the footer: its header (and open rows) sit at the bottom, just above the bottom bar,
    // while the list is short (also with no current flights); on a long list it is the last thing in the scroll.
    val tail = if (state.past.isEmpty()) 0 else 1 + if (pastExpanded) state.past.size else 0
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        verticalArrangement = remember(tail) { FooterAtBottom(tail) },
        // Bottom room so the last card's menu is not hidden behind the floating bottom bar.
        contentPadding = PaddingValues(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 24.dp + bottomClearance),
    ) {
        val next = state.next
        // The hero, then the save-account card and P3 connections right under it; at the top when there is no hero.
        fun LazyListScope.heroBlock() {
            next?.let { next ->
                // Same key as the flight's list row: when the hero lands past its window, the next row moves up.
                item(key = "flight:${next.card.flightId}", contentType = "next") {
                    val id = next.card.flightId
                    val archiveLabel = stringResource(R.string.flights_action_archive)
                    val untrackLabel = stringResource(R.string.flights_action_untrack)
                    NextFlightCard(
                        model = next,
                        onClick = { onOpenFlight(id) },
                        onFindBelt = { card ->
                            val belt = (card.arrivalMoment as? ArrivalMoment.Belt)?.belt
                            navigator.openTerminalMap(card.arrCode, belt = belt, flightId = card.flightId)
                        },
                        // The hero is the flight's only place on the list now, so it carries the same menu as a row.
                        menu = { FlightCardMenu(next.card.designator, onArchive = { onArchive(id) }, onUntrack = { onUntrack(id) }) },
                        extraActions = listOf(
                            CustomAccessibilityAction(archiveLabel) { onArchive(id); true },
                            CustomAccessibilityAction(untrackLabel) { onUntrack(id); true },
                        ),
                        modifier = Modifier.padding(bottom = 16.dp).then(if (reduced) Modifier else Modifier.animateItem()),
                    )
                }
            }
            // Below the hero, above the list (empty when the card is not shown).
            item(key = "save-account", contentType = "save-account") { saveCard() }
            connectionsItems(connections, onOpenFlight)
        }
        // Same three sections as iOS: Today and Upcoming flights are always open; the hero leads its own section.
        if (next == null) heroBlock()
        val heroToday = next != null && state.nextIsToday
        val heroUpcoming = next != null && !state.nextIsToday
        val showToday = heroToday || state.today.isNotEmpty()
        if (showToday) {
            item(key = "today-header", contentType = "header") {
                SectionCaption(stringResource(R.string.flights_section_today), Modifier.padding(top = 8.dp, bottom = 8.dp))
            }
            if (heroToday) heroBlock()
            groupedRows(state.today, past = false, reduced, onOpenFlight, onArchive, onUntrack)
        }
        if (heroUpcoming || state.upcoming.isNotEmpty()) {
            item(key = "upcoming-header", contentType = "header") {
                SectionCaption(
                    text = stringResource(R.string.flights_section_upcoming),
                    modifier = Modifier.padding(top = if (showToday) 24.dp else 8.dp, bottom = 8.dp),
                )
            }
            if (heroUpcoming) heroBlock()
            groupedRows(state.upcoming, past = false, reduced, onOpenFlight, onArchive, onUntrack)
        }
        if (state.past.isNotEmpty()) {
            item(key = "past-header", contentType = "header") {
                PastHeader(expanded = pastExpanded, onToggle = {
                    // Closed, the header is the last item. At the end of a long list its rows open below the screen:
                    // bring them into view once they are in the list.
                    val header = listState.layoutInfo.totalItemsCount - 1
                    pastExpanded = !pastExpanded
                    if (pastExpanded) scope.launch {
                        withFrameNanos {}
                        if (reduced) listState.scrollToItem(header) else listState.animateScrollToItem(header)
                    }
                })
            }
            if (pastExpanded) groupedRows(state.past, past = true, reduced, onOpenFlight, onArchive, onUntrack)
        }
    }
}

/** Top-aligned, but the last [tail] items sit together at the bottom while the list is shorter than the screen. */
internal class FooterAtBottom(private val tail: Int) : Arrangement.Vertical {
    override fun Density.arrange(totalSize: Int, sizes: IntArray, outPositions: IntArray) {
        var y = 0
        sizes.forEachIndexed { i, size -> outPositions[i] = y; y += size }
        val spare = totalSize - y
        if (spare > 0) for (i in maxOf(0, sizes.size - tail) until sizes.size) outPositions[i] += spare
    }
}

/** "Past flights": the only section that collapses (closed by default), with a chevron that turns when open. */
@Composable
private fun PastHeader(expanded: Boolean, onToggle: () -> Unit) {
    val stateText = stringResource(if (expanded) R.string.flights_section_expanded else R.string.flights_section_collapsed)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 16.dp)
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics(mergeDescendants = true) { stateDescription = stateText },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SectionCaption(stringResource(R.string.flights_section_past), Modifier.weight(1f))
        Icon(
            painter = painterResource(R.drawable.ic_chevron_right),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.rotate(if (expanded) 90f else 0f),
        )
    }
}

/** Top left of My flights: runs the same Re-fetch as pull-to-refresh; disabled with "Checking…" while it runs. */
@Composable
private fun RefetchButton(running: Boolean, onClick: () -> Unit) {
    val description = stringResource(if (running) R.string.flights_refetch_running_description else R.string.flights_refetch_description)
    TextButton(
        onClick = onClick,
        enabled = !running,
        contentPadding = PaddingValues(horizontal = 8.dp),
        modifier = Modifier.semantics { contentDescription = description },
    ) {
        if (running) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
        } else {
            Icon(painterResource(R.drawable.ic_refresh), contentDescription = null, modifier = Modifier.size(18.dp))
        }
        Spacer(Modifier.width(6.dp))
        Text(stringResource(if (running) R.string.flights_refetch_running else R.string.flights_refetch))
    }
}

/** The Re-fetch result under the top bar, with an X. Nothing connected: a tap on the text opens the import screen. */
@Composable
private fun RefetchResultLine(summary: RefetchSummary, onConnect: () -> Unit, onDismiss: () -> Unit) {
    val text = when {
        summary.asksToConnect && summary.flightsFailed -> stringResource(R.string.flights_refetch_connect_failed)
        summary.asksToConnect -> stringResource(R.string.flights_refetch_connect)
        else -> (listOfNotNull(stringResource(R.string.flights_refetch_flights_failed).takeIf { summary.flightsFailed }) +
            summary.parts.map { refetchPartText(it) }).joinToString(stringResource(R.string.flights_refetch_separator))
    }
    val openLabel = stringResource(R.string.flights_refetch_open_import)
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(
            text = text,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier
                .weight(1f)
                .then(if (summary.asksToConnect) Modifier.clickable(onClickLabel = openLabel, role = Role.Button, onClick = onConnect) else Modifier)
                .padding(vertical = 8.dp),
        )
        IconAction(
            icon = painterResource(R.drawable.ic_close),
            contentDescription = stringResource(R.string.flights_refetch_dismiss),
            onClick = onDismiss,
        )
    }
}

@Composable
private fun refetchPartText(part: RefetchPart): String = when (part) {
    RefetchPart.GmailReconnect -> stringResource(R.string.flights_refetch_gmail_reconnect)
    RefetchPart.GmailUnavailable -> stringResource(R.string.flights_refetch_gmail_unavailable)
    RefetchPart.GmailMoreToScan -> stringResource(R.string.flights_refetch_gmail_more)
    is RefetchPart.GmailToReview -> stringResource(R.string.flights_refetch_gmail_to_review, part.count)
    RefetchPart.GmailNoNew -> stringResource(R.string.flights_refetch_gmail_no_new)
    RefetchPart.GmailPending -> stringResource(R.string.flights_refetch_gmail_pending)
    is RefetchPart.CalendarToReview -> stringResource(R.string.flights_refetch_calendar_to_review, part.count)
    RefetchPart.CalendarNoNew -> stringResource(R.string.flights_refetch_calendar_no_new)
    RefetchPart.CalendarUnavailable -> stringResource(R.string.flights_refetch_calendar_unavailable)
}

/** Compact rows that read as one card: rounded at the ends, hairlines between (inset past the badge). */
private fun LazyListScope.groupedRows(
    cards: List<FlightCardUiModel>,
    past: Boolean,
    reduced: Boolean,
    onOpenFlight: (String) -> Unit,
    onArchive: (String) -> Unit,
    onUntrack: (String) -> Unit,
) {
    itemsIndexed(cards, key = { _, card -> "flight:${card.flightId}" }, contentType = { _, _ -> "flight" }) { index, card ->
        val radius = 14.dp
        val shape = RoundedCornerShape(
            topStart = if (index == 0) radius else 0.dp,
            topEnd = if (index == 0) radius else 0.dp,
            bottomStart = if (index == cards.lastIndex) radius else 0.dp,
            bottomEnd = if (index == cards.lastIndex) radius else 0.dp,
        )
        Column(
            Modifier
                .then(if (reduced) Modifier else Modifier.animateItem())
                .clip(shape)
                .background(MaterialTheme.colorScheme.surfaceContainerLow),
        ) {
            if (index > 0) HairlineDivider(Modifier.padding(start = 68.dp))
            FlightRow(
                model = card,
                past = past,
                onClick = { onOpenFlight(card.flightId) },
                menu = { FlightCardMenu(card.designator, onArchive = { onArchive(card.flightId) }, onUntrack = { onUntrack(card.flightId) }) },
            )
        }
    }
}

/** A menu rather than a swipe: it is discoverable, and reachable with TalkBack and a keyboard. */
@Composable
private fun FlightCardMenu(designator: String, onArchive: () -> Unit, onUntrack: () -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconAction(
            icon = painterResource(R.drawable.ic_more_vert),
            contentDescription = stringResource(R.string.flights_action_more, designator),
            onClick = { expanded = true },
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.flights_action_archive)) },
                onClick = {
                    expanded = false
                    onArchive()
                },
                leadingIcon = { Icon(painterResource(R.drawable.ic_archive), contentDescription = null) },
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.flights_action_untrack)) },
                onClick = {
                    expanded = false
                    onUntrack()
                },
                leadingIcon = { Icon(painterResource(R.drawable.ic_bell_off), contentDescription = null) },
            )
        }
    }
}

/** Pending bookings found in Gmail. "Add" opens Add flight filled in; nothing is tracked without confirming there. */
@Composable
private fun FoundInGmailCard(
    suggestions: List<GmailSuggestion>,
    onAdd: (GmailSuggestion) -> Unit,
    onDismiss: (suggestionId: String) -> Unit,
) {
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
    ) {
        // ponytail: scrolls inside a capped height; add a "see all" link to the Gmail screen if long lists show up.
        Column(Modifier.heightIn(max = 280.dp).verticalScroll(rememberScrollState()).padding(16.dp)) {
            SectionCaption(stringResource(R.string.flights_gmail_title))
            suggestions.forEach { suggestion ->
                Spacer(Modifier.height(12.dp))
                GmailSuggestionRow(suggestion, onAdd, onDismiss)
            }
        }
    }
}

@Composable
private fun GmailSuggestionRow(
    suggestion: GmailSuggestion,
    onAdd: (GmailSuggestion) -> Unit,
    onDismiss: (suggestionId: String) -> Unit,
) {
    val date = FlightTimeFormat.dayMonth(suggestion.date)
    val from = suggestion.fromIata
    val to = suggestion.toIata
    val headline = if (from != null && to != null) {
        stringResource(R.string.flights_gmail_row_route, suggestion.flight, date, from, to)
    } else {
        stringResource(R.string.flights_gmail_row, suggestion.flight, date)
    }
    // Every row has "Add" and "Dismiss": name the flight so TalkBack users know which one.
    val addDescription = stringResource(R.string.flights_gmail_add_description, suggestion.flight, date)
    val dismissDescription = stringResource(R.string.flights_gmail_dismiss_description, suggestion.flight, date)
    Text(headline, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onBackground)
    Text(
        text = suggestion.subject,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
    Spacer(Modifier.height(8.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PrimaryButton(
            text = stringResource(R.string.flights_gmail_add),
            onClick = { onAdd(suggestion) },
            modifier = Modifier.weight(1f).semantics { contentDescription = addDescription },
        )
        SecondaryButton(
            text = stringResource(R.string.flights_gmail_dismiss),
            onClick = { onDismiss(suggestion.id) },
            modifier = Modifier.weight(1f).semantics { contentDescription = dismissDescription },
        )
    }
}

@Preview(name = "List, light", showBackground = true, heightDp = 1100)
@Composable
private fun FlightsScreenLightPreview() {
    FlyTrackTheme(darkTheme = false) { PreviewScreen(PreviewFlights.listState()) }
}

@Preview(name = "List, dark", showBackground = true, heightDp = 1100)
@Composable
private fun FlightsScreenDarkPreview() {
    FlyTrackTheme(darkTheme = true) { PreviewScreen(PreviewFlights.listState()) }
}

@Preview(name = "Empty, light", showBackground = true)
@Composable
private fun FlightsScreenEmptyPreview() {
    FlyTrackTheme(darkTheme = false) { PreviewScreen(FlightsUiState(isLoading = false)) }
}

@Preview(name = "Empty, dark", showBackground = true)
@Composable
private fun FlightsScreenEmptyDarkPreview() {
    FlyTrackTheme(darkTheme = true) { PreviewScreen(FlightsUiState(isLoading = false)) }
}

// Past flights only: the closed "Past flights" header sits at the bottom, above the bottom bar.
@Preview(name = "Past only, light", showBackground = true)
@Composable
private fun FlightsScreenPastOnlyPreview() {
    FlyTrackTheme(darkTheme = false) { PreviewScreen(pastOnly()) }
}

@Preview(name = "Past only, dark", showBackground = true)
@Composable
private fun FlightsScreenPastOnlyDarkPreview() {
    FlyTrackTheme(darkTheme = true) { PreviewScreen(pastOnly()) }
}

private fun pastOnly() = PreviewFlights.listState().copy(next = null, today = emptyList(), upcoming = emptyList())

@Composable
private fun PreviewScreen(state: FlightsUiState) {
    FlightsScreen(
        state = state,
        onAddFlight = {},
        onImportTicket = {},
        onOpenFlight = {},
        onRefresh = {},
        onArchive = {},
        onUntrack = {},
        onUndo = {},
        onMessageShown = {},
    )
}
