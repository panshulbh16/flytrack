import Foundation

// Calendar import v2 auto-pickup (docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 6): a quiet re-scan at app start and
// on foreground, at most every five minutes, that surfaces new upcoming flights as a banner on the Flights screen.
// No notification and no background task in v2. The store is local to this device, never synced, and holds parsed
// fields only. Same rules as Android's CalendarAutoPickup.kt / CalendarImportStore.kt.

/// At most one auto scan every five minutes.
public let calendarAutoScanIntervalSeconds: Int64 = 5 * 60

/// Store caps (section 6.1).
public let calendarPickupMaxSeen = 2_000
public let calendarPickupMaxDismissed = 2_000
public let calendarPickupMaxPending = 20

/// A find the device has seen or the user dismissed.
public struct CalendarPickupEntry: Hashable, Sendable, Codable {
    public var id: String
    /// The n-key, else the r-key, else "id:<id>".
    public var key: String
    public var date: LocalDate

    public init(id: String, key: String, date: LocalDate) {
        self.id = id
        self.key = key
        self.date = date
    }

    private enum CodingKeys: String, CodingKey { case id, key, date }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decode(String.self, forKey: .key)
        guard let day = LocalDate.parse(try c.decode(String.self, forKey: .date)) else {
            throw DecodingError.dataCorruptedError(forKey: .date, in: c, debugDescription: "date")
        }
        date = day
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(key, forKey: .key)
        try c.encode(date.iso, forKey: .date)
    }
}

/// A new upcoming flight waiting on the banner. Always numbered.
public struct CalendarPendingFind: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var key: String
    public var flight: String
    public var carrier: String
    public var number: String
    public var fromIata: String?
    public var toIata: String?
    public var date: LocalDate
    public var departTime: String?

    public init(
        id: String, key: String, flight: String, carrier: String, number: String, fromIata: String?, toIata: String?,
        date: LocalDate, departTime: String?
    ) {
        self.id = id
        self.key = key
        self.flight = flight
        self.carrier = carrier
        self.number = number
        self.fromIata = fromIata
        self.toIata = toIata
        self.date = date
        self.departTime = departTime
    }

    public var entry: CalendarPickupEntry { CalendarPickupEntry(id: id, key: key, date: date) }

    public var upcomingRow: CalendarUpcomingRow {
        CalendarUpcomingRow(id: id, flight: flight, date: date, fromIata: fromIata, toIata: toIata)
    }

    private enum CodingKeys: String, CodingKey { case id, key, flight, carrier, number, fromIata, toIata, date, departTime }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decode(String.self, forKey: .key)
        flight = try c.decode(String.self, forKey: .flight)
        carrier = try c.decode(String.self, forKey: .carrier)
        number = try c.decode(String.self, forKey: .number)
        fromIata = try c.decodeIfPresent(String.self, forKey: .fromIata)
        toIata = try c.decodeIfPresent(String.self, forKey: .toIata)
        guard let day = LocalDate.parse(try c.decode(String.self, forKey: .date)) else {
            throw DecodingError.dataCorruptedError(forKey: .date, in: c, debugDescription: "date")
        }
        date = day
        departTime = try c.decodeIfPresent(String.self, forKey: .departTime)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(key, forKey: .key)
        try c.encode(flight, forKey: .flight)
        try c.encode(carrier, forKey: .carrier)
        try c.encode(number, forKey: .number)
        try c.encodeIfPresent(fromIata, forKey: .fromIata)
        try c.encodeIfPresent(toIata, forKey: .toIata)
        try c.encode(date.iso, forKey: .date)
        try c.encodeIfPresent(departTime, forKey: .departTime)
    }
}

public enum CalendarImportIssue: String, Codable, Sendable {
    case quota, retry, review
}

/// Everything the store holds (section 6.1).
public struct CalendarPickupState: Hashable, Sendable, Codable {
    // Missing on upgrade means suggestions only. All data is local and cleared on logout.
    public var automaticTracking: Bool?
    public var automaticOwner: String?
    public var importIssue: CalendarImportIssue?
    public var importedCount: Int?
    public var resolvedCalendarKeys: [String: String]?
    public var retryAfter: [String: Int64]?
    public var autoPickup: Bool = true
    /// Epoch seconds of the last auto scan (set before reading).
    public var lastAutoScanAt: Int64?
    /// Epoch seconds of any scan, full or auto (shown in Settings).
    public var lastScanAt: Int64?
    /// The one-time "Find my flights" card was answered.
    public var promoDone: Bool = false
    public var seen: [CalendarPickupEntry] = []
    public var dismissed: [CalendarPickupEntry] = []
    public var pending: [CalendarPendingFind] = []
    /// The connected Google Calendar account, and whether Google refused it. Optional, so a store saved before they
    /// existed still decodes: a missing key of any other type fails the whole store and resets the user's choices.
    public var googleEmail: String?
    public var googleWatch: CalendarWatch?
    public var googleNeedsReconnect: Bool?

    public init() {}

    /// Drops entries older than `today − 2` and keeps the newest within the caps.
    public func pruned(today: LocalDate) -> CalendarPickupState {
        let floor = today.adding(days: -2)
        var copy = self
        copy.seen = Self.cap(seen.filter { $0.date >= floor }, calendarPickupMaxSeen, date: \.date)
        copy.resolvedCalendarKeys = resolvedCalendarKeys?.filter { $0.value >= floor.iso }
        copy.dismissed = Self.cap(dismissed.filter { $0.date >= floor }, calendarPickupMaxDismissed, date: \.date)
        // Pending finds are upcoming flights: keep the soonest, drop the furthest away.
        copy.pending = Self.cap(pending.filter { $0.date >= floor }, calendarPickupMaxPending, date: \.date, keepSoonest: true)
        return copy
    }

    /// Keeps the `limit` newest by date (the oldest go first), or with `keepSoonest` the `limit` earliest (the latest go
    /// first); the order of what stays does not change.
    private static func cap<T>(_ list: [T], _ limit: Int, date: KeyPath<T, LocalDate>, keepSoonest: Bool = false) -> [T] {
        guard list.count > limit else { return list }
        let drop = list.enumerated()
            .sorted { l, r in
                let a = l.element[keyPath: date], b = r.element[keyPath: date]
                if a != b { return keepSoonest ? a > b : a < b }
                return l.offset < r.offset
            }
            .prefix(list.count - limit)
            .map(\.offset)
        let dropped = Set(drop)
        return list.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
    }
}

/// The local store (`UserDefaults` in the app, in memory in tests). Writes go through `update`, which prunes.
@MainActor
public protocol CalendarPickupStoring: AnyObject {
    func load() -> CalendarPickupState
    func save(_ state: CalendarPickupState)
    /// Sign-out or a switch of user: everything goes (`autoPickup` back to true, `promoDone` to false).
    func clear()
    /// How often `clear` ran: a scan that started before a wipe writes nothing after it.
    var wipes: Int { get }
}

/// Whose flights a scan is reading.
struct CalendarScanOwner: Equatable {
    var wipes: Int
    var googleEmail: String?
}

extension CalendarPickupStoring {
    var scanOwner: CalendarScanOwner { CalendarScanOwner(wipes: wipes, googleEmail: load().googleEmail) }

    /// Load, change, prune, save. Returns what was saved.
    @discardableResult
    public func update(today: LocalDate, _ change: (inout CalendarPickupState) -> Void) -> CalendarPickupState {
        var state = load()
        change(&state)
        let saved = state.pruned(today: today)
        save(saved)
        return saved
    }
}

@MainActor
public final class InMemoryCalendarPickupStore: CalendarPickupStoring {
    public var state = CalendarPickupState()
    public private(set) var saves = 0
    public private(set) var wipes = 0

    public init() {}

    public func load() -> CalendarPickupState { state }
    public func save(_ state: CalendarPickupState) {
        self.state = state
        saves += 1
    }
    public func clear() {
        state = CalendarPickupState()
        wipes += 1
    }
}

// MARK: - pure rules

/// Section 6.2. A last scan in the future (clock set back) does not block it.
public func calendarAutoScanDue(autoPickup: Bool, permissionGranted: Bool, lastAutoScanAt: Int64?, now: Int64) -> Bool {
    guard autoPickup, permissionGranted else { return false }
    guard let last = lastAutoScanAt else { return true }
    return now < last || now - last >= calendarAutoScanIntervalSeconds
}

extension CalendarFind {
    /// The store key: the n-key, else the r-key, else "id:<id>".
    public var pickupKey: String { nKey ?? rKey ?? "id:\(id)" }

    public var pickupEntry: CalendarPickupEntry { CalendarPickupEntry(id: id, key: pickupKey, date: date) }

    var pendingFind: CalendarPendingFind? {
        guard let carrier, let number else { return nil }
        return CalendarPendingFind(
            id: id, key: pickupKey, flight: flight ?? "\(carrier) \(number)", carrier: carrier, number: number,
            fromIata: from?.iata, toIata: to?.iata, date: date, departTime: departTime
        )
    }
}

/// Section 6.3 steps 1 and 2: upcoming, confident, new finds whose id and key were never seen or dismissed.
/// `manual` (Re-fetch): the user is asking, so a flight that was listed before but never added is offered again.
/// Never one that was dismissed or already waits on the banner.
public func newCalendarFinds(_ finds: [CalendarFind], state: CalendarPickupState, manual: Bool = false) -> [CalendarFind] {
    var ids = Set<String>()
    var keys = Set<String>()
    for e in state.dismissed + state.pending.map(\.entry) + (manual ? [] : state.seen) {
        ids.insert(e.id)
        keys.insert(e.key)
    }
    return finds.filter { f in
        f.kind == .upcoming && f.confidence == .confident && f.state == .new && f.nKey != nil
            && !ids.contains(f.id) && !keys.contains(f.pickupKey)
    }
}

extension CalendarPickupState {
    /// Section 6.3 step 3: an auto scan found `finds`; the new ones go to pending and to seen.
    /// `wasRead`: false when no calendar could be read, which is not a "last checked".
    public func withAutoScan(_ finds: [CalendarFind], now: Int64, manual: Bool = false, wasRead: Bool = true) -> CalendarPickupState {
        let fresh = newCalendarFinds(finds, state: self, manual: manual)
        let known = Set(seen)
        var copy = self
        copy.pending += fresh.compactMap(\.pendingFind)
        copy.seen += fresh.map(\.pickupEntry).filter { !known.contains($0) }
        if wasRead { copy.lastScanAt = now }
        return copy
    }

    /// Waiting entries whose calendar event is still among `finds`, but not at their time any more: the airline moved
    /// the flight, and the entry would track the wrong day. An occurrence of a repeating iPhone event has the same
    /// event, so it counts as moved only when no find has its own id.
    public func withoutMoved(_ finds: [CalendarFind]) -> CalendarPickupState {
        let ids = Set(finds.map(\.id))
        let keys = Set(finds.map(\.pickupKey))
        let events = Set(finds.compactMap { calendarEventIdentity($0.id) })
        var copy = self
        // A new time on the same day, or the same flight kept from another event, keeps the key: not a move.
        copy.pending.removeAll { p in
            !ids.contains(p.id) && !keys.contains(p.key) && calendarEventIdentity(p.id).map(events.contains) == true
        }
        return copy
    }

    /// Section 6.3 step 4: the results screen showed `finds`; they are seen, and their keys leave pending.
    public func withFullScan(_ finds: [CalendarFind], now: Int64, wasRead: Bool = true) -> CalendarPickupState {
        let keys = Set(finds.map(\.pickupKey))
        let seenIds = Set(seen.map(\.id))
        var copy = withoutMoved(finds)
        copy.seen += finds.filter { !seenIds.contains($0.id) }.map(\.pickupEntry)
        copy.pending.removeAll { keys.contains($0.key) }
        if wasRead { copy.lastScanAt = now }
        return copy
    }

    /// Dismiss: never shown again (by id and by key).
    public func dismissing(_ entries: [CalendarPendingFind]) -> CalendarPickupState {
        let ids = Set(entries.map(\.id))
        var copy = self
        copy.dismissed += entries.map(\.entry)
        copy.pending.removeAll { ids.contains($0.id) }
        return copy
    }

    public func withoutPending(_ id: String) -> CalendarPickupState {
        var copy = self
        copy.pending.removeAll { $0.id == id }
        return copy
    }
}

/// Section 6.4: pending entries from today on that are not tracked now. `added`: every flight the user added, archived
/// ones included, which `tracked` leaves out.
public func visibleCalendarBannerEntries(
    _ pending: [CalendarPendingFind], today: LocalDate, tracked: [Flight], added: Set<TrackedKey> = []
) -> [CalendarPendingFind] {
    pending.filter { p in
        p.date >= today && !tracked.contains { $0.matchesCalendar(flight: p.flight, from: p.fromIata, to: p.toIata, date: p.date) }
            && !added.contains(TrackedKey(carrier: p.carrier, number: p.number, date: p.date))
    }
}

extension TrackedKey {
    /// The flight number and date, as `LiveFlightRepository.trackedKeys()` writes them.
    public init(carrier: String, number: String, date: LocalDate) {
        self.init(flightCompact: GmailSuggestions.compact(carrier + number), date: date)
    }
}

extension CalendarFind {
    /// Nil without a flight number.
    var trackedKey: TrackedKey? {
        guard let carrier, let number else { return nil }
        return TrackedKey(carrier: carrier, number: number, date: date)
    }
}

/// The calendar event behind a find id, without the occurrence: "device:ABC" for "device:ABC:1798424400:leg2", and
/// "device:google:x" for "device:google:x:2026-12-28T06:00:00+05:30". Nil for an id of another shape.
func calendarEventIdentity(_ id: String) -> String? {
    var id = Substring(id)
    if let leg = id.range(of: ":leg", options: .backwards), id[leg.upperBound...].allSatisfy(\.isNumber) {
        id = id[..<leg.lowerBound]
    }
    let google = CalendarFlightParser.deviceSourcePrefix + "google:"
    if id.hasPrefix(google) {
        // Google's ids have no colon; its start does.
        return id.dropFirst(google.count).split(separator: ":").first.map { google + $0 }
    }
    guard let colon = id.lastIndex(of: ":"), id.index(after: colon) < id.endIndex,
          id[id.index(after: colon)...].allSatisfy(\.isNumber), id[..<colon].count > CalendarFlightParser.deviceSourcePrefix.count
    else { return nil }
    return String(id[..<colon])
}

// MARK: - the quiet scan

public enum CalendarAutoScanOutcome: Sendable, Equatable {
    /// Not due, no permission, or auto-pickup off: nothing read.
    case skipped
    /// Read and saved; `added` new entries went to pending. `google`: how the connected Google account did.
    case scanned(added: Int, google: GoogleCalendarStatus = .notConnected)
    /// The calendar could not be read (lastAutoScanAt is still set).
    case unreadable
}

/// The quiet scan of section 6.2 / 6.3. One run at a time; never asks for permission and never shows UI.
@MainActor
public final class CalendarAutoPickupModel {
    private let calendar: DeviceCalendarReading
    private let airports: AirportCatalogLoading
    private let flights: FlightRepository
    private let store: CalendarPickupStoring
    private let clock: FlyClock
    private let homeTimeZone: String
    private let trackedKeys: () async -> Set<TrackedKey>
    private let currentUser: () -> String?
    private var running = false

    /// `trackedKeys`: every flight the user added, archived (Passport) ones included, which `flights` leaves out.
    public init(
        calendar: DeviceCalendarReading, airports: AirportCatalogLoading, flights: FlightRepository,
        store: CalendarPickupStoring, clock: FlyClock, homeTimeZone: String,
        currentUser: @escaping () -> String? = { nil },
        trackedKeys: @escaping () async -> Set<TrackedKey> = { [] }
    ) {
        self.calendar = calendar
        self.airports = airports
        self.flights = flights
        self.store = store
        self.clock = clock
        self.homeTimeZone = homeTimeZone
        self.currentUser = currentUser
        self.trackedKeys = trackedKeys
    }

    public func runIfDue(manual: Bool = false) async -> CalendarAutoScanOutcome {
        if running { return .skipped }
        let now = clock.now()
        let epoch = Int64(now.timeIntervalSince1970)
        let state = store.load()
        guard calendar.authorization() == .fullAccess else { return .skipped }
        guard manual || calendarAutoScanDue(
            autoPickup: state.autoPickup, permissionGranted: true,
            lastAutoScanAt: state.lastAutoScanAt, now: epoch
        ) else { return .skipped }
        running = true
        defer { running = false }
        let today = clock.today(tz: homeTimeZone)
        // Before reading, so a kill mid-scan does not make the next start scan again at once.
        store.update(today: today) { $0.lastAutoScanAt = epoch }
        let owner = store.scanOwner
        let read = await calendar.events(from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(366 * 86_400))
        guard case .events(let events, _, let google) = read else { return .unreadable }
        let catalog = await airports.load()
        let tracked = await flights.trackedFlights().map(\.flight)
        let (finds, conflicts) = await Task.detached(priority: .utility) {
            let parser = CalendarFlightParser(catalog: catalog)
            let candidates = events.flatMap(parser.candidates)
            // Detect disagreement before the normal review UI collapses duplicate number/date rows.
            var signatures = [String: Set<String>]()
            for c in candidates {
                guard let flight = parseFlightNumber(c.number), let date = calendarCandidateDate(c),
                      let from = c.from, let to = c.to else { continue }
                let key = calendarNKey(carrier: flight.carrier, number: flight.number, date: date)
                signatures[key, default: []].insert(from.iata + to.iata + c.departLocal)
            }
            let conflicts = Set(signatures.filter { $0.value.count > 1 }.keys)
            return (buildCalendarFinds(candidates, trackedUpcoming: tracked, known: .empty, today: today), conflicts)
        }.value
        let added = await trackedKeys()
        // A sign-out or another Google account while reading: the next user starts clean.
        guard store.scanOwner == owner else { return .skipped }
        let before = Set(store.load().pending.map(\.id))
        let resolved = store.load().resolvedCalendarKeys ?? [:]
        let new = finds.upcoming.filter {
            $0.trackedKey.map(added.contains) != true && resolved[$0.pickupKey] == nil
        }
        let saved = store.update(today: today) {
            $0 = $0.withoutMoved(finds.upcoming).withAutoScan(new, now: epoch, manual: manual, wasRead: read.wasRead)
        }
        if state.automaticTracking == true && saved.automaticTracking == true && read.wasRead {
            let candidates = new.filter {
                $0.issues.isEmpty && !$0.dateInherited && $0.from != nil && $0.to != nil &&
                    !conflicts.contains($0.pickupKey) && SearchWindow.contains($0.date, now: now)
            }
            await resolveFresh(candidates, today: today, tracked: tracked, epoch: epoch)
        }
        return .scanned(added: store.load().pending.filter { !before.contains($0.id) }.count, google: google)
    }
    // Only freshly parsed rows may initiate a write. A pending suggestion alone can be stale.
    private func resolveFresh(_ finds: [CalendarFind], today: LocalDate, tracked: [Flight], epoch: Int64) async {
        let owner = store.scanOwner
        func eligible(_ find: CalendarFind) -> Bool {
            let state = store.load()
            let moved = state.seen.contains { entry in
                guard entry.key != find.pickupKey, state.resolvedCalendarKeys?[entry.key] != nil,
                      let event = calendarEventIdentity(entry.id) else { return false }
                return event == calendarEventIdentity(find.id)
            }
            return !moved && state.automaticOwner == currentUser() && !Task.isCancelled && owner == store.scanOwner && state.autoPickup && state.automaticTracking == true
                && calendar.authorization() == .fullAccess && state.lastAutoScanAt == epoch
                && state.resolvedCalendarKeys?[find.pickupKey] == nil
                && (state.retryAfter?[find.pickupKey] ?? 0) <= epoch
                && !state.dismissed.contains { $0.key == find.pickupKey || $0.id == find.id }
                && find.state == .new && find.confidence == .confident && find.flight != nil
        }
        func issue(_ value: CalendarImportIssue?) {
            guard owner == store.scanOwner else { return }
            store.update(today: today) { $0.importIssue = value }
        }
        issue(nil)
        var queue = [CalendarFind]()
        for find in finds where eligible(find) {
            queue.append(find)
            if queue.count == 10 { break }
        }
        guard !queue.isEmpty else { return }
        guard let quota = await flights.trackingQuota() else { issue(.retry); return }
        var remaining = quota.remaining
        var known = tracked
        for find in queue {
            guard remaining > 0 else { issue(.quota); return }
            guard eligible(find), let number = find.flight else { return }
            let key = find.pickupKey
            func record(imported: Bool) {
                store.update(today: today) {
                    if $0.resolvedCalendarKeys == nil { $0.resolvedCalendarKeys = [:] }
                    $0.resolvedCalendarKeys?[key] = find.date.iso
                    $0.retryAfter?[key] = nil
                    if imported { $0.importedCount = ($0.importedCount ?? 0) + 1 }
                }
            }
            let result = await flights.search(flightText: number, date: find.date)
            guard eligible(find) else { return }
            switch result {
            case .found(let legs):
                let matches = legs.filter {
                    $0.flightDate == find.date && $0.depIata == find.from?.iata && $0.arrIata == find.to?.iata
                        && $0.designator == number
                }
                guard matches.count == 1, let leg = matches.first,
                      [.scheduled, .checkIn, .boarding].contains(leg.status),
                      let departure = leg.schedDep, departure > clock.now(),
                      find.departTime == nil || find.departTime == FlightTimeFormat.time(departure, tz: find.from?.tz)
                else { issue(.review); record(imported: false); continue }
                if known.contains(where: { $0.id == leg.id || ($0.depIata == leg.depIata &&
                    $0.arrIata == leg.arrIata && $0.schedDep == departure) }) {
                    record(imported: false)
                    continue
                }
                var extras = TrackExtras(source: .calendar)
                extras.restoreArchived = false
                let outcome = await flights.track(flightId: leg.id, extras: extras)
                guard owner == store.scanOwner, currentUser() == store.load().automaticOwner else { return }
                switch outcome {
                case .tracked:
                    remaining -= 1
                    record(imported: true)
                case .alreadyTracked: record(imported: false)
                case .trackingLimitReached: issue(.quota); return
                default: issue(.retry); return
                }
                known.append(leg)
                store.update(today: today) { $0.pending.removeAll { $0.key == key } }
            case .badInput: record(imported: false)
            case .notFound, .providerError, .providerBudget, .rateLimited:
                store.update(today: today) {
                    $0.retryAfter = ($0.retryAfter ?? [:]).filter { $0.value > epoch }
                    $0.retryAfter?[key] = epoch + 86_400
                }
                if case .notFound = result { continue }
                issue(.retry)
                return
            default: issue(.retry); return
            }
        }
    }
}

/// iOS permits one pending app refresh across both import sources.
public enum ImportRefreshPlan {
    public static func delay(calendar: Bool, gmail: Bool) -> TimeInterval? {
        if calendar { return 1800 }
        return gmail ? TimeInterval(GmailNotice.appOpenThrottleSeconds) : nil
    }

    public static func calendarEnabled(_ state: CalendarPickupState) -> Bool {
        state.autoPickup && state.automaticTracking == true && state.automaticOwner != nil
    }
}
