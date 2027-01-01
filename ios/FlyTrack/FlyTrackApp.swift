import AuthenticationServices
import CryptoKit
import GoogleSignIn
import Combine
import EventKit
import FlyTrackCore
import Network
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
        appearance.largeTitleTextAttributes = [.foregroundColor: ink, .font: UIFont(name: "Inter-Bold", size: 34) ?? UIFont.preferredFont(forTextStyle: .largeTitle)]
        appearance.titleTextAttributes = [.foregroundColor: ink, .font: UIFont(name: "Inter-SemiBold", size: 17) ?? UIFont.preferredFont(forTextStyle: .headline)]
    }

    var body: some Scene {
        WindowGroup {
            RootView(shell: shell)
                .font(FlyFont.text(.body))
                .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)
                    .debounce(for: .seconds(2), scheduler: RunLoop.main)) { _ in
                    guard shell.hasAccount else { return }
                    shell.calendarImport.calendarChanged(active: scenePhase == .active)
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await shell.observeFlightConnection()
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(300)) } catch { return }
                        if shell.hasAccount { await CalendarAutoPickup.appOpened(shell: shell) }
                    }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(120)) } catch { return }
                        await FlightLiveActivities.advanceMarkers()
                    }
                }
                .onOpenURL { url in
                    if !GIDSignIn.sharedInstance.handle(url) { shell.open(url) }
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background { shell.historySuspended() }
            guard phase == .active else { return }
            shell.widgets.refreshBrandingIfNeeded()
            guard shell.hasAccount else { return }
            Task { await GmailBackground.appOpened(shell: shell) }
            // Delivery receipts for alerts that arrived while the app was in the background (P2 contract section 3).
            Task { await shell.receipts.sweepDelivered() }
            // A delay heard while the app was away moves the "time to leave" reminder (P2 wave 2 section 5).
            Task { await shell.resyncLeaveReminders(); await shell.refreshFlightActivities() }
            // Calendar import v2 section 6: a quiet calendar re-scan when due (only with access).
            shell.calendarImport.calendarChanged(active: true)
            Task { await shell.refreshFamilyPickupsIfNeeded() }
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
        Task { await AirportCab.clear() } // Retire reminders created before the upgrade.
        if let shell { ImportRefresh.register(shell) }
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
            if let channel = data["calendar_channel"] {
                let scanned = await self.shell?.calendarImport.receiveCalendarChange(channel)
                completionHandler(scanned == true ? .newData : .noData)
                return
            }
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
    let startedAt = Date()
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
    var hidesUpsells: Bool { !billing.isAvailable || p3.crewMode }
    let passBackend: Wave2Backend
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
    let pickupReminders = FamilyPickupReminders()
    let friends: LiveFriends
    let forwarding: LiveForwarding
    // Launch core (docs/LAUNCH_CORE_SPEC.md): the "live updates are slower / paused" notice and account deletion.
    let providerStatus: ProviderStatusStore
    let accountDeletionGateway: LiveAccountDeletion
    let accountDeletion: AccountDeletionService
    let calendarFeed: LiveCalendarFeed
    let forecast: LiveForecast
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

    @Published var session: SessionState = .loading {
        didSet {
            if session != oldValue {
                flights.firstAlerts.invalidate()
                flights.invalidateProof()
                discardSupersededHistorySearch()
            }
        }
    }
    @Published private(set) var historyOnline = false
    /// The selected tab (docs/AIR_TIME_SPEC.md 1.2). Each tab has its own navigation stack.
    @Published var tab: AppTab = .flights
    @Published var flightsPath = NavigationPath()
    @Published var sharedFlightLink: SharedFlightLink?
    @Published var friendsPath = NavigationPath()
    @Published var airTimePath = NavigationPath()
    /// The stack of the Search button's Add flight screen.
    @Published var searchPath = NavigationPath()
    /// Bumped when the Search tab is left after a flight was opened, so the next Search starts with a fresh Add flight.
    @Published var searchSession = 0
    @Published private(set) var historyRevision = 0
    @Published var searchHasDraft = false
    private(set) var historySearch: HistorySearchContext?

    func openHistorySearch(_ offer: HistoryShortcut) {
        guard historyOnline, flights.reconciliation.proof == offer.proof,
              tab == .flights, flightsPath.isEmpty, searchPath.isEmpty,
              !searchHasDraft, offer.owner == pickupOwner, hasAccount else { return }
        searchHasDraft = false
        searchSession += 1
        historySearch = HistorySearchContext(offer: offer, generation: searchSession)
        selectTab(.search)
    }

    func discardSupersededHistorySearch(force: Bool = false) {
        guard let historySearch, force || !historySearch.matches(session: session, verifiedOwner: pickupOwner,
                                                        generation: searchSession) else { return }
        self.historySearch = nil
        searchHasDraft = false
        searchSession += 1
        if !searchPath.isEmpty { searchPath = NavigationPath() }
        if tab == .search { tab = .flights }
    }
    /// The profile's display name, for the avatar on every tab. Nil when none is set.
    @Published var storedName: String?
    @Published private(set) var suggestedName: String?
    var displayName: String? { storedName ?? suggestedName }
    private var appleName: (owner: UUID, name: String)?
    @Published var needsProfileName = false

    func didSaveName(_ name: String?) {
        storedName = name
        suggestedName = nil
        needsProfileName = false
    }

    func rememberAppleName(_ components: PersonNameComponents, subject: String) {
        guard let user = stack.client?.auth.currentSession?.user, !user.isAnonymous,
              user.identities?.contains(where: { $0.provider == "apple" && $0.id == subject }) == true else { return }
        appleName = (user.id, components.formatted())
    }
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
        #if FLIGHTNUDGE_FREE_LAUNCH
        let billing: BillingGateway = UnavailableBilling()
        #else
        let billing: BillingGateway = StoreKitBilling(stack: stack)
        #endif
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
        passBackend = wave2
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
        calendarImport = CalendarImportCenter(calendar: p3.calendar, airports: p3.airports, flights: flights, backend: wave2, clock: clock, client: stack.client, push: push)
        let pendingMergeStore = UserDefaultsPendingMergeStore()
        self.pendingMergeStore = pendingMergeStore
        saveAccount = SaveAccountStore(
            model: SaveAccountModel(auth: auth, merges: LiveAccountMerge(stack: stack), store: pendingMergeStore, clock: clock),
            auth: auth
        )
        leaveReminders = LocalLeaveReminders(
            isMuted: { [weak p3] in p3?.crewMode ?? true },
            activeTracking: { [weak stack] id in
                guard let stack, let session = stack.client?.auth.currentSession,
                      !session.user.isAnonymous else { return nil }
                return LeaveReminderContract.activeTracking(
                    id: id, owner: session.user.id.uuidString,
                    rows: LocalCache.trackingRows(in: stack.context)
                )
            }
        )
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
            // Observe identity transitions without waiting behind receipt or profile work.
            let initialOwner = client.auth.currentSession?.user.id
            Task { [weak self] in
                var previous = initialOwner
                for await (_, current) in client.auth.authStateChanges {
                    guard let self else { break }
                    if current?.user.id != previous {
                        previous = current?.user.id
                        self.flights.firstAlerts.invalidate()
                        self.flights.invalidateProof()
                        self.discardSupersededHistorySearch(force: true)
                    }
                }
            }
            let push = push
            let pro = pro
            let p3 = p3
            Task { [weak self] in
                var lastUser = client.auth.currentSession?.user.id
                for await (_, session) in client.auth.authStateChanges {
                    self?.pickupReminders.retain(owner: self?.pickupOwner)
                    guard let user = session?.user.id else {
                        if client.auth.currentSession == nil {
                            self?.session = .signedOut
                            await self?.clearLeavePlans()
                        }
                        lastUser = nil
                        continue
                    }
                    guard user != lastUser else { continue }
                    if lastUser != nil { await self?.clearLeavePlans() }
                    lastUser = user
                    if let token = await push.currentToken() {
                        await DeviceRegistrar.register(token: token, client: client)
                    }
                    // P3: crew mode and the family's Pro belong to the new user (read before Pro is resolved).
                    await p3.refresh()
                    // Reconcile only purchases belonging to this account.
                    await pro.identifyAndReload()
                    // Air Time and the avatar's name belong to the new user.
                    await self?.userChanged()
                }
            }
        }
        friends.onSharedFlights = { [weak self] owner, shared in
            guard let self, self.pickupOwner == owner else { return }
            self.pickupReminders.reconcile(owner: owner, flights: shared)
        }
        PushBridge.shared.onPickup = { [weak self] key in
            guard let self, self.pickupOwner == key.owner else { return }
            self.openedFromLink = true
            self.showFriends()
            self.friendsPath.append(Route.familyPickup(key))
        }
        PushBridge.shared.onData = { data in
            Task { @MainActor in await self.handlePush(data) }
        }
        PushBridge.shared.onFamilyFlights = { [weak self] in self?.showFriends() }
        PushBridge.shared.onFlight = { [weak self] id in
            self?.openedFromLink = true
            self?.openFlight(id)
        }
        PushBridge.shared.onCheckin = { [weak self] url, flightId in
            guard let self else { return }
            self.openedFromLink = true
            guard let flightId else { UIApplication.shared.open(url); return }
            self.openFlight(flightId)
            // Tapping an old reminder after closing or a retime opens only the flight.
            let flights = self.flights, rules = self.checkinRules
            Task { @MainActor in
                if let flight = await flights.trackedFlight(flightId: flightId)?.flight {
                    if flight.hasDeparted || flight.status == .cancelled || flight.status == .diverted { return }
                    if flight.phase == .boarding { return }
                    if let departure = flight.checkinBaseDeparture, Date() >= departure { return }
                    let rule = await rules.rule(carrier: flight.carrierIata)
                    if let window = checkinWindow(rule: rule, flight: flight, now: Date()), !window.isOpen { return }
                }
                await UIApplication.shared.open(url)
            }
        }
        (billing as? StoreKitBilling)?.onChange = { [weak pro, weak profiles] in
            _ = await profiles?.refresh()
            await pro?.reload()
        }
        PushBridge.shared.onGmailSuggestion = { [weak self] id, dismiss in
            if !dismiss { self?.openedFromLink = true }
            self?.openGmailSuggestion(id, dismiss: dismiss)
        }
        GoogleSession.shared.connectedScopes = { [weak self] in
            guard let self else { return [] }
            return (await settings.gmailAccountEmail() != nil ? [gmailScope] : [])
                + (calendarImport.googleEmail != nil ? [googleCalendarScope] : [])
        }
        auth.onUserDataWiped = { [weak self] in
            await self?.clearLeavePlans()
            self?.pickupReminders.retain(owner: nil)
            await AirportCab.clear()
            await self?.clearGmail()
            try? FileManager.default.removeItem(at: OfflinePassStorage.root)
            self?.widgets.clear()
            self?.p3.clear()
            // Calendar import v2 section 6.1: the auto-pickup store belongs to the previous user.
            self?.calendarImport.clear()
            // Air Time numbers and the avatar belong to the previous user too.
            self?.airTimeStore.reset()
            self?.storedName = nil
            self?.suggestedName = nil
            self?.appleName = nil
            self?.needsProfileName = false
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
        flights.onProofChange = { [weak self] in self?.historyRevision += 1 }
        flights.onCacheChanged = { [weak self] in
            guard let self else { return }
            historyRevision += 1
            await resyncLeaveReminders()
            await publishWidgets()
            await refreshFlightActivities()
        }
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

    /// FlightNudge sign-out or a user switch ends here (Settings' "Disconnect Gmail" uses GmailImportModel.disconnect()).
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

    var pickupOwner: String? {
        guard let user = stack.client?.auth.currentSession?.user, !user.isAnonymous else { return nil }
        return user.id.uuidString.lowercased()
    }

    func refreshFamilyPickupsIfNeeded() async {
        guard let owner = pickupOwner, pickupReminders.plans.keys.contains(where: { $0.owner == owner }) else { return }
        _ = await friends.friendsFlights()
    }

    var hasAccount: Bool {
        if case .signedIn(_, false, _) = session { return true }
        return false
    }

    func bootstrap() async {
        // A build with Gmail import switched off forgets what a build with it on left (e.g. TestFlight over Debug).
        if GmailNotice.leftoversNeedWipe(importEnabled: AppConfig.isGmailImportEnabled, accountEmail: await settings.gmailAccountEmail()) {
            await clearGmailLocal()
        }
        // The same for Google Calendar (e.g. a build without the switch over an owner test build).
        if !AppConfig.isGoogleCalendarEnabled { Task { await calendarImport.disconnectGoogle() } }
        _ = await auth.ensureSignedIn()
        session = await auth.session()
        await saveAccount.refreshAccount()
        guard hasAccount else { return }
        Task { await refreshFamilyPickupsIfNeeded() }
        // The avatar shows the cached name at once; the refresh below corrects it.
        await reloadDisplayName()
        push.start()
        if let token = await push.currentToken() {
            await DeviceRegistrar.register(token: token, client: stack.client)
        }
        if session != .notConfigured {
            _ = await flights.refresh()
            // The calendar check of a cold launch. After the refresh, or after a sign-in flights already tracked
            // would look new.
            calendarImport.calendarChanged(active: true)
            let refreshed = await profiles.refresh()
            await reloadDisplayName()
            if refreshed == .success, let owner = currentUserId {
                needsProfileName = profiles.generatedNameOwner == owner && storedName == nil && hasAccount
            }
            await p3.refresh()
        }
        await pro.identifyAndReload()
        await resyncLeaveReminders()
        await FlightLiveActivities.resume(client: stack.client, push: push, flights: flights)
        await refreshFlightActivities()
        if let shared = ShareInbox.consume() {
            // A launch from the share sheet, like a link: the first-run tour waits for the next plain launch.
            openedFromLink = true
            self.shared.offer(shared)
            showFlights()
            path.append(Route.importTicket)
        }
    }

    /// Resume also covers reconnections that happened while iOS had suspended the app.
    func historySuspended() {
        flights.firstAlerts.invalidate()
        historyOnline = false
        flights.invalidateProof()
    }

    func observeFlightConnection() async {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        var connected = false
        for await path in monitor {
            guard !Task.isCancelled else { return }
            let wasConnected = connected
            connected = path.status == .satisfied
            historyOnline = connected
            if !connected { flights.invalidateProof() }
            guard connected, !wasConnected, case .signedIn(let owner, false, _) = session else { continue }
            let visible = FlightLiveActivities.visibleFlightIDs
            guard !visible.isEmpty else { continue }
            let tracked = await flights.trackedFlights()
            for row in tracked where visible.contains(row.flight.id) && row.tracking.userId == owner && row.tracking.archivedAt == nil {
                guard !Task.isCancelled, case .signedIn(owner, false, _) = session else { break }
                _ = await flights.applyServerSync(flightId: row.flight.id, compactFlightJSON: nil)
            }
        }
    }

    func refreshFlightActivities() async {
        guard hasAccount else { return }
        await FlightLiveActivities.endFinished(flights: flights)
        let tracked = await flights.trackedFlights()
        guard case .signedIn(let userID, false, _) = session, UIApplication.shared.applicationState == .active else { return }
        FlightLiveActivities.startNext(tracked.filter { $0.tracking.userId == userID }, client: stack.client, push: push, rules: checkinRules)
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

    /// "Manage flight sharing": the Friends tab at its root (invites, codes, the friends list, Compare Air Time).
    func showFriends() {
        leaveSearchTab()
        if tab != .friends { tab = .friends }
        if !friendsPath.isEmpty { friendsPath = NavigationPath() }
    }

    /// Leaving the Search tab clears its stack and starts a fresh Add flight for next time.
    private func leaveSearchTab() {
        guard tab == .search else { return }
        searchPath = NavigationPath()
        historySearch = nil
        searchHasDraft = false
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
    /// and profile. Device registration, billing and Air Time follow from the auth listener above.
    func refreshAfterAccountChange() async {
        flights.firstAlerts.invalidate()
        flights.invalidateProof()
        session = await auth.session()
        _ = await flights.refresh()
        _ = await profiles.refresh()
        await reloadDisplayName()
        await publishWidgets()
        await saveAccount.refreshAccount()
    }

    /// A guest was merged into this account (A.3.6): the moved flights, the plan and Air Time are new. When the guest
    /// had purchases, refresh the signed-in account without an App Store prompt.
    func refreshAfterMerge(_ summary: MergeSummary) async {
        if summary.restorePurchases {
            // Explicitly bind the new user before silent reconciliation.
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
        let owner = stack.client?.auth.currentSession?.user.id
        let profile = await profiles.profile()
        guard let user = stack.client?.auth.currentSession?.user, user.id == owner else { return }
        let name = profile.flatMap { UUID(uuidString: $0.id) == owner ? $0.displayName : nil }.map(cleanDisplayName)
        storedName = name?.isEmpty == false ? name : nil
        suggestedName = nil
        guard storedName == nil, !user.isAnonymous else { return }
        let google = user.identities?.first { $0.provider == "google" }?.identityData
        let metadata = user.userMetadata
        suggestedName = suggestedProfileName([
            appleName?.owner == owner ? appleName?.name : nil,
            metadata["full_name"]?.stringValue, metadata["name"]?.stringValue,
            google?["full_name"]?.stringValue, google?["name"]?.stringValue,
            metadata["given_name"]?.stringValue, google?["given_name"]?.stringValue
        ])
    }

    func open(_ url: URL) {
        openedFromLink = true
        if let link = SharedFlightLink(url) {
            sharedFlightLink = link
            return
        }
        // A TripIt answer for the Imports page that is on screen (on whichever tab) is read there: stay on it.
        if parseTripItCallback(url) != nil && p4.settingsVisible {
            p4.pendingTripItCallback = url
            return
        }
        // Every other link opens on the My flights tab, on top of whatever is there.
        leaveSearchTab()
        tab = .flights
        // flightnudge://friend?code=ABCDEFGH from an invite (P2 wave 2 section 1).
        if url.host?.lowercased() == "friend" {
            showFriends()
            path.append(Route.acceptInvite(inviteCode(fromURL: url)))
            return
        }
        // flightnudge://family?code=ABCDEFGH from a family invite (P3 B13).
        if url.host?.lowercased() == "family" {
            path.append(Route.family(familyInviteCode(fromURL: url)))
            return
        }
        // flightnudge://tripit/callback?code=... (or /connected, /failed?error=...) when a browser handed TripIt's
        // redirect to the app (P4 section 2); ASWebAuthenticationSession normally catches it itself. Settings holds
        // the TripIt row, whose model finishes a code with tripit-complete as the signed-in user.
        if parseTripItCallback(url) != nil {
            p4.pendingTripItCallback = url
            // The TripIt rows live in Settings → Imports & calendar.
            path.append(Route.settings)
            path.append(SettingsPage.imports)
            return
        }
        // flightnudge://gift?code=ABCD-EFGH-JKMN from a gift message (P4 section 3).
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
    func openFlight(_ id: String, zoomFrom sourceID: String? = nil, firstManual: UUID? = nil) {
        // From the Search tab (a flight was just tracked or opened from Add flight) the detail opens on My flights.
        // From any other tab it pushes where it was opened: a friend's flight stays on Friends, a log row on Air Time.
        leaveSearchTab()
        if let firstManual, let item = flights.firstAlerts.receipt, item.token == firstManual,
           item.flight == id, item.owner == pickupOwner, tab == .flights {
            path.append(Route.savedDetail(item))
        } else {
            path.append(sourceID.map { Route.detailFromCard(id, sourceID: $0) } ?? Route.detail(id))
        }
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
        if isFriendAlert(data) {
            await refreshFamilyPickupsIfNeeded()
            return
        }
        await push.handle(data: data)
        await FlightLiveActivities.endFinished(flights: flights)
        session = await auth.session()
        await resyncLeaveReminders()
        await refreshFamilyPickupsIfNeeded()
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

    private func clearLeavePlans() async {
        leaveReminders.drives.clear()
        await cancelAllLeaveReminders()
    }

    /// Reconcile saved drive estimates even while crew mode mutes reminders.
    func resyncLeaveReminders() async {
        await leaveReminders.resync(flights: flights)
    }

    /// After a purchase or restore the profile changed; screens read the new state from `pro`.
    func proChanged() async {
        await pro.reload()
    }
}

enum Route: Hashable {
    case firstManual(UUID)
    case savedDetail(FirstSaveAlerts.Receipt)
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
    case familyPickup(FamilyPickupKey)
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
        Group {
            if shell.hasAccount {
                tabs
            } else if shell.session == .loading {
                ProgressView()
            } else {
                AccountLogin(shell: shell)
            }
        }
        .onChange(of: shell.session) { _, _ in shell.discardSupersededHistorySearch() }
        .sheet(isPresented: $shell.needsProfileName) {
            NavigationStack { EditProfileScreen(shell: shell) }
                .interactiveDismissDisabled()
        }
        .sheet(item: $shell.sharedFlightLink) { link in
            SharedFlightScreen(link: link).id(link.id)
        }
        .preferredColorScheme(appearance.colorScheme)
        .task { await shell.bootstrap() }
    }

    private var tabs: some View {
        // The system draws the floating bar and the separate round search button (docs/AIR_TIME_SPEC.md 1.2).
        TabView(selection: selection) {
            Tab(String(localized: "My flights"), systemImage: "airplane.departure", value: AppTab.flights) {
                NavigationStack(path: $shell.flightsPath) {
                    FlightsScreen(shell: shell)
                        .id(shell.pickupOwner)
                        .appDestinations(shell: shell, flightZoom: flightZoom)
                }
            }
            Tab(String(localized: "Family flights"), systemImage: "person.2", value: AppTab.friends) {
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
                    if let context = shell.historySearch,
                       !context.matches(session: shell.session, verifiedOwner: shell.pickupOwner, generation: shell.searchSession) {
                        ProgressView()
                    } else {
                        AddFlightScreen(shell: shell, prefill: AddFlightPrefill(), historySearch: shell.historySearch, rootGeneration: shell.searchSession)
                            .id(shell.searchSession)
                            .appDestinations(shell: shell, flightZoom: flightZoom)
                    }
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
    }
}

private struct AccountLogin: View {
    @Environment(\.authorizationController) private var authorizationController
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .headline) private var buttonHeight: CGFloat = 52
    @ObservedObject var shell: AppShell
    @State private var showPhone = false
    /// Phone sign-in is offered only while the project has it turned on (auth settings say so). Off, unknown or offline:
    /// hidden, so nobody reaches a sheet that can only say SMS is unavailable. Turning it on needs no app update.
    @State private var phoneAvailable = false
    @State private var busy = false
    @State private var notice: String?

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if verticalSizeClass != .compact {
                        Spacer(minLength: 12)
                        routeIllustration
                            .frame(height: min(255, viewport.size.height * 0.32))
                        Spacer(minLength: 24)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("FlightNudge")
                            .font(FlyFont.sans(42, weight: .bold, relativeTo: .largeTitle))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(FlyColor.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text("Sign in to see your flights and airport reminders.")
                            .font(FlyFont.text(.body))
                            .foregroundStyle(FlyColor.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 28)

                    if shell.session == .notConfigured {
                        message("Account sign-in is unavailable in this build.")
                    } else if let notice {
                        message(notice)
                    } else if busy {
                        ProgressView("Signing in…")
                            .font(FlyFont.text(.footnote))
                            .tint(FlyColor.primary)
                            .padding(.bottom, 12)
                    }
                    signInButtons
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 460, minHeight: viewport.size.height, alignment: .bottomLeading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(FlyColor.paper.ignoresSafeArea())
        .sheet(isPresented: $showPhone) {
            PhoneLogin(shell: shell)
        }
        .task {
            phoneAvailable = await shell.auth.phoneProviderEnabled() == true
        }
    }

    private func message(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle")
        }
        .font(FlyFont.text(.subheadline))
        .foregroundStyle(FlyColor.ink)
        .padding(.bottom, 12)
    }

    private var routeIllustration: some View {
        GeometryReader { bounds in
            let size = min(bounds.size.width, bounds.size.height)
            ZStack {
                Circle().strokeBorder(FlyColor.outlineVariant, lineWidth: 1)
                Circle().fill(FlyColor.highlight)
                    .padding(size * 0.065)
                Image(systemName: "globe.asia.australia.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(FlyColor.accentLine.opacity(0.62))
                    .padding(size * 0.09)
                Path { path in
                    path.move(to: CGPoint(x: size * 0.18, y: size * 0.72))
                    path.addQuadCurve(to: CGPoint(x: size * 0.78, y: size * 0.29),
                                      control: CGPoint(x: size * 0.40, y: size * 0.22))
                }
                .stroke(FlyColor.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 5]))
                Circle().fill(FlyColor.paper)
                    .overlay { Circle().strokeBorder(FlyColor.primary, lineWidth: 2) }
                    .frame(width: 10, height: 10)
                    .position(x: size * 0.18, y: size * 0.72)
                Image(systemName: "airplane")
                    .font(.system(size: size * 0.14, weight: .semibold))
                    .foregroundStyle(FlyColor.primary)
                    .rotationEffect(.degrees(10))
                    .position(x: size * 0.80, y: size * 0.29)
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private var signInButtons: some View {
        VStack(spacing: 10) {
            providerButton("Continue with Apple", mark: .apple) {
                Task { await signInWithApple() }
            }
            providerButton("Continue with Google", mark: .google) {
                Task { await signInWithGoogle() }
            }
            Text("Your Google name is used for Family flights unless you already have a display name. You can edit it in Profile.")
                .font(FlyFont.text(.footnote))
                .foregroundStyle(FlyColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            if phoneAvailable {
                providerButton("Continue with phone number", mark: .phone) {
                    notice = nil
                    showPhone = true
                }
            }
        }
        .disabled(busy || shell.session == .notConfigured)
    }

    private enum ProviderMark { case apple, google, phone }

    private func providerButton(_ title: LocalizedStringKey, mark: ProviderMark,
                                action: @escaping () -> Void) -> some View {
        let markSize = buttonHeight * 19 / 44
        return Button(action: action) {
            HStack(spacing: 14) {
                Group {
                    switch mark {
                    case .apple:
                        Image("AppleSignInMark").resizable().scaledToFit()
                            .frame(height: buttonHeight)
                    case .google:
                        Image("GoogleMark").renderingMode(.original).resizable().scaledToFit()
                            .frame(width: markSize, height: markSize)
                    case .phone:
                        Image(systemName: "phone.fill").resizable().scaledToFit()
                            .frame(width: markSize, height: markSize)
                    }
                }
                .frame(width: markSize + 3)
                .accessibilityHidden(true)
                Text(title)
                    .font(FlyFont.sans(20, weight: .medium, relativeTo: .headline))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: buttonHeight, alignment: .leading)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(AccountProviderStyle())
    }

    private func signInWithApple() async {
        guard !busy else { return }
        let challenge = start()
        defer { busy = false }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.email, .fullName]
        request.nonce = digest(challenge)
        do {
            let result = try await authorizationController.performRequest(request)
            guard case .appleID(let credential) = result, let bytes = credential.identityToken,
                  let token = String(data: bytes, encoding: .utf8) else {
                notice = "Apple could not verify this sign-in."
                return
            }
            let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            await submit(ProviderCredential(provider: .apple, idToken: token, nonce: challenge, authorizationCode: code))
            if let name = credential.fullName {
                shell.rememberAppleName(name, subject: credential.user)
                await shell.reloadDisplayName()
            }
        } catch {
            if (error as? ASAuthorizationError)?.code != .canceled {
                notice = "Apple sign-in is unavailable. Try again."
            }
        }
    }

    private func signInWithGoogle() async {
        guard !busy else { return }
        let challenge = start()
        defer { busy = false }
        switch await GoogleLinker.token(nonce: digest(challenge)) {
        case .success(let token):
            await submit(ProviderCredential(provider: .google, idToken: token.idToken, nonce: challenge,
                                            authorizationCode: nil, accessToken: token.accessToken))
        case .failure(let error):
            if error != .cancelled { notice = "Google sign-in is unavailable. Check your connection and try again." }
        }
    }

    private func start() -> String {
        let value = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        busy = true
        notice = nil
        return value
    }

    private func digest(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// docs/ACCOUNTS_RELEASE_SPEC.md A.3.3 through the shared save flow: a guest links the identity (same user, nothing
    /// moves). When the identity already has an account, the flow mints a merge ticket as the guest, switches to that
    /// account and then merges the guest's flights (silently when it had none, else the offer sheet opens over the
    /// tabs). A fresh install or a signed-out phone has no session at all (the app no longer starts anonymous users):
    /// then it simply signs in, and Apple's authorization code is still stored for revocation on deletion.
    private func submit(_ credential: ProviderCredential) async {
        busy = true
        defer { busy = false }
        let flow = shell.saveAccount
        var session = await shell.auth.session()
        if session == .signedOut || session == .loading {
            // An older install's guest whose access token expired reads as signed out: refresh the stored session
            // first, or the plain sign-in below would wipe that guest's flights with no merge.
            let refreshed = await shell.auth.ensureSignedIn()
            session = await shell.auth.session()
            if refreshed == .offline, session == .signedOut || session == .loading {
                notice = loginFailure(.offline)
                return
            }
        }
        guard case .signedIn(_, true, _) = session else {
            let result = await flow.model.signInWithoutGuest(credential)
            if result == .success { await shell.bootstrap() } else { notice = loginFailure(result) }
            return
        }
        guard flow.model.begin(credential.provider) else { return }
        await flow.model.credential(credential)
        if let message = flow.state.message, !isSuccessMessage(message) {
            notice = saveAccountText(message)
            flow.clearMessage()
        }
        // Linked, or switched to the saved account (a merge offer may now be waiting in the sheet over the tabs).
        if case .signedIn(_, false, _) = await shell.auth.session() { await shell.bootstrap() }
    }

    private func isSuccessMessage(_ message: SaveAccountMessage) -> Bool {
        switch message {
        case .saved, .merged, .mergeLater: true
        default: false
        }
    }

    private func loginFailure(_ result: AuthResult) -> String {
        switch result {
        case .offline: "Connect to the internet and try again."
        case .notConfigured: "Account sign-in is unavailable in this build."
        default: "FlightNudge could not complete sign-in. Please try again."
        }
    }
}

private struct AccountProviderStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
            .background(configuration.isPressed ? FlyColor.highlight : FlyColor.paperRaised, in: shape)
            .overlay { shape.strokeBorder(FlyColor.accentLine.opacity(0.48), lineWidth: 1) }
    }
}

private struct PhoneLogin: View {
    @ObservedObject var shell: AppShell
    @Environment(\.dismiss) private var dismiss
    @State private var number = Locale.current.region?.identifier == "IN" ? "+91 " : "+"
    @State private var code = ""
    @State private var challenge: LiveAuthRepository.PhoneChallenge?
    @State private var resendAfter = Date.distantPast
    @State private var providerEnabled: Bool?
    @State private var working = false
    @State private var checking = true
    @State private var notice: String?
    @State private var confirmSwitch = false
    @State private var useExistingAccount = false
    @FocusState private var focus: Field?
    private enum Field { case number, code }

    private var internationalNumber: String? {
        let compact = number.filter { !$0.isWhitespace && !"-()".contains($0) }
        let digits = compact.dropFirst()
        guard compact.first == "+", (7...15).contains(digits.count),
              digits.first != "0", digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return compact
    }

    private var validCode: Bool {
        (6...10).contains(code.count) && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(challenge == nil ? "Your phone number" : "Enter your code")
                        .font(FlyFont.text(.title, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if let challenge {
                        Text("Enter the SMS code sent to \(challenge.number).")
                            .foregroundStyle(FlyColor.muted)
                        TextField("Verification code", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($focus, equals: .code)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        Text("Include your country code. We’ll text you a verification code.")
                            .foregroundStyle(FlyColor.muted)
                        TextField("Phone number", text: $number)
                            .keyboardType(.phonePad)
                            .textContentType(.telephoneNumber)
                            .focused($focus, equals: .number)
                            .textFieldStyle(.roundedBorder)
                    }
                    if providerEnabled == false {
                        Text("SMS sign-in is currently unavailable. Use Apple or Google to continue.")
                            .foregroundStyle(FlyColor.muted)
                    } else if let notice {
                        Text(notice).foregroundStyle(FlyColor.cancelled)
                    }
                    Button {
                        if challenge == nil {
                            Task { await send() }
                        } else {
                            Task { await verify() }
                        }
                    } label: {
                        Group {
                            if working { ProgressView() }
                            else { Text(challenge == nil ? "Send code" : "Verify and continue") }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || checking || providerEnabled == false || (challenge == nil ? internationalNumber == nil : !validCode))

                    if challenge != nil {
                        Button("Change number") {
                            challenge = nil
                            useExistingAccount = false
                            code = ""
                            notice = nil
                            focus = .number
                        }
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let wait = max(0, Int(ceil(resendAfter.timeIntervalSince(context.date))))
                            Button(wait == 0 ? "Resend code" : "Resend in \(wait)s") {
                                Task { await send() }
                            }
                            .disabled(wait > 0 || working)
                        }
                    }
                }
                .disabled(working)
                .padding(24)
                .frame(maxWidth: 460, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(FlyColor.paper)
            .foregroundStyle(FlyColor.ink)
            .navigationTitle("Phone sign-in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .disabled(working)
                }
            }
        }
        .tint(FlyColor.primary)
        .interactiveDismissDisabled(working)
        .task {
            providerEnabled = await shell.auth.phoneProviderEnabled()
            checking = false
            if providerEnabled != false { focus = .number }
        }
        .confirmationDialog("Open your existing account?", isPresented: $confirmSwitch) {
            Button("Use existing account") { Task { await send(existing: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("After verification, you’ll be signed in to that account and can bring this phone’s flights along.")
        }
    }

    private func send(existing: Bool = false) async {
        guard !working, let phone = challenge?.number ?? internationalNumber else { return }
        working = true
        notice = nil
        defer { working = false }
        do {
            let switchAccount = existing || useExistingAccount
            challenge = try await shell.auth.sendPhoneCode(to: phone, useExistingAccount: switchAccount)
            useExistingAccount = switchAccount
            code = ""
            resendAfter = Date().addingTimeInterval(60)
            focus = .code
        } catch LiveAuthRepository.PhoneError.numberInUse where !existing && !useExistingAccount {
            confirmSwitch = true
        } catch {
            notice = error.localizedDescription
        }
    }

    private func verify() async {
        guard !working, validCode, let challenge else { return }
        working = true
        notice = nil
        defer { working = false }
        do {
            if challenge.guestID == nil {
                // Signing in to an existing account (docs/ACCOUNTS_RELEASE_SPEC.md A.3.3, as Apple and Google do): the
                // save flow mints the merge ticket as the guest right before the code is verified, the verification
                // switches users (the local cache is wiped), then the guest's flights are merged silently or offered
                // in the sheet over the tabs. Without a guest session the code is simply verified.
                let flow = shell.saveAccount
                let signedIn = try await flow.model.switchToExistingAccount {
                    try await shell.auth.verifyPhoneCode(code, for: challenge)
                }
                guard signedIn else {
                    // The ticket could not be minted (offline, server trouble): still the guest, nothing lost.
                    notice = flow.state.message.map(saveAccountText)
                        ?? LiveAuthRepository.PhoneError.verificationFailed.localizedDescription
                    flow.clearMessage()
                    return
                }
            } else {
                // Linking the number to this guest: same user, nothing to merge.
                try await shell.auth.verifyPhoneCode(code, for: challenge)
            }
            focus = nil
            await shell.bootstrap()
        } catch {
            notice = error.localizedDescription
        }
    }
}
