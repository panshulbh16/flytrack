import Foundation

public enum FlightsMessage: Equatable, Sendable {
    case archived(String)
    case untracked(String)
    case offline
    case refreshFailed
    case actionFailed
    case trackingLimitReached
}

public struct FlightsState: Equatable, Sendable {
    public var isLoading: Bool
    public var isRefreshing: Bool
    public var isBackendConfigured: Bool
    public var next: NextFlight?
    public var upcoming: [FlightCard]
    public var past: [FlightCard]
    public var message: FlightsMessage?
    /// The hero flight is not in `upcoming`, so one tracked flight is never "empty".
    public var isEmpty: Bool { !isLoading && next == nil && upcoming.isEmpty && past.isEmpty }

    public init(
        isLoading: Bool = true, isRefreshing: Bool = false, isBackendConfigured: Bool = true,
        next: NextFlight? = nil, upcoming: [FlightCard] = [], past: [FlightCard] = [], message: FlightsMessage? = nil
    ) {
        self.isLoading = isLoading
        self.isRefreshing = isRefreshing
        self.isBackendConfigured = isBackendConfigured
        self.next = next
        self.upcoming = upcoming
        self.past = past
        self.message = message
    }
}

@MainActor
public final class FlightsModel {
    public private(set) var state = FlightsState()
    public var onChange: ((FlightsState) -> Void)?

    private let flights: FlightRepository
    private let clock: FlyClock
    private let changes: FlightChangeTracker
    private var lastRefresh: Date
    private var untracked: [String: TrackedFlight] = [:]

    public init(flights: FlightRepository, clock: FlyClock, changes: FlightChangeTracker = FlightChangeTracker()) {
        self.flights = flights
        self.clock = clock
        self.changes = changes
        lastRefresh = clock.now()
    }

    public func reload(session: SessionState) async {
        let snapshot = await flights.trackedFlights()
        let tracked: [TrackedFlightDetails]
        if case let .signedIn(owner, false, _) = session {
            // A replacement account can appear before the old cache finishes clearing.
            tracked = snapshot.filter { $0.tracking.userId.lowercased() == owner.lowercased() }
        } else {
            tracked = snapshot
        }
        let now = clock.now()
        let sections = flightSections(tracked, now: now) { changes.record($0, now: now) }
        state.isLoading = false
        state.isBackendConfigured = session != .notConfigured
        state.next = sections.next
        state.upcoming = sections.upcoming
        state.past = sections.past
        publish()
    }

    public func refresh(session: SessionState) async {
        if state.isRefreshing { return }
        state.isRefreshing = true
        publish()
        let result = await flights.refresh()
        lastRefresh = clock.now()
        state.isRefreshing = false
        switch result {
        case .success:
            if state.message == .offline || state.message == .refreshFailed { state.message = nil }
        case .notConfigured:
            break
        case .offline:
            state.message = .offline
        default:
            state.message = .refreshFailed
        }
        await reload(session: session)
    }

    /// Quiet refresh when the list comes back, unless one just happened.
    public func resume(session: SessionState) async {
        let now = clock.now()
        if now.timeIntervalSince(lastRefresh) < 60 { return }
        lastRefresh = now
        _ = await flights.refresh()
        await reload(session: session)
    }

    public func archive(flightId: String, session: SessionState) async {
        let result = await flights.archive(flightId: flightId, archived: true)
        state.message = result.isSuccess ? .archived(flightId) : failure(result)
        await reload(session: session)
    }

    public func untrack(flightId: String, session: SessionState) async {
        let before = await flights.trackedFlights().first { $0.flight.id == flightId }?.tracking
        let result = await flights.untrack(flightId: flightId)
        if result.isSuccess {
            if let before { untracked[flightId] = before }
            state.message = .untracked(flightId)
        } else {
            state.message = failure(result)
        }
        await reload(session: session)
    }

    public func undo(_ message: FlightsMessage, session: SessionState) async {
        switch message {
        case .archived(let flightId):
            let result = await flights.archive(flightId: flightId, archived: false)
            if !result.isSuccess { state.message = failure(result) }
        case .untracked(let flightId):
            await trackAgain(flightId)
        default:
            return
        }
        await reload(session: session)
    }

    public func clearMessage() {
        state.message = nil
        publish()
    }

    private func trackAgain(_ flightId: String) async {
        let before = untracked.removeValue(forKey: flightId)
        let extras = before.map { TrackExtras(pnr: $0.pnr, seat: $0.seat, cabin: $0.cabin, source: $0.source, note: $0.note) } ?? TrackExtras()
        switch await flights.track(flightId: flightId, extras: extras) {
        case .tracked, .alreadyTracked:
            if let prefs = before?.notifyPrefs, !prefs.isEmpty {
                if await flights.updateNotifyPrefs(flightId: flightId, prefs: prefs).isSuccess == false {
                    state.message = .actionFailed
                }
            }
        case .trackingLimitReached:
            state.message = .trackingLimitReached
        case .offline:
            state.message = .offline
        case .notConfigured:
            break
        default:
            state.message = .actionFailed
        }
    }

    private func failure(_ result: ActionResult) -> FlightsMessage? {
        switch result {
        case .success, .notConfigured: return nil
        case .offline: return .offline
        case .trackingLimitReached: return .trackingLimitReached
        default: return .actionFailed
        }
    }

    private func publish() { onChange?(state) }
}

public enum FlightDetailMessage: String, Sendable, Equatable {
    case offline, refreshFailed, actionFailed, trackingLimitReached, shareFailed, shareNotTracked
}

/// The PNR / seat / cabin sheet on the detail screen. Writes `user_flights.pnr`, `seat` and `cabin`.
public struct BookingEditor: Equatable, Sendable {
    public var pnr: String
    public var seat: String
    public var cabin: Cabin?
    public var error: TrackField?
    public var isSaving: Bool

    public init(pnr: String, seat: String, cabin: Cabin? = nil, error: TrackField? = nil, isSaving: Bool = false) {
        self.pnr = pnr
        self.seat = seat
        self.cabin = cabin
        self.error = error
        self.isSaving = isSaving
    }
}

public struct FlightDetailState: Equatable, Sendable {
    public var isLoading: Bool
    public var detail: FlightDetailModel?
    public var isRefreshing: Bool
    public var isWorking: Bool
    public var editor: BookingEditor?
    public var message: FlightDetailMessage?
    public var isClosed: Bool
    /// Pro, the free trial flight ("Pro free for this flight"), or locked.
    public var proAccess: FlightProAccess
    public var isSharing: Bool
    /// Set when a share link is ready; the screen opens WhatsApp or the share sheet, then calls `shareHandled()`.
    public var shareReady: FlightShareReady?
    /// The flight map (P2 contract section 5); nil while an airport's coordinates are unknown.
    public var map: FlightMapModel?
    public fileprivate(set) var mapFlight: Flight?
    /// Airport Health rows for the airports that still matter (P2 contract section 1); empty hides the card.
    public var airportHealth: [AirportHealthRow]

    public init(
        isLoading: Bool = true, detail: FlightDetailModel? = nil, isRefreshing: Bool = false,
        isWorking: Bool = false, editor: BookingEditor? = nil, message: FlightDetailMessage? = nil, isClosed: Bool = false,
        proAccess: FlightProAccess = .locked, isSharing: Bool = false, shareReady: FlightShareReady? = nil,
        map: FlightMapModel? = nil, airportHealth: [AirportHealthRow] = []
    ) {
        self.map = map
        self.airportHealth = airportHealth
        self.isLoading = isLoading
        self.detail = detail
        self.isRefreshing = isRefreshing
        self.isWorking = isWorking
        self.editor = editor
        self.message = message
        self.isClosed = isClosed
        self.proAccess = proAccess
        self.isSharing = isSharing
        self.shareReady = shareReady
    }
}

@MainActor
public final class FlightDetailScreenModel {
    public private(set) var state = FlightDetailState()
    public var onChange: ((FlightDetailState) -> Void)?
    public var passOwner: String?
    public let flightId: String

    private let flights: FlightRepository
    private let profiles: ProfileRepository
    private let clock: FlyClock
    private let changes: FlightChangeTracker
    private let pro: ProStateProviding?
    private let sharing: FlightSharing?
    private let shareBaseURL: String?
    private let airportHealthSource: AirportHealthSource?
    private var healthLoadedAt: Date?

    /// Airport Health is refreshed at most this often by `reload()` (the server refreshes METARs every 15 min).
    public static let airportHealthMaxAge: TimeInterval = 15 * 60

    public init(
        flightId: String, flights: FlightRepository, profiles: ProfileRepository, clock: FlyClock,
        changes: FlightChangeTracker = FlightChangeTracker(), pro: ProStateProviding? = nil,
        sharing: FlightSharing? = nil, shareBaseURL: String? = nil,
        airportHealth: AirportHealthSource? = nil
    ) {
        self.airportHealthSource = airportHealth
        self.flightId = flightId
        self.flights = flights
        self.profiles = profiles
        self.clock = clock
        self.changes = changes
        self.pro = pro
        self.sharing = sharing
        self.shareBaseURL = shareBaseURL
    }

    public func load() async {
        _ = await flights.applyServerSync(flightId: flightId, compactFlightJSON: nil)
        await render()
        state.isLoading = false
        publish()
        await refreshAirportHealth()
        // The free trial is granted by a server trigger when the first flight is added, so the cached profile does
        // not know `trial_flight_id` yet. Refresh it once so the badge and the unlocked Pro show straight away.
        if await profileMayLackTrial(), (await profiles.refresh()).isSuccess {
            await render()
        }
    }

    /// A tracked flight and a non-Pro profile with no trial flight recorded: the trial may have just been granted.
    private func profileMayLackTrial() async -> Bool {
        guard await flights.trackedFlight(flightId: flightId) != nil, let profile = await profiles.profile() else { return false }
        return !profile.isPro(now: clock.now()) && profile.trialFlightId == nil
    }

    public func refresh() async {
        state.isRefreshing = true
        publish()
        let result = await flights.refresh()
        state.isRefreshing = false
        if case .offline = result { state.message = .offline }
        else if case .failed = result { state.message = .refreshFailed }
        await render()
        await refreshAirportHealth()
    }

    public func archive(_ archived: Bool) async {
        state.isWorking = true
        publish()
        let result = await flights.archive(flightId: flightId, archived: archived)
        state.isWorking = false
        if case .trackingLimitReached = result { state.message = .trackingLimitReached }
        else if !result.isSuccess, case .notConfigured = result { }
        else if !result.isSuccess { state.message = .actionFailed }
        await render()
    }

    public func untrack() async {
        state.isWorking = true
        publish()
        let result = await flights.untrack(flightId: flightId)
        state.isWorking = false
        if result.isSuccess { state.isClosed = true }
        else { state.message = .actionFailed }
        publish()
    }

    public func setAlert(_ group: AlertGroup, enabled: Bool) async {
        if group.proOnly, state.detail?.alerts.first(where: { $0.group == group })?.locked == true { return }
        _ = await flights.updateNotifyPrefs(flightId: flightId, prefs: group.prefs(enabled: enabled))
        await render()
    }

    public func beginEditing() async {
        let tracking = await flights.trackedFlight(flightId: flightId)?.tracking
        state.editor = BookingEditor(pnr: tracking?.pnr ?? "", seat: tracking?.seat ?? "", cabin: tracking?.cabin)
        publish()
    }

    public func setEditorCabin(_ cabin: Cabin?) {
        state.editor?.cabin = cabin
        state.editor?.error = nil
        publish()
    }

    public func cancelEditing() {
        guard state.editor?.isSaving != true else { return }
        state.editor = nil
        publish()
    }

    public func setEditorPnr(_ text: String) {
        state.editor?.pnr = sanitizePnrInput(text)
        state.editor?.error = nil
        publish()
    }

    public func setEditorSeat(_ text: String) {
        state.editor?.seat = sanitizeSeatInput(text)
        state.editor?.error = nil
        publish()
    }

    public func saveEditor() async {
        guard var editor = state.editor, !editor.isSaving else { return }
        if !isPnrInputAcceptable(editor.pnr) {
            editor.error = .pnr
            state.editor = editor
            publish()
            return
        }
        editor.isSaving = true
        state.editor = editor
        publish()
        // An empty field clears the column. The note is not edited here, so it is left out (nil keeps it).
        let extras = TrackExtras(pnr: editor.pnr.isEmpty ? nil : editor.pnr, seat: editor.seat.isEmpty ? nil : editor.seat, cabin: editor.cabin)
        switch await flights.updateTrackingDetails(flightId: flightId, extras: extras) {
        case .success:
            state.editor = nil
        case .invalidInput(let field):
            editor.isSaving = false
            editor.error = field
            state.editor = editor
        default:
            editor.isSaving = false
            state.editor = editor
            state.message = .actionFailed
        }
        await render()
    }

    public func clearMessage() {
        state.message = nil
        publish()
    }

    /// `create_flight_share`, then `shareReady` for the screen. Only a tracked flight can be shared.
    public func share() async {
        guard let sharing, !state.isSharing else { return }
        guard let details = await flights.trackedFlight(flightId: flightId), !details.tracking.isArchived else {
            state.message = .shareNotTracked
            publish()
            return
        }
        state.isSharing = true
        publish()
        let result = await sharing.createShare(flightId: flightId)
        state.isSharing = false
        switch result {
        case .token(let token):
            state.shareReady = FlightShareReady(flight: ShareFlight(details.flight), url: shareURL(base: shareBaseURL, token: token))
        case .notTracked:
            state.message = .shareNotTracked
        case .offline:
            state.message = .offline
        case .notConfigured, .failed:
            state.message = .shareFailed
        }
        publish()
    }

    public func shareHandled() {
        state.shareReady = nil
        publish()
    }

    /// Re-renders without a network call, e.g. after the Pro state changed or a minute passed (check-in countdown,
    /// the plane on the map). Airport Health is asked again once it is older than `airportHealthMaxAge`.
    public func reload() async {
        await render()
        if let loaded = healthLoadedAt, clock.now().timeIntervalSince(loaded) < Self.airportHealthMaxAge { return }
        await refreshAirportHealth()
    }

    /// Departure and/or arrival airport conditions. A failed answer keeps the rows already shown.
    private func refreshAirportHealth() async {
        guard let airportHealthSource else { return }
        let flight: Flight?
        if let details = await flights.trackedFlight(flightId: flightId) {
            flight = details.flight
        } else {
            flight = await flights.flight(id: flightId)
        }
        guard let flight else { return }
        healthLoadedAt = clock.now()
        let rows = await loadAirportHealth(for: flight, source: airportHealthSource)
        if !rows.isEmpty || healthSides(flight.phase).isEmpty { state.airportHealth = rows }
        publish()
    }

    private func render() async {
        let now = clock.now()
        let access: FlightProAccess
        if let passOwner, await profiles.profile()?.id == passOwner {
            access = .pro
        } else if let pro {
            access = await pro.proState().access(for: flightId)
        } else {
            let profile = await profiles.profile()
            if profile?.isPro(now: now) == true { access = .pro }
            else if profile?.isProForFlight(flightId, now: now) == true { access = .trial }
            else { access = .locked }
        }
        let isPro = access.unlocked
        var shown: Flight?
        if let details = await flights.trackedFlight(flightId: flightId) {
            let fields = changes.record(details.flight, now: now)
            state.detail = details.flight.detail(tracking: details.tracking, isPro: isPro, now: now, newFields: fields)
            shown = details.flight
        } else if let flight = await flights.flight(id: flightId) {
            state.detail = flight.detail(tracking: nil, isPro: isPro, now: now)
            shown = flight
        } else {
            state.detail = nil
        }
        state.proAccess = access
        state.mapFlight = shown
        state.map = shown?.mapModel(now: now)
        state.isLoading = false
        publish()
    }

    private func publish() { onChange?(state) }
}

public enum AccountKind: Equatable, Sendable {
    case loading
    case notConfigured
    case signedOut
    case anonymous(userId: String)
    /// Saved with Sign in with Apple. `email` may be an Apple private relay address (see `appleDisplayEmail`).
    case apple(email: String?)
    case google(email: String?)
}

/// Messages of Settings → Account & plan that are not part of the save flow (`SaveAccountMessage`).
public enum SettingsMessage: String, Sendable, Equatable {
    case notConfigured, offline, failed, signedOut
}

public struct SettingsState: Equatable, Sendable {
    public var account: AccountKind
    /// Sign-out is running.
    public var linking: Bool
    public var googleConfigured: Bool
    public var alerts: [AlertToggle]
    public var cloudConsent: Bool
    public var health: NotificationHealth
    public var push: PushAvailability
    public var versionName: String
    public var message: SettingsMessage?

    public init(
        account: AccountKind = .loading, linking: Bool = false, googleConfigured: Bool = false,
        alerts: [AlertToggle] = [], cloudConsent: Bool = false, health: NotificationHealth = .unknown,
        push: PushAvailability = .checking, versionName: String = "", message: SettingsMessage? = nil
    ) {
        self.account = account
        self.linking = linking
        self.googleConfigured = googleConfigured
        self.alerts = alerts
        self.cloudConsent = cloudConsent
        self.health = health
        self.push = push
        self.versionName = versionName
        self.message = message
    }
}

@MainActor
public final class SettingsModel {
    public private(set) var state: SettingsState
    public var onChange: ((SettingsState) -> Void)?

    private let auth: AuthRepository
    private let profiles: ProfileRepository
    private let settings: SettingsStore
    private let alerts: DefaultAlertPreferences
    private let healthSource: NotificationHealthSource
    private let push: PushControlling
    private let clock: FlyClock
    private let googleConfigured: Bool
    /// The merge ticket store (docs/ACCOUNTS_RELEASE_SPEC.md A.3.4): cleared once a sign-out took the phone off the account.
    private let pendingMerges: PendingMergeStore?

    public init(
        auth: AuthRepository, profiles: ProfileRepository, settings: SettingsStore,
        alerts: DefaultAlertPreferences, health: NotificationHealthSource, push: PushControlling,
        clock: FlyClock, googleConfigured: Bool, versionName: String, pendingMerges: PendingMergeStore? = nil
    ) {
        self.auth = auth
        self.profiles = profiles
        self.settings = settings
        self.alerts = alerts
        self.healthSource = health
        self.push = push
        self.clock = clock
        self.googleConfigured = googleConfigured
        self.pendingMerges = pendingMerges
        state = SettingsState(googleConfigured: googleConfigured, versionName: versionName)
    }

    public func load() async {
        _ = await profiles.refresh()
        await render()
    }

    /// After the save flow changed the account (linked, switched, merged): redraw the account line and the rest.
    public func reloadAccount() async {
        await render()
    }

    public func refreshHealth() async {
        state.health = await healthSource.read()
        state.push = await push.availability()
        publish()
    }

    /// Only for saved (Apple / Google) accounts: a guest's flights stay only on its account (A.8).
    public func signOut() async {
        if state.linking { return }
        guard signOutAllowed(state.account) else { return }
        state.linking = true
        publish()
        await push.beforeSignOut()
        let before = await auth.session()
        let result = await auth.signOut()
        // A merge ticket belongs to this phone's old guest and means nothing to the next user, so it goes once the
        // phone is off this account. A sign-out that failed with the phone still on the account keeps it: the guest's
        // flights can still be brought over from Settings.
        let after = await auth.session()
        if result.isSuccess || after != before { pendingMerges?.clear() }
        state.linking = false
        state.message = message(for: result, success: .signedOut)
        await render()
    }

    public func setAlert(_ group: AlertGroup, enabled: Bool) async {
        if group.proOnly, state.alerts.first(where: { $0.group == group })?.locked == true { return }
        await alerts.setMuted(Set(group.types), muted: !enabled)
        await render()
    }

    public func setCloudConsent(_ granted: Bool) async {
        await settings.setCloudTicketParsingConsent(granted)
        await render()
    }

    public func clearMessage() {
        state.message = nil
        publish()
    }

    private func render() async {
        let session = await auth.session()
        let providers = await auth.linkedProviders()
        let profile = await profiles.profile()
        let consent = await settings.cloudTicketParsingConsent()
        let muted = await alerts.muted()
        state.account = accountKind(session, providers: providers)
        state.googleConfigured = googleConfigured
        state.alerts = alertToggles(muted: muted, isPro: profile?.isPro(now: clock.now()) == true)
        state.cloudConsent = consent
        state.health = await healthSource.read()
        state.push = await push.availability()
        publish()
    }

    private func message(for result: AuthResult, success: SettingsMessage) -> SettingsMessage {
        switch result {
        case .success: return success
        case .offline: return .offline
        case .notConfigured: return .notConfigured
        case .identityInUse, .failed: return .failed
        }
    }

    private func publish() { onChange?(state) }
}

public enum ImportPhase: String, Sendable, Equatable { case idle, reading, choose, empty }

public enum ImportNotice: String, Sendable, Equatable {
    case truncated, cloudFailed, rateLimited, offline, notConfigured, nothingFound
}

public struct ImportState: Sendable {
    public var phase: ImportPhase
    public var flights: [ParsedFlight]
    public var selected: Int
    public var pnr: String?
    public var source: TrackSource
    public var consent: Bool
    public var busy: Bool
    public var notice: ImportNotice?
    public var parsed: (flight: String?, date: String?, pnr: String?, source: String?)?

    public var selectedFlight: ParsedFlight? { flights.indices.contains(selected) ? flights[selected] : nil }

    public init(
        phase: ImportPhase = .idle, flights: [ParsedFlight] = [], selected: Int = 0, pnr: String? = nil,
        source: TrackSource = .share, consent: Bool = false, busy: Bool = false, notice: ImportNotice? = nil,
        parsed: (flight: String?, date: String?, pnr: String?, source: String?)? = nil
    ) {
        self.phase = phase
        self.flights = flights
        self.selected = selected
        self.pnr = pnr
        self.source = source
        self.consent = consent
        self.busy = busy
        self.notice = notice
        self.parsed = parsed
    }
}

extension ImportState: Equatable {
    public static func == (lhs: ImportState, rhs: ImportState) -> Bool {
        lhs.phase == rhs.phase && lhs.flights == rhs.flights && lhs.selected == rhs.selected && lhs.pnr == rhs.pnr
            && lhs.source == rhs.source && lhs.consent == rhs.consent && lhs.busy == rhs.busy && lhs.notice == rhs.notice
            && lhs.parsed?.flight == rhs.parsed?.flight && lhs.parsed?.date == rhs.parsed?.date
            && lhs.parsed?.pnr == rhs.parsed?.pnr && lhs.parsed?.source == rhs.parsed?.source
    }
}

@MainActor
public final class ImportTicketModel {
    public private(set) var state = ImportState()
    public var onChange: ((ImportState) -> Void)?

    private let shared: SharedContentHolder
    private let extractor: TicketTextExtracting
    private let cloud: CloudTicketParsing
    private let settings: SettingsStore
    private let today: LocalDate
    private var extractedText = ""

    public init(
        shared: SharedContentHolder, extractor: TicketTextExtracting, cloud: CloudTicketParsing,
        settings: SettingsStore, today: LocalDate
    ) {
        self.shared = shared
        self.extractor = extractor
        self.cloud = cloud
        self.settings = settings
        self.today = today
    }

    public func start() async {
        state.consent = await settings.cloudTicketParsingConsent()
        publish()
        if let pending = shared.consume(), !pending.isEmpty {
            await read(ExtractRequest(uris: pending.uris, mimeType: pending.mimeType, text: pending.text))
        }
    }

    public func picked(uris: [String], mimeType: String?) async {
        if uris.isEmpty || state.phase == .reading { return }
        await read(ExtractRequest(uris: uris, mimeType: mimeType))
    }

    public func select(_ index: Int) {
        guard state.flights.indices.contains(index) else { return }
        state.selected = index
        publish()
    }

    public func setConsent(_ granted: Bool) async {
        await settings.setCloudTicketParsingConsent(granted)
        state.consent = granted
        publish()
    }

    public func tryCloud() async {
        if !state.consent || state.busy || extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        if !state.flights.isEmpty { return }
        await readCloud()
    }

    public func continueWithSelection() {
        guard let flight = state.selectedFlight else { return }
        state.parsed = (flight.flight.display, flight.date?.iso, state.pnr, state.source.wire)
        publish()
    }

    private func read(_ request: ExtractRequest) async {
        state.phase = .reading
        state.busy = true
        state.notice = nil
        state.flights = []
        publish()
        let extracted: ExtractedTicket
        do {
            extracted = try await extractor.extract(request)
        } catch {
            state.phase = .empty
            state.busy = false
            state.notice = .nothingFound
            publish()
            return
        }
        extractedText = extracted.text
        let ticket = parseTicketText(extracted.text, today: today)
        show(ticket, source: extracted.source, truncated: extracted.truncated, fromCloud: false)
        if ticket.flights.isEmpty && state.consent && !extracted.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await readCloud()
        }
    }

    private func readCloud() async {
        state.busy = true
        publish()
        switch await cloud.parse(text: String(extractedText.prefix(maxTicketCharacters))) {
        case .parsed(let ticket):
            show(ticket, source: state.source, truncated: false, fromCloud: true)
        case .rateLimited:
            state.busy = false
            state.notice = .rateLimited
            publish()
        case .notConfigured:
            state.busy = false
            state.notice = .notConfigured
            publish()
        case .offline:
            state.busy = false
            state.notice = .offline
            publish()
        case .failed:
            state.busy = false
            state.notice = .cloudFailed
            publish()
        }
    }

    private func show(_ ticket: ParsedTicket, source: TrackSource, truncated: Bool, fromCloud: Bool) {
        let notice: ImportNotice?
        if ticket.flights.isEmpty {
            notice = fromCloud ? .nothingFound : nil
        } else if truncated {
            notice = .truncated
        } else {
            notice = nil
        }
        state.phase = ticket.flights.isEmpty ? .empty : .choose
        state.flights = ticket.flights
        state.selected = 0
        state.pnr = ticket.pnr ?? state.pnr
        state.source = source
        state.busy = false
        state.notice = notice
        publish()
    }

    private func publish() { onChange?(state) }
}

/// A new attempt invalidates the old proof even if this attempt fails.
public struct FlightReconciliation {
    public struct Ticket: Equatable, Sendable {
        let owner: String
        let generation = UUID()
    }

    public struct Proof: Equatable, Sendable {
        public let ticket: Ticket
        public let active: [String:String]
        public let total: Int
        public var owner: String { ticket.owner }
    }

    private var pending: Ticket?
    public private(set) var proof: Proof?
    public init() {}

    public mutating func reset() { pending = nil; proof = nil }

    public mutating func begin(owner: String) -> Ticket {
        reset()
        let ticket = Ticket(owner: owner.lowercased())
        pending = ticket
        return ticket
    }

    public func isCurrent(_ ticket: Ticket) -> Bool { pending == ticket }

    public mutating func accept(_ ticket: Ticket, owner: String?, rows: [TrackedFlight],
                                total: Int?, details: Set<String>) -> Bool {
        guard pending == ticket, owner?.lowercased() == ticket.owner else { return false }
        pending = nil
        guard !ticket.owner.isEmpty, total == rows.count,
              Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ !$0.id.isEmpty && !$0.flightId.isEmpty && $0.userId.lowercased() == ticket.owner }) else { return false }
        let active = rows.filter { !$0.isArchived }
        guard active.allSatisfy({ details.contains($0.flightId) }) else { return false }
        proof = Proof(ticket: ticket, active: Dictionary(uniqueKeysWithValues: active.map { ($0.id,$0.flightId) }),
                      total: rows.count)
        return true
    }
}

/// Local evidence for the optional My flights action. No itinerary is used as search input.
public struct HistoryShortcut: Equatable, Sendable {
    public let owner: String
    public let proof: FlightReconciliation.Proof
    private let trackingIDs: Set<String>

    public init?(proof: FlightReconciliation.Proof? = nil, session: SessionState, verifiedOwner: String?, state: FlightsState,
                 rows: [TrackedFlightDetails], now: Date) {
        guard let proof, proof.owner == verifiedOwner?.lowercased(), proof.active.count == rows.count,
              state.message != .offline, state.message != .refreshFailed,
              case let .signedIn(id, false, _) = session, !id.isEmpty,
              id.lowercased() == verifiedOwner?.lowercased(),
              !state.isLoading, !state.isRefreshing, state.next == nil, state.upcoming.isEmpty,
              !state.past.isEmpty, !state.past.contains(where: { $0.arrivalMoment.isActive }),
              rows.count == state.past.count else { return nil }
        let visible = Set(state.past.map(\.flightId))
        guard visible.count == rows.count, visible == Set(rows.map { $0.flight.id }) else { return nil }
        var ids = Set<String>()
        var completed = false
        for row in rows {
            let tracking = row.tracking
            let flight = row.flight
            guard !tracking.isArchived, tracking.userId.lowercased() == id.lowercased(),
                  !tracking.id.isEmpty, ids.insert(tracking.id).inserted,
                  proof.active[tracking.id] == flight.id, tracking.flightId == flight.id, flight.isPast(now: now),
                  !arrivalMoment(flight.arrivalInputs(newFields: []), now: now).isActive else { return nil }
            if flight.status == .cancelled { continue }
            // Scheduled and estimated times alone cannot establish that a trip ended.
            guard flight.status == .landed || flight.status == .arrived,
                  let actual = flight.actArr, now.timeIntervalSince(actual) >= justLandedWindow else { return nil }
            completed = true
        }
        guard completed else { return nil }
        owner = id.lowercased()
        self.proof = proof
        trackingIDs = ids
    }

    public static func hasDraft(number: AddFlightState, route: RouteSearchState) -> Bool {
        !number.flightInput.isEmpty || !number.pnrInput.isEmpty || !number.seatInput.isEmpty ||
        number.date != number.today || number.pastMode || number.search != .idle ||
        route.from != nil || route.to != nil || !route.fromText.isEmpty || !route.toText.isEmpty ||
        !route.airlineInput.isEmpty || route.date != route.today || route.search != .idle
    }

    public func available(owner: String?, suggestions: Bool, atRoot: Bool, hasDraft: Bool = false) -> Bool {
        owner?.lowercased() == self.owner && !suggestions && atRoot && !hasDraft
    }
}

/// Identity of one blank Search form created by the shortcut.
public struct HistorySearchContext: Equatable, Sendable {
    public let owner: String
    public let generation: Int

    public init(offer: HistoryShortcut, generation: Int) {
        owner = offer.owner
        self.generation = generation
    }

    public func matches(session: SessionState, verifiedOwner: String?, generation: Int) -> Bool {
        guard case let .signedIn(id, false, _) = session else { return false }
        return owner == id.lowercased() && owner == verifiedOwner?.lowercased() && self.generation == generation
    }
}
