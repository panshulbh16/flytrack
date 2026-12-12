import FlyTrackCore
import Foundation
import Supabase

// Calendar import v2 ("Find my flights", docs/CALENDAR_IMPORT_V2_CONTRACTS.md) on iOS: the logbook RPCs, the local
// auto-pickup store and the quiet scan at app start / foreground. No notification and no BGTask in v2. Event text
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

    func clear() { defaults.removeObject(forKey: Self.stateKey) }
}

/// What the Flights screen, Settings and Passport need of calendar import. Owned by `AppShell`.
@MainActor
final class CalendarImportCenter: ObservableObject {
    let logbook: LiveLogbook
    let pickupStore: UserDefaultsCalendarPickupStore
    let calendar: DeviceCalendar
    let airports: BundledAirports
    private let flights: LiveFlightRepository
    private let clock: FlyClock
    private let auto: CalendarAutoPickupModel
    private var autoRunning = false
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

    init(calendar: DeviceCalendar, airports: BundledAirports, flights: LiveFlightRepository, backend: Wave2Backend, clock: FlyClock) {
        self.calendar = calendar
        self.airports = airports
        self.flights = flights
        self.clock = clock
        logbook = LiveLogbook(backend: backend)
        let store = UserDefaultsCalendarPickupStore()
        pickupStore = store
        auto = CalendarAutoPickupModel(
            calendar: calendar, airports: airports, flights: flights, store: store, clock: clock,
            homeTimeZone: TimeZone.current.identifier
        )
        pickup = store.load()
        authorization = calendar.authorization()
    }

    var today: LocalDate { clock.today(tz: TimeZone.current.identifier) }
    var hasAccess: Bool { authorization == .fullAccess }

    /// A new screen model for the "Find my flights" screen.
    func importModel(passport: PassportSource?) -> CalendarImportModel {
        CalendarImportModel(
            calendar: calendar, airports: airports, flights: flights, logbook: logbook, passport: passport, pickup: pickupStore,
            clock: clock, homeTimeZone: TimeZone.current.identifier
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
        if manual { while autoRunning { try? await Task.sleep(for: .milliseconds(100)) } }
        guard !autoRunning else { return .skipped }
        autoRunning = true
        defer { autoRunning = false }
        // Never throws and logs nothing: an unreadable calendar is simply tried again after 12 hours.
        let outcome = await auto.runIfDue(manual: manual)
        reload()
        await refreshBanner()
        return outcome
    }

    func refreshBanner() async {
        pickup = pickupStore.load()
        let tracked = await flights.trackedFlights().map(\.flight)
        bannerEntries = visibleCalendarBannerEntries(pickup.pending, today: today, tracked: tracked)
    }

    func setAutoPickup(_ on: Bool) {
        pickup = pickupStore.update(today: today) { $0.autoPickup = on }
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
            show(String(localized: "You're tracking the most flights allowed. Stop tracking one first."))
        case .needsPro:
            // Pro tiers: the free plan is full. Not an error: say so and offer the plans.
            show(String(localized: "Free plan is full. Go Pro to track this one."), offersPro: true)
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
        return granted
    }

    /// Sign-out or a switch of user: the whole store goes (section 6.1).
    func clear() {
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
