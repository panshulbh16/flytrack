package app.flytrack.ui.nav

import app.flytrack.BuildConfig
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.material3.Scaffold
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavDestination
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.compose.currentBackStackEntryAsState
import app.flytrack.feature.airtime.AirTimeRoute
import app.flytrack.feature.airtime.AirTimeViewModel
import app.flytrack.feature.airtime.DelayReportRoute
import app.flytrack.feature.airtime.FlightLogRoute
import app.flytrack.feature.airtime.RouteMapRoute
import app.flytrack.feature.friends.FriendsTabRoute
import app.flytrack.feature.profile.EditProfileRoute
import app.flytrack.ui.motion.FlyMotion
import app.flytrack.ui.motion.rememberReducedMotion
import kotlinx.coroutines.flow.filterNotNull
import app.flytrack.feature.tripit.TripItDeepLinks
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.toRoute
import app.flytrack.core.model.TrackSource
import app.flytrack.feature.addflight.AddFlightRoute
import app.flytrack.feature.billing.ui.LocalProFlightId
import app.flytrack.feature.calendarimport.CalendarImportRoute
import app.flytrack.feature.calendarimport.FindAction
import app.flytrack.feature.family.FamilyRoute
import app.flytrack.feature.social.FriendPassportRoute
import app.flytrack.feature.billing.ui.PaywallRoute
import app.flytrack.feature.billing.ui.ProStateProvider
import app.flytrack.feature.flights.FlightDetailRoute
import app.flytrack.feature.flights.FlightsRoute
import app.flytrack.feature.account.DeleteAccountRoute
import app.flytrack.feature.forwarding.EmailForwardingRoute
import app.flytrack.feature.friends.AcceptFriendInviteRoute
import app.flytrack.feature.friends.FriendsRoute
import app.flytrack.feature.gmailimport.GmailImportRoute
import app.flytrack.feature.gmailimport.GmailSuggestion
import app.flytrack.feature.importticket.ImportTicketRoute
import app.flytrack.feature.settings.SettingsRoute
import app.flytrack.feature.settings.SettingsPageKind
import app.flytrack.feature.gift.MyGiftsRoute
import app.flytrack.feature.gift.RedeemGiftRoute
import app.flytrack.feature.radar.RadarRoute
import app.flytrack.feature.terminalmap.TerminalMapRoute

/** [AppNavigator] on top of a NavController. Also used by MainActivity to act on incoming intents. */
class NavControllerNavigator(private val navController: NavHostController) : AppNavigator {
    override fun openFlight(flightId: String) {
        navController.navigate(FlightDetail(flightId)) { launchSingleTop = true }
    }

    override fun openAddFlight(prefillFlight: String?, prefillDate: String?, prefillPnr: String?) {
        navController.navigate(AddFlight(prefillFlight, prefillDate, prefillPnr)) { launchSingleTop = true }
    }

    override fun openImportTicket() {
        navController.navigate(ImportTicket) { launchSingleTop = true }
    }

    override fun openGmailImport() {
        navController.navigate(GmailImport) { launchSingleTop = true }
    }

    /** Back from add-flight returns to wherever the suggestion was picked; the suggestion stays pending. */
    override fun openAddFlightFromGmail(s: GmailSuggestion) {
        navController.navigate(
            AddFlight(
                prefillFlight = s.flight,
                prefillDate = s.date.toString(),
                prefillPnr = s.pnr,
                prefillSource = TrackSource.GMAIL.wire,
                prefillGmailSuggestionId = s.id,
            ),
        ) { launchSingleTop = true }
    }

    override fun openSettings() {
        navController.navigate(Settings) { launchSingleTop = true }
    }

    override fun openSettingsPage(page: String) {
        navController.navigate(SettingsPage(page)) { launchSingleTop = true }
    }

    /**
     * Shows the root of [tab]. Each tab keeps its own state while another one is shown. System back on Friends or
     * Air Time returns to My flights, and back on My flights leaves the app.
     * @param keepState false when the switch starts on a pushed screen (calendar import's "See my Air Time"):
     *   that screen is dropped instead of being put back when its tab is shown again
     */
    fun selectTab(tab: AppTab, keepState: Boolean = true) {
        if (tab == AppTab.FLIGHTS) {
            // My flights is the bottom of the stack: showing it is a pop, never a navigate with restoreState.
            // (Popping to the start destination with saveState files the popped tab's state under My flights
            // as well, so a restoring navigate to My flights could bring that other tab straight back.)
            if (!navController.popBackStack<Flights>(inclusive = false, saveState = keepState)) {
                navController.navigate(Flights) { launchSingleTop = true }
            }
            return
        }
        navController.navigate(tab.route()) {
            popUpTo<Flights> { saveState = keepState }
            launchSingleTop = true
            restoreState = keepState
        }
    }

    /** "Open Air Time" is now "switch to the Air Time tab". */
    override fun openPassport() = selectTab(AppTab.AIR_TIME, keepState = currentTab() != null)

    override fun openFriendsTab() = selectTab(AppTab.FRIENDS, keepState = currentTab() != null)

    override fun openEditProfile() {
        navController.navigate(EditProfile) { launchSingleTop = true }
    }

    override fun openFlightLog() {
        navController.navigate(FlightLog) { launchSingleTop = true }
    }

    override fun openRouteMap() {
        navController.navigate(RouteMap) { launchSingleTop = true }
    }

    override fun openDelayReport() {
        navController.navigate(DelayReport) { launchSingleTop = true }
    }

    /** The tab whose root is on screen, null on a pushed screen. */
    fun currentTab(): AppTab? = navController.currentDestination?.tabOrNull()

    override fun openFriends() {
        navController.navigate(Friends) { launchSingleTop = true }
    }

    override fun openAcceptFriendInvite(prefillCode: String?) {
        navController.navigate(AcceptFriendInvite(prefillCode)) { launchSingleTop = true }
    }

    override fun openDeleteAccount() {
        navController.navigate(DeleteAccount) { launchSingleTop = true }
    }

    override fun openEmailForwarding() {
        navController.navigate(EmailForwarding) { launchSingleTop = true }
    }

    override fun openCalendarImport() {
        navController.navigate(CalendarImport) { launchSingleTop = true }
    }

    /** Back from add-flight returns to the suggestions, which then mark the flight as tracked. */
    override fun openAddFlightFromCalendar(flight: String?, date: String, from: String?, to: String?, past: Boolean) {
        navController.navigate(
            AddFlight(
                prefillFlight = flight,
                prefillDate = date,
                prefillSource = TrackSource.CALENDAR.wire,
                prefillFrom = from.takeIf { flight == null },
                prefillTo = to.takeIf { flight == null },
                prefillPast = past,
            ),
        ) { launchSingleTop = true }
    }

    override fun openFlightsList() {
        if (!navController.popBackStack<Flights>(inclusive = false)) navController.navigate(Flights) { launchSingleTop = true }
    }

    /** Opens Add flight for a calendar find that needs details or a pick. */
    fun openCalendarFind(action: FindAction) {
        when (action) {
            is FindAction.ByNumber -> openAddFlightFromCalendar(action.flight, action.date.toString(), null, null)
            is FindAction.ByRoute -> openAddFlightFromCalendar(null, action.date.toString(), action.from, action.to)
            is FindAction.PastByNumber -> openAddFlightFromCalendar(action.flight, action.date.toString(), null, null, past = true)
            FindAction.None -> Unit
        }
    }

    override fun openFriendPassport(friendId: String, friendName: String?) {
        navController.navigate(FriendPassport(friendId, friendName)) { launchSingleTop = true }
    }

    override fun openFamily(prefillCode: String?) {
        navController.navigate(Family(prefillCode)) { launchSingleTop = true }
    }

    override fun openRadar(iata: String?, lat: Double?, lon: Double?) {
        navController.navigate(Radar(iata, lat?.toString(), lon?.toString())) { launchSingleTop = true }
    }

    override fun openTerminalMap(iata: String, gate: String?, belt: String?, flightId: String?) {
        navController.navigate(TerminalMap(iata, gate, belt, flightId)) { launchSingleTop = true }
    }

    override fun openRedeemGift(prefillCode: String?) {
        navController.navigate(RedeemGift(prefillCode)) { launchSingleTop = true }
    }

    override fun openMyGifts() {
        navController.navigate(MyGifts) { launchSingleTop = true }
    }

    override fun back() {
        navController.popBackStack()
    }

    /** After a flight was added: leave the add/import screens and show the new flight above the list. */
    fun openFlightFromAdd(flightId: String) {
        navController.navigate(FlightDetail(flightId)) {
            popUpTo<Flights>()
            launchSingleTop = true
        }
    }

    /**
     * The importer found flight details. Drop the import screen and, when import was opened from
     * add-flight, that add-flight entry too, so Back returns to the flight list.
     */
    override fun openAddFlightFromImport(flight: String?, date: String?, pnr: String?, source: String?, seat: String?) {
        val removedAdd = navController.popBackStack<AddFlight>(inclusive = true)
        if (!removedAdd) navController.popBackStack<ImportTicket>(inclusive = true)
        navController.navigate(AddFlight(flight, date, pnr, source, seat)) { launchSingleTop = true }
    }
}

private fun AppTab.route(): Any = when (this) {
    AppTab.FLIGHTS -> Flights
    AppTab.FRIENDS -> FriendsTab
    AppTab.AIR_TIME -> AirTime
}

/** The tab this destination is the root of; null for every pushed screen (they hide the bottom bar). */
private fun NavDestination.tabOrNull(): AppTab? = when {
    hasRoute<Flights>() -> AppTab.FLIGHTS
    hasRoute<FriendsTab>() -> AppTab.FRIENDS
    hasRoute<AirTime>() -> AppTab.AIR_TIME
    else -> null
}

/**
 * The Air Time tab's store, shared with the screens pushed on top of it (Flight log, Route map, Delay report)
 * so they all show the same chip: it lives in the tab's own navigation entry.
 */
@Composable
private fun airTimeViewModel(navController: NavHostController, entry: NavBackStackEntry): AirTimeViewModel {
    val owner = remember(entry) {
        try {
            navController.getBackStackEntry<AirTime>()
        } catch (_: IllegalArgumentException) {
            // Not above the tab (should not happen): the screen keeps a store of its own.
            entry
        }
    }
    return hiltViewModel(owner)
}

/**
 * The app's navigation graph. Each destination delegates to one feature entry point
 * (`app.flytrack.feature.*.XxxRoute`); features never reference the NavController.
 */
@Composable
fun FlyTrackNavHost(
    modifier: Modifier = Modifier,
    navController: NavHostController = rememberNavController(),
    navigator: NavControllerNavigator = remember(navController) { NavControllerNavigator(navController) },
) {
    // P4: a TripIt redirect (flightnudge://tripit/...) shows Settings → Imports & calendar, where the TripIt section reads it.
    LaunchedEffect(navigator) {
        TripItDeepLinks.pending.filterNotNull().collect {
            navigator.openSettings()
            navigator.openSettingsPage(SettingsPageKind.IMPORTS.route)
        }
    }
    var origin by remember { mutableStateOf<Pair<Any, kotlinx.coroutines.Deferred<Boolean>>?>(null) }
    var saved by remember { mutableStateOf<Pair<NavBackStackEntry, app.flytrack.push.FirstOffer>?>(null) }
    androidx.lifecycle.compose.LifecycleEventEffect(androidx.lifecycle.Lifecycle.Event.ON_STOP) {
        origin = null
        saved?.second?.close()
        saved = null
    }
    var manualEntry by remember { mutableStateOf<NavBackStackEntry?>(null) }
    val chrome = remember { ShellChrome() }
    val backStackEntry by navController.currentBackStackEntryAsState()
    LaunchedEffect(backStackEntry) {
        if (manualEntry !== navController.currentBackStackEntry) {
            origin = null
            manualEntry = null
        }
        if (saved?.first !== navController.currentBackStackEntry) {
            saved?.second?.close()
            saved = null
        }
    }
    val currentTab = backStackEntry?.destination?.tabOrNull()
    // The bar slides out while a pushed screen comes in: it keeps showing the tab it was left on.
    var lastTab by remember { mutableStateOf(AppTab.FLIGHTS) }
    if (currentTab != null) lastTab = currentTab
    val reduced = rememberReducedMotion()
    CompositionLocalProvider(
        LocalAppNavigator provides navigator,
        LocalShellChrome provides chrome,
        LocalBottomBarClearance provides BottomBarClearance,
    ) {
        ProStateProvider(onOpenPaywall = { navController.navigate(Paywall) { launchSingleTop = true } }) {
            Scaffold(
                modifier = modifier,
                containerColor = Color.Transparent,
                // Every screen handles the system bars itself, as before.
                contentWindowInsets = WindowInsets(0, 0, 0, 0),
                bottomBar = {
                    AnimatedVisibility(
                        visible = currentTab != null && !chrome.barCovered,
                        enter = if (reduced) EnterTransition.None else slideInVertically(FlyMotion.standard()) { it } + fadeIn(FlyMotion.standard()),
                        exit = if (reduced) ExitTransition.None else slideOutVertically(FlyMotion.standard()) { it } + fadeOut(FlyMotion.standard()),
                    ) {
                        FlightNudgeBottomBar(
                            selected = lastTab,
                            onSelect = { tab ->
                                // The bar is only on tab roots, so the current tab is already at its root: scroll it to the top.
                                if (tab == navigator.currentTab()) chrome.reselected++ else navigator.selectTab(tab)
                            },
                            onSearch = { navigator.openAddFlight() },
                        )
                    }
                },
            ) { _ ->
            // The bar floats over the content: tab roots leave LocalBottomBarClearance free below their last row.
            NavHost(navController = navController, startDestination = Flights) {
                composable<Flights> { root ->
                    FlightsRoute(
                        onManual = { session, write ->
                            origin = session to write
                            navigator.openAddFlight()
                            manualEntry = navController.currentBackStackEntry
                        },
                        atRoot = { navController.currentBackStackEntry === root &&
                            root.lifecycle.currentState == androidx.lifecycle.Lifecycle.State.RESUMED &&
                            !navController.previousBackStackEntry.let { it?.destination?.hasRoute<AddFlight>() == true } },
                        onAddFlight = { navigator.openAddFlight() },
                        onOpenCalendarFind = navigator::openCalendarFind,
                        onOpenFlight = { flightId -> navigator.openFlight(flightId) },
                    )
                }
                composable<FriendsTab> {
                    FriendsTabRoute(
                        onAddFriend = navigator::openFriends,
                        onEnterCode = { navigator.openAcceptFriendInvite() },
                    )
                }
                composable<AirTime> {
                    AirTimeRoute(
                        onOpenFlightLog = navigator::openFlightLog,
                        onOpenRouteMap = navigator::openRouteMap,
                        onOpenDelayReport = navigator::openDelayReport,
                        onOpenFlight = { flightId -> navigator.openFlight(flightId) },
                        onAddFlight = { navigator.openAddFlight() },
                    )
                }
                composable<FlightLog> { entry ->
                    FlightLogRoute(
                        airTime = airTimeViewModel(navController, entry),
                        onOpenFlight = { flightId -> navigator.openFlight(flightId) },
                        onAddFlight = { navigator.openAddFlight() },
                        onBack = { navigator.back() },
                    )
                }
                composable<RouteMap> { entry ->
                    RouteMapRoute(airTime = airTimeViewModel(navController, entry), onBack = { navigator.back() })
                }
                composable<DelayReport> { entry ->
                    DelayReportRoute(
                        airTime = airTimeViewModel(navController, entry),
                        onOpenFlight = { flightId -> navigator.openFlight(flightId) },
                        onBack = { navigator.back() },
                    )
                }
                composable<EditProfile> {
                    EditProfileRoute(onBack = { navigator.back() })
                }
                composable<AddFlight> { entry ->
                    val route = entry.toRoute<AddFlight>()
                    CompositionLocalProvider(app.flytrack.feature.addflight.LocalNumberEntry provides (entry === manualEntry)) {
                    AddFlightRoute(
                        prefillFlight = route.prefillFlight,
                        prefillDate = route.prefillDate,
                        prefillPnr = route.prefillPnr,
                        prefillSource = route.prefillSource,
                        prefillSeat = route.prefillSeat,
                        prefillGmailSuggestionId = route.prefillGmailSuggestionId,
                        prefillFrom = route.prefillFrom,
                        prefillTo = route.prefillTo,
                        prefillPast = route.prefillPast,
                        onDone = { flightId -> if (flightId != null) navigator.openFlightFromAdd(flightId) else navigator.back() },
                        onSaved = { flight, row ->
                            if (navController.currentBackStackEntry === entry) {
                                val source = origin.takeIf { entry === manualEntry }
                                origin = null
                                navigator.openFlightFromAdd(flight)
                                val detail = navController.currentBackStackEntry
                                if (detail != null && detail.destination.hasRoute<FlightDetail>() && source != null && row != null) {
                                    saved = detail to app.flytrack.push.FirstOffer(source.first, source.second, row, flight)
                                }
                            }
                        },
                        onBack = { navigator.back() },
                    )
                    }
                }
                composable<FlightDetail> { entry ->
                    val flightId = entry.toRoute<FlightDetail>().flightId
                    CompositionLocalProvider(
                        LocalProFlightId provides flightId,
                        app.flytrack.push.LocalFirstOffer provides saved?.takeIf { it.first === entry }?.second,
                    ) {
                        FlightDetailRoute(
                            currentEntry = { navController.currentBackStackEntry === entry },
                            openAlerts = { navigator.openSettingsPage(SettingsPageKind.ALERTS.route) },
                            flightId = flightId,
                            onBack = { navigator.back() },
                        )
                    }
                }
                composable<Settings> {
                    SettingsRoute(onBack = { navigator.back() })
                }
                composable<SettingsPage> { entry ->
                    SettingsRoute(onBack = { navigator.back() }, page = SettingsPageKind.fromRoute(entry.toRoute<SettingsPage>().page))
                }
                composable<ImportTicket> {
                    ImportTicketRoute(
                        onParsed = { flight, date, pnr, source -> navigator.openAddFlightFromImport(flight, date, pnr, source) },
                        onBack = { navigator.back() },
                    )
                }
                composable<Passport> {
                    // Kept for old callers: it only forwards to the Air Time tab.
                    LaunchedEffect(Unit) {
                        navController.popBackStack()
                        navigator.selectTab(AppTab.AIR_TIME, keepState = false)
                    }
                }
                composable<Friends> {
                    FriendsRoute(onEnterCode = { navigator.openAcceptFriendInvite() }, onBack = { navigator.back() })
                }
                composable<AcceptFriendInvite> { entry ->
                    AcceptFriendInviteRoute(
                        prefillCode = entry.toRoute<AcceptFriendInvite>().prefillCode,
                        onDone = navigator::openFriendsTab,
                        onBack = { navigator.back() },
                    )
                }
                composable<DeleteAccount> {
                    // Deleted: every screen of the old account is dropped; My flights shows the fresh guest.
                    DeleteAccountRoute(onBack = { navigator.back() }, onDeleted = navigator::openFlightsList)
                }
                composable<EmailForwarding> {
                    EmailForwardingRoute(onBack = { navigator.back() })
                }
                composable<CalendarImport> {
                    CalendarImportRoute(
                        onOpen = navigator::openCalendarFind,
                        // "See my Air Time": the import screens are dropped and the Air Time tab is shown.
                        onOpenPassport = { navigator.selectTab(AppTab.AIR_TIME, keepState = false) },
                        onDone = navigator::openFlightsList,
                        onBack = { navigator.back() },
                    )
                }
                composable<FriendPassport> { entry ->
                    val route = entry.toRoute<FriendPassport>()
                    FriendPassportRoute(friendId = route.friendId, friendName = route.friendName, onBack = { navigator.back() })
                }
                composable<Family> { entry ->
                    FamilyRoute(prefillCode = entry.toRoute<Family>().prefillCode, onBack = { navigator.back() })
                }
                composable<Paywall> {
                    if (BuildConfig.PLAY_BILLING_ENABLED) {
                        PaywallRoute(onBack = { navigator.back() })
                    } else {
                        // Ignore a paywall destination restored from an earlier build.
                        LaunchedEffect(Unit) { navigator.back() }
                    }
                }
                // P4: radar, terminal maps, Gift Pro.
                composable<Radar> { entry ->
                    val route = entry.toRoute<Radar>()
                    RadarRoute(iata = route.iata, lat = route.lat?.toDoubleOrNull(), lon = route.lon?.toDoubleOrNull(), onBack = { navigator.back() })
                }
                composable<TerminalMap> { entry ->
                    val route = entry.toRoute<TerminalMap>()
                    TerminalMapRoute(
                        iata = route.iata,
                        gate = route.gate,
                        belt = route.belt,
                        flightId = route.flightId,
                        onBack = { navigator.back() },
                    )
                }
                composable<RedeemGift> { entry ->
                    RedeemGiftRoute(prefillCode = entry.toRoute<RedeemGift>().prefillCode, onBack = { navigator.back() })
                }
                composable<MyGifts> {
                    MyGiftsRoute(onBack = { navigator.back() })
                }
                composable<GmailImport> {
                    GmailImportRoute(
                        onOpenSuggestion = navigator::openAddFlightFromGmail,
                        onImportManually = navigator::openImportTicket,
                        onTypeInstead = { navigator.openAddFlight() },
                        onBack = { navigator.back() },
                    )
                }
            }
            }
        }
    }
}
