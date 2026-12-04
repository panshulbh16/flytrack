import Combine
import FlyTrackCore
import SwiftData
import SwiftUI
import UIKit
import UserNotifications
#if canImport(FirebaseMessaging)
import FirebaseMessaging
#endif

@main
struct FlyTrackApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var shell: AppShell
    /// Kept for the app's lifetime. A ModelContext does not retain its container, and a fetch on a
    /// context whose container was released crashes.
    private let container: ModelContainer

    init() {
        let container = try! ModelContainer(
            for: CachedFlightRecord.self, CachedTrackingRecord.self, CachedProfileRecord.self,
            GmailSuggestionRecord.self, GmailSeenMessageRecord.self
        )
        self.container = container
        let shell = AppShell(context: container.mainContext)
        _shell = State(initialValue: shell)
        delegate.shell = shell
        Self.styleNavigationBars()
    }

    /// Large and inline titles use the system font (bold SF Pro large title, semibold inline title) in ink, so they
    /// follow Dynamic Type (docs/UI_FRIENDLY_PASS.md 1.2). Only the colour is set here.
    private static func styleNavigationBars() {
        let ink = UIColor(FlyColor.ink)
        let appearance = UINavigationBar.appearance()
        appearance.largeTitleTextAttributes = [.foregroundColor: ink]
        appearance.titleTextAttributes = [.foregroundColor: ink]
    }

    var body: some Scene {
        WindowGroup {
            RootView(shell: shell)
                .onOpenURL { url in shell.open(url) }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            Task { await GmailBackground.appOpened(shell: shell) }
            // Delivery receipts for alerts that arrived while the app was in the background (P2 contract section 3).
            Task { await shell.receipts.sweepDelivered() }
            // A delay heard while the app was away moves the "time to leave" reminder (P2 wave 2 section 5).
            Task { await shell.resyncLeaveReminders() }
            // Calendar import v2 section 6: a quiet calendar re-scan at most every 12 hours (only with access).
            Task { await CalendarAutoPickup.appOpened(shell: shell) }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    var shell: AppShell?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Set here, unconditionally: a tap or action that launched the app must reach PushBridge with or
        // without Firebase, and AppShell.bootstrap() does not run on a background launch.
        UNUserNotificationCenter.current().delegate = PushBridge.shared
        GmailNotifications.registerCategory()
        if let shell { GmailBackground.register(shell: shell) }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard AppConfig.pushPlistPresent else { return }
        #if canImport(FirebaseMessaging)
        Messaging.messaging().apnsToken = deviceToken
        // Firebase declines the launch-time token request until the APNs token is set and does not
        // retry by itself, so a phone with no cached FCM token would never register. Ask again now.
        Messaging.messaging().token { token, _ in
            guard let token else { return }
            Task { @MainActor in PushBridge.shared.onToken?(token) }
        }
        #endif
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let data = stringMap(userInfo)
        Task { @MainActor in
            await self.shell?.handlePush(data)
            completionHandler(.newData)
        }
    }
}

private func stringMap(_ userInfo: [AnyHashable: Any]) -> [String: String] {
    var data: [String: String] = [:]
    for (key, value) in userInfo {
        if let key = key as? String, let value = value as? String { data[key] = value }
    }
    return data
}

@MainActor
final class AppShell: ObservableObject {
    let stack: SupabaseStack
    let auth: LiveAuthRepository
    let flights: LiveFlightRepository
    let profiles: LiveProfileRepository
    let settings: DeviceSettings
    let push: LivePush
    let cloud: LiveCloudParser
    let extractor: OnDeviceExtractor
    let gmailAPI = GmailAPIClient()
    let gmailStore: SwiftDataGmailStore
    let gmailAuth: GmailAuth
    let shared = SharedContentHolder()
    let clock: FlyClock = SystemClock()
    let billing: BillingGateway
    let pro: ProCenter
    let sharing: LiveFlightSharing
    let checkinRules: LiveCheckinRules
    let airportHealth: LiveAirportHealth
    let passport: LivePassport
    // Air Time (docs/AIR_TIME_SPEC.md): one store for the tab, the Flight log, the Route map and the Delay report.
    let pastFlights: LivePastFlights
    let airTimeStore: AirTimeStore
    let displayNames: LiveDisplayName
    let alertPrefs: LiveAlertPrefs
    let receipts: PushReceipts
    // P2 wave 2 (docs/P2_WAVE2_CONTRACTS.md).
    let friends: LiveFriends
    let forwarding: LiveForwarding
    // Launch core (docs/LAUNCH_CORE_SPEC.md): the "live updates are slower / paused" notice and account deletion.
    let providerStatus: ProviderStatusStore
    let accountDeletionGateway: LiveAccountDeletion
    let accountDeletion: AccountDeletionService
    let calendarFeed: LiveCalendarFeed
    let forecast: LiveForecast
    let travelTimes: DeviceTravelTimes
    let leaveReminders: LocalLeaveReminders
    // P3 flight intelligence and widgets (docs/P3_CONTRACTS.md A2, A4, A5, B1–B4, B7).
    let intel: LiveFlightIntel
    let widgets = WidgetPublisher()
    // P3 search / social / watch (docs/P3_CONTRACTS.md A3, B5, B6, B9, B10, B12, B13).
    let p3: P3Center
    // P4: radar, TripIt, Gift Pro, terminal maps (docs/P4_CONTRACTS.md).
    let p4: P4Center
    // Calendar import v2 (docs/CALENDAR_IMPORT_V2_CONTRACTS.md): logbook, auto-pickup, banner.
    let calendarImport: CalendarImportCenter
    // "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.3): one store for the card, the sheet and Settings, and the
    // merge ticket that survives the user-data wipe.
    let pendingMergeStore: UserDefaultsPendingMergeStore
    let saveAccount: SaveAccountStore
    private var p3Changes: AnyCancellable?
    private var calendarChanges: AnyCancellable?
    private var p4Changes: AnyCancellable?
    private var crewModeChanges: AnyCancellable?

    @Published var session: SessionState = .loading
    /// The selected tab (docs/AIR_TIME_SPEC.md 1.2). Each tab has its own navigation stack.
    @Published var tab: AppTab = .flights
    @Published var flightsPath = NavigationPath()
    @Published var friendsPath = NavigationPath()
    @Published var airTimePath = NavigationPath()
    /// The stack of the Search button's Add flight screen.
    @Published var searchPath = NavigationPath()
    /// Bumped when the Search tab is left after a flight was opened, so the next Search starts with a fresh Add flight.
    @Published var searchSession = 0
    /// The profile's display name, for the avatar on every tab. Nil when none is set.
    @Published var displayName: String?
    /// "Your account was deleted": shown once over My flights after the local reset (launch core B.5).
    @Published var accountDeletedNotice = false

    /// False: the Search button selects its own tab, whose root is Add flight (the fallback of section 1.2).
    /// True: the Search button is never selected and pushes Add flight on the current tab's stack instead.
    static let searchPushesAddFlight = false

    /// The navigation stack of the tab on screen: every `shell.path.append(...)` pushes where the user is looking.
    var path: NavigationPath {
        get {
            switch tab {
            case .flights: return flightsPath
            case .friends: return friendsPath
            case .airTime: return airTimePath
            case .search: return searchPath
            }
        }
        set {
            switch tab {
            case .flights: flightsPath = newValue
            case .friends: friendsPath = newValue
            case .airTime: airTimePath = newValue
            case .search: searchPath = newValue
            }
        }
    }
    /// Bumped when Gmail suggestions change outside the Gmail screen (background check, Not now, wipe), so the
    /// Found in Gmail card reloads.
    @Published var gmailRevision = 0
    /// This launch came from a link or a notification tap: the first-run tour waits for a plain launch
    /// (docs/UI_FRIENDLY_PASS.md 7.3). Set before the Flights screen decides, never cleared while the app runs.
    var openedFromLink = false

    init(context: ModelContext) {
        let stack = SupabaseStack(context: context)
        self.stack = stack
        auth = LiveAuthRepository(stack: stack)
        flights = LiveFlightRepository(stack: stack)
        profiles = LiveProfileRepository(stack: stack)
        settings = DeviceSettings()
        push = LivePush(flights: flights, client: stack.client)
        cloud = LiveCloudParser(stack: stack, auth: auth)
        extractor = OnDeviceExtractor()
        gmailStore = SwiftDataGmailStore(context: context)
        gmailAuth = GmailAuth(settings: settings, api: gmailAPI)
        let billing = makeBillingGateway()
        self.billing = billing
        // P3 B13: a family member has no Pro of their own in `profiles`; the cached family grant fills the gap.
        let familyGrant = FamilyGrantCache(stack: stack)
        pro = ProCenter(service: ProService(
            billing: billing, profiles: profiles, auth: auth, sync: LiveEntitlementSync(stack: stack), clock: clock,
            family: familyGrant
        ))
        sharing = LiveFlightSharing(stack: stack, auth: auth)
        checkinRules = LiveCheckinRules(stack: stack)
        airportHealth = LiveAirportHealth(stack: stack)
        let passport = LivePassport(stack: stack)
        self.passport = passport
        let pastFlights = LivePastFlights(stack: stack)
        self.pastFlights = pastFlights
        airTimeStore = AirTimeStore(model: AirTimeModel(source: passport, pastFlights: pastFlights, clock: clock))
        alertPrefs = LiveAlertPrefs(stack: stack)
        let wave2 = Wave2Backend(stack: stack, auth: auth)
        displayNames = LiveDisplayName(backend: wave2, profiles: profiles)
        friends = LiveFriends(backend: wave2)
        forwarding = LiveForwarding(backend: wave2)
        providerStatus = ProviderStatusStore(model: ProviderStatusModel(source: LiveProviderStatus(backend: wave2), clock: clock))
        let deletionGateway = LiveAccountDeletion(stack: stack, auth: auth)
        accountDeletionGateway = deletionGateway
        accountDeletion = AccountDeletionService(auth: auth, gateway: deletionGateway)
        calendarFeed = LiveCalendarFeed(backend: wave2)
        forecast = LiveForecast(backend: wave2)
        intel = LiveFlightIntel(backend: wave2)
        p3 = P3Center(stack: stack, flights: flights, backend: wave2, familyGrant: familyGrant)
        p4 = P4Center(stack: stack, auth: auth, backend: wave2, billing: billing)
        calendarImport = CalendarImportCenter(calendar: p3.calendar, airports: p3.airports, flights: flights, backend: wave2, clock: clock)
        let pendingMergeStore = UserDefaultsPendingMergeStore()
        self.pendingMergeStore = pendingMergeStore
        saveAccount = SaveAccountStore(
            model: SaveAccountModel(auth: auth, merges: LiveAccountMerge(stack: stack), store: pendingMergeStore, clock: clock),
            auth: auth
        )
        travelTimes = DeviceTravelTimes()
        leaveReminders = LocalLeaveReminders()
        let receipts = PushReceipts(sender: LivePushAck(stack: stack))
        self.receipts = receipts
        push.receipts = receipts
        PushBridge.shared.onDelivered = { items in receipts.received(items) }
        PushBridge.shared.onToken = { token in
            Task { @MainActor in await DeviceRegistrar.register(token: token, client: stack.client) }
        }
        if let client = stack.client {
            // Signing out or into another account changes the user. Register this phone for the new one,
            // as Android does when its session's user id changes. bootstrap() handles the launch.
            let push = push
            let pro = pro
            let p3 = p3
            Task { [weak self] in
                var lastUser = client.auth.currentSession?.user.id
                for await (_, session) in client.auth.authStateChanges {
                    guard let user = session?.user.id else { lastUser = nil; continue }
                    guard user != lastUser else { continue }
                    lastUser = user
                    if let token = await push.currentToken() {
                        await DeviceRegistrar.register(token: token, client: client)
                    }
                    // P3: crew mode and the family's Pro belong to the new user (read before Pro is resolved).
                    await p3.refresh()
                    // RevenueCat follows the Supabase user (contract: logIn(userId) after every sign-in).
                    await pro.identifyAndReload()
                    // Air Time and the avatar's name belong to the new user.
                    await self?.userChanged()
                }
            }
        }
        PushBridge.shared.onData = { data in
            Task { @MainActor in await self.handlePush(data) }
        }
        PushBridge.shared.onFlight = { [weak self] id in
            self?.openedFromLink = true
            self?.openFlight(id)
        }
        PushBridge.shared.onCheckin = { [weak self] url, flightId in
            self?.openedFromLink = true
            if let flightId { self?.openFlight(flightId) }
            UIApplication.shared.open(url)
        }
        #if canImport(RevenueCat)
        if let revenueCat = billing as? RevenueCatBilling {
            let pro = pro
            revenueCat.onChange = { Task { await pro.reload() } }
        }
        #endif
        PushBridge.shared.onGmailSuggestion = { [weak self] id, dismiss in
            if !dismiss { self?.openedFromLink = true }
            self?.openGmailSuggestion(id, dismiss: dismiss)
        }
        auth.onUserDataWiped = { [weak self] in
            await self?.clearGmail()
            self?.widgets.clear()
            self?.p3.clear()
            // Calendar import v2 section 6.1: the auto-pickup store belongs to the previous user.
            self?.calendarImport.clear()
            // Air Time numbers and the avatar belong to the previous user too.
            self?.airTimeStore.reset()
            self?.displayName = nil
        }
        // The save flow switched this phone to a saved account, or brought a guest's flights into it.
        saveAccount.model.afterSwitch = { [weak self] in await self?.refreshAfterAccountChange() }
        saveAccount.model.afterMerge = { [weak self] summary in await self?.refreshAfterMerge(summary) }
        // Account deletion: after the wipe above, the rest of the local reset and back to My flights.
        deletionGateway.onLocalReset = { [weak self] in await self?.finishAccountDeletion() }
        // Screens observe the shell; crew mode and the family's Pro live in `p3`.
        p3Changes = p3.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        p4Changes = p4.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        calendarChanges = calendarImport.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // P3 B12: turning crew mode on cancels pending when-to-leave reminders at once; turning it off re-plans them.
        crewModeChanges = p3.$crewMode.removeDuplicates().dropFirst().sink { [weak self] _ in
            Task { @MainActor in await self?.resyncLeaveReminders() }
        }
        // The widget reads the App Group snapshot the app rewrites after every sync (P3 A4).
        flights.onCacheChanged = { [weak self] in await self?.publishWidgets() }
    }

    /// One scanner per run (Gmail screen, app-open check, BGTask). It keeps no state between scans.
    func gmailScanner() -> GmailScanner {
        let clock = clock
        return GmailScanner(
            api: gmailAPI, tokens: gmailAuth, store: gmailStore, settings: settings, tracked: flights, pdf: extractor,
            now: { Int64(clock.now().timeIntervalSince1970 * 1000) },
            today: { clock.today(tz: TimeZone.current.identifier) }
        )
    }

    /// Airbourne sign-out or a user switch ends here (Settings' "Disconnect Gmail" uses GmailImportModel.disconnect()).
    /// Wipes everything Gmail-derived at once, then revokes in an unstructured Task so the cache wipe that follows
    /// this hook does not wait on Google. The revoke runs only while GoogleSignIn still holds the captured account.
    func clearGmail() async {
        let email = await settings.gmailAccountEmail()
        await clearGmailLocal()
        if let email {
            let gmailAuth = gmailAuth
            Task { await gmailAuth.disconnect(storedEmail: email) }
        }
    }

    /// The local part of the wipe, no network: account, suggestions, seen ids, Gmail settings, the BGTask and
    /// Gmail notifications. Also run at launch by a build with the release switch off.
    func clearGmailLocal() async {
        GmailBackground.cancel()
        // Before the store is wiped, so a scan still running fails its account check and writes nothing.
        await settings.setGmailAccountEmail(nil)
        await gmailStore.clear()
        settings.clearGmail()
        // Last, so it also removes what a scan that passed its account check posted meanwhile.
        await GmailNotifications.cancelAll()
        gmailRevision += 1
    }

    func bootstrap() async {
        // A build with Gmail import switched off forgets what a build with it on left (e.g. TestFlight over Debug).
        if GmailNotice.leftoversNeedWipe(importEnabled: AppConfig.isGmailImportEnabled, accountEmail: await settings.gmailAccountEmail()) {
            await clearGmailLocal()
        }
        _ = await auth.ensureSignedIn()
        session = await auth.session()
        await saveAccount.refreshAccount()
        // The avatar shows the cached name at once; the refresh below corrects it.
        await reloadDisplayName()
        push.start()
        if let token = await push.currentToken() {
            await DeviceRegistrar.register(token: token, client: stack.client)
        }
        if session != .notConfigured {
            _ = await flights.refresh()
            _ = await profiles.refresh()
            await reloadDisplayName()
            await p3.refresh()
        }
        await pro.identifyAndReload()
        await FlightLiveActivities.resume(client: stack.client, push: push, flights: flights)
        if let shared = ShareInbox.consume() {
            // A launch from the share sheet, like a link: the first-run tour waits for the next plain launch.
            openedFromLink = true
            self.shared.offer(shared)
            showFlights()
            path.append(Route.importTicket)
        }
    }

    // MARK: tabs

    /// The tab bar asked for `next`. Tapping the tab on screen pops its stack to the root.
    func selectTab(_ next: AppTab) {
        if next == .search && Self.searchPushesAddFlight {
            if tab == .search { tab = .flights }
            path.append(Route.add(AddFlightPrefill()))
            return
        }
        if next == tab {
            if !path.isEmpty { path = NavigationPath() }
            return
        }
        tab = next
    }

    /// "Back to my flights": the My flights tab at its root.
    func showFlights() {
        leaveSearchTab()
        if tab != .flights { tab = .flights }
        if !flightsPath.isEmpty { flightsPath = NavigationPath() }
    }

    /// "See my Air Time": the Air Time tab at its root.
    func openAirTime() {
        // Flights were probably just added (calendar import): the kept numbers are out of date.
        airTimeStore.invalidate()
        leaveSearchTab()
        if tab != .airTime { tab = .airTime }
        if !airTimePath.isEmpty { airTimePath = NavigationPath() }
    }

    /// "Manage friends": the Friends tab at its root (invites, codes, the friends list, Compare Air Time).
    func showFriends() {
        leaveSearchTab()
        if tab != .friends { tab = .friends }
        if !friendsPath.isEmpty { friendsPath = NavigationPath() }
    }

    /// Leaving the Search tab clears its stack and starts a fresh Add flight for next time.
    private func leaveSearchTab() {
        guard tab == .search else { return }
        searchPath = NavigationPath()
        searchSession += 1
        tab = .flights
    }

    /// Another account signed in: drop what belonged to the previous one and read the new profile.
    func userChanged() async {
        airTimeStore.reset()
        _ = await profiles.refresh()
        await reloadDisplayName()
        await saveAccount.refreshAccount()
    }

    /// The save flow signed this phone in to a saved account (its local data was wiped): read the new user's flights
    /// and profile. Device registration, RevenueCat and Air Time follow from the auth listener above.
    func refreshAfterAccountChange() async {
        session = await auth.session()
        _ = await flights.refresh()
        _ = await profiles.refresh()
        await reloadDisplayName()
        await publishWidgets()
        await saveAccount.refreshAccount()
    }

    /// A guest was merged into this account (A.3.6): the moved flights, the plan and Air Time are new. When the guest
    /// had store purchases, RevenueCat is asked to sync them to this user (no prompt).
    func refreshAfterMerge(_ summary: MergeSummary) async {
        if summary.restorePurchases {
            // The auth listener logs RevenueCat in to the new user on its own task; a silent merge can get here first,
            // and a sync before that would only send the purchases back to the guest. identify is a no-op when done.
            await pro.identifyAndReload()
            await billing.syncPurchases()
        }
        airTimeStore.invalidate()
        await refreshAfterAccountChange()
        await p3.refresh()
        await pro.identifyAndReload()
    }

    /// Reads the display name from the cached profile (after a profile refresh or a save).
    func reloadDisplayName() async {
        let name = await profiles.profile()?.displayName.map { cleanDisplayName($0) }
        displayName = name?.isEmpty == false ? name : nil
    }

    func open(_ url: URL) {
        openedFromLink = true
        // A TripIt answer for the Imports page that is on screen (on whichever tab) is read there: stay on it.
        if parseTripItCallback(url) != nil && p4.settingsVisible {
            p4.pendingTripItCallback = url
            return
        }
        // Every other link opens on the My flights tab, on top of whatever is there.
        leaveSearchTab()
        tab = .flights
        // airbourne://friend?code=ABCDEFGH from an invite (P2 wave 2 section 1).
        if url.host?.lowercased() == "friend" {
            path.append(Route.acceptInvite(inviteCode(fromURL: url)))
            return
        }
        // airbourne://family?code=ABCDEFGH from a family invite (P3 B13).
        if url.host?.lowercased() == "family" {
            path.append(Route.family(familyInviteCode(fromURL: url)))
            return
        }
        // airbourne://tripit/callback?code=... (or /connected, /failed?error=...) when a browser handed TripIt's
        // redirect to the app (P4 section 2); ASWebAuthenticationSession normally catches it itself. Settings holds
        // the TripIt row, whose model finishes a code with tripit-complete as the signed-in user.
        if parseTripItCallback(url) != nil {
            p4.pendingTripItCallback = url
            // The TripIt rows live in Settings → Imports & calendar.
            path.append(Route.settings)
            path.append(SettingsPage.imports)
            return
        }
        // airbourne://gift?code=ABCD-EFGH-JKMN from a gift message (P4 section 3).
        if url.host?.lowercased() == "gift" {
            path.append(Route.redeemGift(giftCode(fromURL: url)))
            return
        }
        if url.host == "import" || url.path == "/import" {
            if let shared = ShareInbox.consume() { self.shared.offer(shared) }
            path.append(Route.importTicket)
            return
        }
        if let request = resolveLaunch(url: url, flightId: nil, shared: nil), case .openFlight(let id) = request {
            openFlight(id)
        }
    }

    /// Opens a flight's detail. `zoomFrom` names the card it zooms out of (`flightZoomSource`); nil is a plain push.
    func openFlight(_ id: String, zoomFrom sourceID: String? = nil) {
        // From the Search tab (a flight was just tracked or opened from Add flight) the detail opens on My flights.
        // From any other tab it pushes where it was opened: a friend's flight stays on Friends, a log row on Air Time.
        leaveSearchTab()
        path.append(sourceID.map { Route.detailFromCard(id, sourceID: $0) } ?? Route.detail(id))
        Task { _ = await flights.applyServerSync(flightId: id, compactFlightJSON: nil) }
    }

    /// Track (or a tap on the body) opens Add flight pre-filled; the suggestion stays pending until Add flight
    /// tracks it. Not now marks it dismissed without opening the app.
    func openGmailSuggestion(_ id: String, dismiss: Bool) {
        GmailNotifications.cancel([id])
        // Not now runs with the app in the background: keep it alive until the dismissal is saved.
        let background = UIApplication.shared.beginBackgroundTask()
        Task {
            defer { UIApplication.shared.endBackgroundTask(background) }
            if dismiss {
                await gmailStore.setStatus([id], .dismissed)
                gmailRevision += 1
                return
            }
            guard let prefill = GmailNotice.trackPrefill(await gmailStore.get(id)) else { return }
            leaveSearchTab()
            tab = .flights
            path.append(Route.add(prefill))
        }
    }

    func handlePush(_ data: [String: String]) async {
        await push.handle(data: data)
        await FlightLiveActivities.endFinished(flights: flights)
        session = await auth.session()
        await resyncLeaveReminders()
    }

    /// Rewrites the widget snapshot from the cached, tracked flights (P3 A4).
    func publishWidgets() async {
        let tracked = await flights.trackedFlights()
        widgets.publish(flights: tracked.map(\.flight), now: clock.now())
        // P3 B9: the Apple Watch gets the same flights.
        p3.watch.publish(flights: tracked.map(\.flight), now: clock.now())
        // P4 4a: download the terminal maps of upcoming flights ahead of time (Pro, Wi-Fi preferred).
        p4.prefetchTerminalMaps(tracked, isPro: pro.state.isPro, now: clock.now())
    }

    /// Re-plans pending "time to leave" reminders from the cache (P2 wave 2 section 5).
    func resyncLeaveReminders() async {
        // P3 B12: crew mode mutes when-to-leave.
        if p3.crewMode {
            await cancelAllLeaveReminders()
            return
        }
        await leaveReminders.resync(flights: flights, travel: travelTimes, pro: await pro.service.proState())
    }

    /// After a purchase or restore the profile changed; screens read the new state from `pro`.
    func proChanged() async {
        await pro.reload()
    }
}

enum Route: Hashable {
    case add(AddFlightPrefill)
    case detail(String)
    /// The detail opened from a card in the flight list: it zooms out of that card (`sourceID`).
    case detailFromCard(String, sourceID: String)
    case settings
    case importTicket
    case scanBoardingPass
    case gmailImport
    case paywall
    case passport
    case friends
    /// The accept screen, with the code from an invite link when there is one.
    case acceptInvite(String?)
    case forwarding
    /// P3 B4: the connection assistant.
    case connections
    /// P3 B7: delay trends at one airport (IATA).
    case airportTrends(String)
    /// Calendar import v2 ("Find my flights"): flights found in the device calendar.
    case calendarImport
    /// P3 B10: "You vs {friend}" (friend id, name from the friends list).
    case friendCompare(String, String?)
    /// P3 B13: family sharing, with the code from an invite link when there is one.
    case family(String?)
    /// P4 section 1: ground radar at an airport, planes near me, or planes near a flight.
    case radar(RadarTarget)
    /// P4 section 4: an airport's terminal map, with the gate / belt / terminal to highlight.
    case terminalMap(TerminalMapRequest)
    /// P4 section 3: "Redeem a gift code", with the code from a gift link when there is one.
    case redeemGift(String?)
    case myGifts
    /// P4 section 3: the paywall on its Gift Pro tab.
    case giftPro
    // Air Time (docs/AIR_TIME_SPEC.md): pushed from the Air Time tab and the profile menu.
    case flightLog
    case routeMap
    case delayReport
    case editProfile
    /// Launch core B.5: Settings → Account & plan → Delete account.
    case deleteAccount
}

struct RootView: View {
    @ObservedObject var shell: AppShell
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
    /// Shared by the flight cards and the detail screen for the zoom push.
    @Namespace private var flightZoom

    private var saveSheetShown: Binding<Bool> {
        Binding(get: { shell.saveAccount.sheetShown }, set: { shell.saveAccount.sheetShown = $0 })
    }

    /// The tab bar's selection goes through the shell, so a tap on the tab on screen pops its stack to the root.
    private var selection: Binding<AppTab> {
        Binding(get: { shell.tab }, set: { shell.selectTab($0) })
    }

    var body: some View {
        // The system draws the floating bar and the separate round search button (docs/AIR_TIME_SPEC.md 1.2).
        TabView(selection: selection) {
            Tab(String(localized: "My flights"), systemImage: "airplane.departure", value: AppTab.flights) {
                NavigationStack(path: $shell.flightsPath) {
                    FlightsScreen(shell: shell)
                        .appDestinations(shell: shell, flightZoom: flightZoom)
                }
            }
            Tab(String(localized: "Friends"), systemImage: "person.2", value: AppTab.friends) {
                NavigationStack(path: $shell.friendsPath) {
                    FriendsScreen(shell: shell, isTabRoot: true)
                        .appDestinations(shell: shell, flightZoom: flightZoom)
                }
            }
            Tab(String(localized: "Air Time"), systemImage: "globe", value: AppTab.airTime) {
                NavigationStack(path: $shell.airTimePath) {
                    AirTimeScreen(shell: shell)
                        .appDestinations(shell: shell, flightZoom: flightZoom)
                }
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $shell.searchPath) {
                    AddFlightScreen(shell: shell, prefill: AddFlightPrefill())
                        .id(shell.searchSession)
                        .appDestinations(shell: shell, flightZoom: flightZoom)
                }
            }
        }
        .environment(\.flightZoomNamespace, flightZoom)
        // Launch core B.5: said once after the account was deleted and this phone was reset.
        .overlay(alignment: .top) {
            if shell.accountDeletedNotice {
                AccountDeletedToast { shell.accountDeletedNotice = false }
            } else if let toast = shell.saveAccount.toast {
                SaveAccountToast(text: toast) { shell.saveAccount.toast = nil }
            }
        }
        // "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.3.7): opened by the card on My flights, and by the merge
        // offer when the flow started in Settings.
        .sheet(isPresented: saveSheetShown) {
            SaveAccountSheet(store: shell.saveAccount)
        }
        .tint(FlyColor.primary)
        .preferredColorScheme(appearance.colorScheme)
        .task { await shell.bootstrap() }
    }
}
