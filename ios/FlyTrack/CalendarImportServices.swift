import BackgroundTasks
import FlyTrackCore
import Foundation
import Supabase

// Calendar import v2 ("Find my flights", docs/CALENDAR_IMPORT_V2_CONTRACTS.md) on iOS: the logbook RPCs, the local
// auto-pickup store and the quiet scan at app start / foreground. Background refresh requires explicit opt-in. Event text
// never leaves the phone and is never logged: only parsed fields are sent, and errors are logged by type name only.

private struct AddLegsParams: Encodable { var p_legs: [LogbookLegRequest] }
private struct LogbookIdParams: Encodable { var p_id: String }

/// The answer was not what the contract says: reported as `.failed`.
private struct LogbookUnexpectedAnswer: Error {}

/// `add_logbook_legs`, `delete_logbook_leg`, `my_logbook` (migration 38).
@MainActor
final class LiveLogbook: LogbookRepository {
    private let backend: Wave2Backend
    init(backend: Wave2Backend) { self.backend = backend }

    func addLegs(_ legs: [LogbookLegRequest]) async -> RemoteResult<AddLegsAnswer> {
        let chunk = Array(legs.prefix(logbookBatchSize))
        return await backend.call { client, _ in
            let data = try await client.rpc("add_logbook_legs", params: AddLegsParams(p_legs: chunk)).execute().data
            guard let answer = parseAddLegsAnswer(data) else { throw LogbookUnexpectedAnswer() }
            return answer
        }
    }

    func deleteLeg(id: String) async -> RemoteResult<Bool> {
        await backend.call { client, _ in
            let data = try await client.rpc("delete_logbook_leg", params: LogbookIdParams(p_id: id)).execute().data
            guard let deleted = rpcBoolAnswer(data) else { throw LogbookUnexpectedAnswer() }
            return deleted
        }
    }

    func myLogbook() async -> RemoteResult<MyLogbook> {
        await backend.call { client, _ in
            guard let book = parseMyLogbook(try await client.rpc("my_logbook").execute().data) else { throw LogbookUnexpectedAnswer() }
            return book
        }
    }
}

/// The auto-pickup store in `UserDefaults` (keys prefixed `calendarImport.`). Per device, never synced; parsed
/// fields only.
@MainActor
final class UserDefaultsCalendarPickupStore: CalendarPickupStoring {
    private static let stateKey = "calendarImport.state"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> CalendarPickupState {
        guard let data = defaults.data(forKey: Self.stateKey),
              let state = try? JSONDecoder().decode(CalendarPickupState.self, from: data) else { return CalendarPickupState() }
        return state
    }

    func save(_ state: CalendarPickupState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.stateKey)
    }

    private(set) var wipes = 0

    func clear() {
        defaults.removeObject(forKey: Self.stateKey)
        wipes += 1
    }
}

/// What the Flights screen, Settings and Passport need of calendar import. Owned by `AppShell`.
@MainActor
final class CalendarImportCenter: ObservableObject {
    let logbook: LiveLogbook
    let pickupStore: UserDefaultsCalendarPickupStore
    /// The iPhone's calendars only: what "Allow calendar access" is about.
    let calendar: DeviceCalendar
    /// The iPhone's calendars plus the connected Google account: what both scans read.
    private let sources: CombinedCalendar
    private let watchService: CalendarWatchService
    private let googleReader: GoogleCalendarReader
    private let googleAuth: GoogleCalendarAuth
    let airports: BundledAirports
    private let flights: LiveFlightRepository
    private let clock: FlyClock
    private let auto: CalendarAutoPickupModel
    private var autoRunning = false
    private var rescanRequested = false
    private var messageTask: Task<Void, Never>?

    /// The stored switches and lists (promo card, banner, Settings).
    @Published private(set) var pickup: CalendarPickupState
    @Published private(set) var authorization: CalendarAuthorization
    /// Pending entries the banner shows now (from today on, not tracked).
    @Published private(set) var bannerEntries: [CalendarPendingFind] = []
    /// The banner entry whose Track is running (spinner on the button).
    @Published private(set) var trackingBannerId: String?
    /// A short message under the banner (the iOS stand-in for Android's snackbar).
    @Published private(set) var bannerMessage: String?
    /// The message is the free plan's limit: the banner offers "See Pro plans" under it.
    @Published private(set) var bannerOffersPro = false
    /// Google's sign-in window is open.
    @Published private(set) var googleBusy = false

    init(calendar: DeviceCalendar, airports: BundledAirports, flights: LiveFlightRepository, backend: Wave2Backend, clock: FlyClock, client: SupabaseClient?, push: LivePush) {
        self.calendar = calendar
        self.airports = airports
        self.flights = flights
        self.clock = clock
        logbook = LiveLogbook(backend: backend)
        let store = UserDefaultsCalendarPickupStore()
        pickupStore = store
        let googleAuth = GoogleCalendarAuth(store: store)
        self.googleAuth = googleAuth
        watchService = CalendarWatchService(store: store, client: client, push: push, auth: googleAuth)
        let reader = GoogleCalendarReader.live(store: store, auth: googleAuth, clock: clock)
        googleReader = reader
        let sources = CombinedCalendar(device: calendar, google: reader)
        self.sources = sources
        auto = CalendarAutoPickupModel(
            calendar: sources, airports: airports, flights: flights, store: store, clock: clock,
            homeTimeZone: TimeZone.current.identifier, currentUser: { flights.calendarUser },
            trackedKeys: { await flights.trackedKeys() }
        )
        pickup = store.load()
        authorization = calendar.authorization()
    }

    var today: LocalDate { clock.today(tz: TimeZone.current.identifier) }
    /// The iPhone's calendars are readable.
    var hasAccess: Bool { authorization == .fullAccess }
    /// The connected Google account, also while it needs reconnecting. Nil in a build with the switch off.
    var googleEmail: String? { AppConfig.isGoogleCalendarEnabled ? pickup.googleEmail : nil }
    var googleNeedsReconnect: Bool { googleEmail != nil && pickup.googleNeedsReconnect == true }
    /// There is a calendar to scan.
    var hasSource: Bool { hasAccess || googleEmail != nil }

    /// A new screen model for the "Find my flights" screen.
    func importModel(passport: PassportSource?) -> CalendarImportModel {
        CalendarImportModel(
            calendar: sources, airports: airports, flights: flights, logbook: logbook, passport: passport, pickup: pickupStore,
            clock: clock, homeTimeZone: TimeZone.current.identifier, trackedKeys: { [flights] in await flights.trackedKeys() }
        )
    }

    /// Re-reads the store and the permission (after the import screen, Settings or a foreground).
    func reload() {
        pickup = pickupStore.load()
        authorization = calendar.authorization()
    }

    /// App start and every foreground (section 6.2): the quiet scan when due, then the banner.
    @discardableResult
    func appOpened(manual: Bool = false) async -> CalendarAutoScanOutcome {
        reload()
        // One scan at a time: Re-fetch waits for an app-open scan in flight and reports its own (as Android scanNow).
        if let owner = pickup.automaticOwner, owner != flights.calendarUser { return .skipped }
        if manual {
            while autoRunning {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return .skipped }
            }
        }
        guard !autoRunning else { return .skipped }
        autoRunning = true
        defer {
            autoRunning = false
            if rescanRequested {
                rescanRequested = false
                Task { await appOpened() }
            }
        }
        // Never throws and logs nothing: an unreadable calendar is simply tried again at the next interval.
        let outcome = await auto.runIfDue(manual: manual)
        if case .scanned(_, .ok) = outcome { await watchService.maintain() }
        reload()
        await refreshBanner()
        return outcome
    }

    func receiveCalendarChange(_ channel: String) async -> Bool {
        guard AppConfig.isGoogleCalendarEnabled,
              pickupStore.load().acceptsWatch(channel, user: flights.calendarUser, now: Date()) else { return false }
        pickup = pickupStore.update(today: today) { $0.lastAutoScanAt = nil }
        if autoRunning { rescanRequested = true; return true }
        if case .scanned = await appOpened() { return true }
        return false
    }

    func refreshBanner() async {
        pickup = pickupStore.load()
        let tracked = await flights.trackedFlights().map(\.flight)
        bannerEntries = visibleCalendarBannerEntries(pickup.pending, today: today, tracked: tracked, added: await flights.trackedKeys())
    }

    func setAutoPickup(_ on: Bool) {
        if !on { setAutomatic(false) }
        pickup = pickupStore.update(today: today) { $0.autoPickup = on }
        if on { calendarChanged(active: true) }
    }

    func setAutomatic(_ enabled: Bool) {
        guard !enabled || flights.calendarUser != nil else { return }
        if !enabled { watchService.invalidate() }
        pickup = pickupStore.update(today: today) {
            $0.automaticTracking = enabled
            $0.automaticOwner = enabled ? flights.calendarUser : nil
            if enabled { $0.autoPickup = true }
        }
        ImportRefresh.setCalendar(enabled)
        if enabled { calendarChanged(active: true) }
    }

    // Keep automatic filtering (including dismissed flights) when the source changes.
    func calendarChanged(active: Bool) {
        guard pickupStore.load().autoPickup else { return }
        pickup = pickupStore.update(today: today) { $0.lastAutoScanAt = nil }
        guard active else { return }
        if autoRunning { rescanRequested = true; return }
        Task { await appOpened() }
    }

    /// Either button of the one-time card.
    func setPromoDone() {
        pickup = pickupStore.update(today: today) { $0.promoDone = true }
    }

    /// Dismiss: these entries never show again.
    func dismiss(_ entries: [CalendarPendingFind]) {
        pickup = pickupStore.update(today: today) { $0 = $0.dismissing(entries) }
        let ids = Set(entries.map(\.id))
        bannerEntries.removeAll { ids.contains($0.id) }
    }

    /// The banner's Track for one entry (section 6.4). Returns Add flight's prefill when the user must pick.
    /// `upsellsHidden` (crew mode): a full free plan gets the "stop tracking one" wording, never Pro.
    func track(_ entry: CalendarPendingFind, upsellsHidden: Bool = false) async -> AddFlightPrefill? {
        guard trackingBannerId == nil else { return nil }
        trackingBannerId = entry.id
        defer { trackingBannerId = nil }
        let status = await CalendarBulkRunner(flights: flights, logbook: logbook).resolve(entry.upcomingRow)
        switch status {
        case .trackedNow:
            removePending(entry.id)
            show(String(localized: "Tracking \(entry.flight)"))
            return nil
        case .pickOne, .notFound:
            removePending(entry.id)
            return entry.upcomingRow.numberPrefill
        case .limit:
            show(String(localized: "Daily search limit reached. Try again tomorrow."))
        case .budget:
            show(String(localized: "We couldn't check the rest right now. Try again later."))
        case .offline:
            show(String(localized: "You're offline. Try again."))
        case .trackingLimit:
            show(String(localized: "You're tracking the most flights allowed. Stop tracking one first."))
        case .needsPro where upsellsHidden:
            show(String(localized: "You’ve used all 5 free flights this month. Try again next month."))
        case .needsPro:
            // Pro tiers: the free plan is full. Not an error: say so and offer the plans.
            show(String(localized: "Monthly flight limit reached. Try again next month."), offersPro: true)
        case .failed, .failedPast, .searching, .added, .inPassport:
            show(String(localized: "Couldn't check this one. Try again."))
        }
        return nil
    }

    private func removePending(_ id: String) {
        pickup = pickupStore.update(today: today) { $0 = $0.withoutPending(id) }
        bannerEntries.removeAll { $0.id == id }
    }

    private func show(_ message: String, offersPro: Bool = false) {
        bannerMessage = message
        bannerOffersPro = offersPro
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            // The upsell stays longer: it carries a button.
            try? await Task.sleep(for: .seconds(offersPro ? 10 : 4))
            guard !Task.isCancelled else { return }
            self?.bannerMessage = nil
            self?.bannerOffersPro = false
        }
    }

    /// Settings' "Allow calendar access": asks when never asked; true when access is (now) granted.
    func requestAccess() async -> Bool {
        let granted: Bool
        switch calendar.authorization() {
        case .fullAccess: granted = true
        case .notDetermined: granted = await calendar.requestFullAccess()
        case .writeOnly, .denied, .restricted: granted = false
        }
        reload()
        if granted { calendarChanged(active: true) }
        return granted
    }

    enum GoogleConnection { case connected, cancelled, failed }

    /// "Connect Google Calendar", or Reconnect. When connected the caller shows what was found.
    func connectGoogle() async -> GoogleConnection {
        guard !googleBusy else { return .cancelled }
        googleBusy = true
        defer { googleBusy = false }
        let wipes = pickupStore.wipes
        let (email, cancelled) = await googleAuth.connect()
        guard let email else { return cancelled ? .cancelled : .failed }
        // Signed out while Google's window was open: this account is not the next user's.
        guard pickupStore.wipes == wipes else {
            await GoogleSession.shared.revokeIfUnused(email: email)
            return .cancelled
        }
        watchService.invalidate()
        googleReader.invalidate()
        pickup = pickupStore.update(today: today) { $0 = $0.connectingGoogle(email) }
        await refreshBanner()
        calendarChanged(active: true)
        return .connected
    }

    /// Forgets the account and its waiting flights at once, then ends Google's access unless Gmail import uses it.
    /// Flights already added stay.
    func disconnectGoogle() async {
        watchService.invalidate()
        googleReader.invalidate()
        guard let email = pickupStore.load().googleEmail else { return }
        pickup = pickupStore.update(today: today) { $0 = $0.withoutGoogle() }
        await refreshBanner()
        await GoogleSession.shared.revokeIfUnused(email: email)
    }

    /// Sign-out or a switch of user: the whole store goes (section 6.1), and Google's access with it.
    func clear() {
        if let email = pickupStore.load().googleEmail {
            Task { await GoogleSession.shared.revokeIfUnused(email: email) }
        }
        rescanRequested = false
        watchService.invalidate()
        googleReader.invalidate()
        ImportRefresh.setCalendar(false)
        pickupStore.clear()
        bannerEntries = []
        bannerMessage = nil
        bannerOffersPro = false
        reload()
    }
}

/// The foreground hook of section 6.2 (`scenePhase == .active` in `FlyTrackApp`).
enum CalendarAutoPickup {
    @MainActor
    static func appOpened(shell: AppShell) async {
        await shell.calendarImport.appOpened()
    }
}

@MainActor
enum ImportRefresh {
    static let identifier = "com.flightnudge.app.calendar-refresh"
    private static var calendar = false
    private static var gmail: Bool?
    private static var revision = 0

    static func setCalendar(_ enabled: Bool) {
        calendar = enabled
        reconcile()
    }

    static func setGmail(_ enabled: Bool) {
        gmail = enabled
        reconcile()
    }

    // A foreground return must not push an already scheduled wake further into the future.
    private static func reconcile() {
        revision += 1
        let version = revision
        guard let gmail else { return }
        guard let delay = ImportRefreshPlan.delay(calendar: calendar, gmail: gmail) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let id = identifier
        let due = Date(timeIntervalSinceNow: delay)
        BGTaskScheduler.shared.getPendingTaskRequests { requests in
            if let existing = requests.first(where: { $0.identifier == id }),
               (existing.earliestBeginDate ?? .distantPast) <= due { return }
            Task { @MainActor in
                guard revision == version else { return }
                submit(at: due)
            }
        }
    }

    private static func submit(at date: Date) {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = date
        try? BGTaskScheduler.shared.submit(request)
    }

    static func register(_ shell: AppShell) {
        // An upgrade may launch via the old Gmail identifier before any foreground session.
        for id in [identifier, GmailNotice.backgroundTaskId] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
                let work = Task { @MainActor in
                    let success = await refresh(shell)
                    task.setTaskCompleted(success: success && !Task.isCancelled)
                }
                task.expirationHandler = { @Sendable in work.cancel() }
            }
        }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: GmailNotice.backgroundTaskId)
        calendar = ImportRefreshPlan.calendarEnabled(shell.calendarImport.pickup)
        Task { @MainActor in
            let enabled = await GmailBackground.enabled(shell.settings)
            if gmail == nil { setGmail(enabled) }
        }
    }

    private static func refresh(_ shell: AppShell) async -> Bool {
        let center = shell.calendarImport
        let mailEnabled = await GmailBackground.enabled(shell.settings)
        center.reload()
        let state = center.pickup
        calendar = ImportRefreshPlan.calendarEnabled(state)
        gmail = mailEnabled
        revision += 1
        // Queue the next wake before doing network work, even if this run expires.
        if let delay = ImportRefreshPlan.delay(calendar: calendar, gmail: mailEnabled) {
            submit(at: Date(timeIntervalSinceNow: delay))
        }
        var success = true
        if calendar && !Task.isCancelled {
            if case .signedIn(let id, false, _) = await shell.auth.session(),
               id.lowercased() == state.automaticOwner, !Task.isCancelled {
                center.reload()
                if ImportRefreshPlan.calendarEnabled(center.pickup), center.pickup.automaticOwner == state.automaticOwner {
                    success = await center.appOpened() != .unreadable
                }
            } else { success = false }
        }
        if mailEnabled && !Task.isCancelled { await GmailBackground.appOpened(shell: shell) }
        return success
    }
}
