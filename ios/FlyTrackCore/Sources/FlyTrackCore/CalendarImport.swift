import Foundation

// Calendar import ("Find my flights", docs/CALENDAR_IMPORT_V2_CONTRACTS.md, which upgrades P3 A3): free for everyone.
// Scans one year back and one year ahead of the device calendar. Upcoming flights use the normal search-and-track
// path with `source = 'calendar'`; past flights go to the server logbook with no provider call. Same rules as
// Android's CalendarFinds.kt / CalendarImportViewModel.kt. The EventKit reader lives in the app (`DeviceCalendar`).

/// The time zone the import falls back to for dates when the origin is unknown.
public let calendarHomeZone = "Asia/Kolkata"

/// The local departure date: from the stated departure time, else the all-day date, else the start instant.
public func calendarCandidateDate(_ c: CalendarCandidate) -> LocalDate? {
    if c.departLocal.utf16.count >= 10 { return LocalDate.parse((c.departLocal as NSString).substring(to: 10)) }
    if let day = c.allDayDate { return LocalDate.parse(day) }
    guard let start = c.startInstant else { return nil }
    let zone = c.from?.tz ?? calendarHomeZone
    guard TimeZone(identifier: zone) != nil else { return nil }
    return FlightTimeFormat.localDate(start, tz: zone)
}

extension Flight {
    /// Same flight number and date, or (without a number) same departure airport, date and, when given, arrival.
    func matchesCalendar(flight: String?, from: String?, to: String?, date: LocalDate) -> Bool {
        if flightDate != date { return false }
        if let flight { return designator == flight }
        guard let from else { return false }
        return depIata == from && (to == nil || arrIata == to)
    }
}

// MARK: - device port

/// EventKit's authorization, reduced to what the screen needs.
public enum CalendarAuthorization: Sendable, Equatable {
    /// Never asked: the intro explains, and the request comes only on "Scan my calendar" (contract: on tap).
    case notDetermined
    case fullAccess
    /// Write-only access (iOS 17+) cannot read events: treated like a refusal, Settings can change it.
    case writeOnly
    case denied
    /// Screen Time or a profile blocks calendars.
    case restricted
}

public enum DeviceCalendarRead: Sendable, Equatable {
    /// `truncated`: the reader stopped at its cap. `google`: how the connected Google account did (`CombinedCalendar`).
    case events([CalendarEvent], truncated: Bool, google: GoogleCalendarStatus = .notConnected)
    case noPermission
    case unavailable

    /// False when Google failed and the iPhone gave nothing either: nobody's calendar was checked.
    var wasRead: Bool {
        guard case .events(let events, _, let google) = self else { return false }
        return !events.isEmpty || google == .ok || google == .notConnected
    }
}

@MainActor
public protocol DeviceCalendarReading: AnyObject {
    func authorization() -> CalendarAuthorization
    /// Asks for full access (the system prompt). True when granted.
    func requestFullAccess() async -> Bool
    /// Events overlapping [from, to), recurring events expanded, ids unique per occurrence.
    func events(from: Date, to: Date) async -> DeviceCalendarRead
}


// MARK: - screen model

/// Where a bulk run is (section 5.3).
public struct CalendarRunProgress: Hashable, Sendable {
    public enum Stage: Hashable, Sendable {
        /// "Adding past flights to your Passport…" (one call per 200).
        case past
        /// "Adding your flights…", `done` of `total`.
        case upcoming
    }

    public var stage: Stage
    public var done: Int
    public var total: Int

    public init(stage: Stage, done: Int, total: Int) {
        self.stage = stage
        self.done = done
        self.total = total
    }

    public var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
}

/// The finish state (section 5.5).
public struct CalendarFinish: Hashable, Sendable {
    public var counts: CalendarFinishCounts
    /// From `my_passport(null)` after the run; nil while loading or when it failed (the teaser hides).
    public var teaser: CalendarPassportTeaser?

    public init(counts: CalendarFinishCounts, teaser: CalendarPassportTeaser? = nil) {
        self.counts = counts
        self.teaser = teaser
    }
}

/// The results screen: the two lists, the live row statuses, the run and the finish.
public struct CalendarResults: Hashable, Sendable {
    public var finds: CalendarFinds
    public var eventsRead: Int
    public var truncated: Bool
    /// How the connected Google account did in this scan.
    public var google: GoogleCalendarStatus
    /// Row status by find id, kept after a run ("Review the rest").
    public var statuses: [String: CalendarRowStatus]
    /// Non-nil while a run is going.
    public var run: CalendarRunProgress?
    /// Stop was tapped: the run ends after the current row.
    public var stopping: Bool
    /// Non-nil: the finish state replaces the list.
    public var finish: CalendarFinish?

    public init(
        finds: CalendarFinds, eventsRead: Int, truncated: Bool, google: GoogleCalendarStatus = .notConnected,
        statuses: [String: CalendarRowStatus] = [:], run: CalendarRunProgress? = nil, stopping: Bool = false, finish: CalendarFinish? = nil
    ) {
        self.finds = finds
        self.eventsRead = eventsRead
        self.truncated = truncated
        self.google = google
        self.statuses = statuses
        self.run = run
        self.stopping = stopping
        self.finish = finish
    }

    public var isRunning: Bool { run != nil }

    /// The row has a checkbox: new, not lacking details, and not finished or waiting for a pick.
    public func isSelectable(_ find: CalendarFind) -> Bool {
        guard find.isSelectable else { return false }
        guard let status = statuses[find.id] else { return true }
        return !status.isDone && !status.needsPick && status != .failedPast
    }

    public var selectedUpcoming: [CalendarFind] { finds.upcoming.filter { $0.selected && isSelectable($0) } }
    public var selectedPast: [CalendarFind] { finds.past.filter { $0.selected && isSelectable($0) } }

    public var primaryAction: CalendarPrimaryAction {
        CalendarPrimaryAction(upcoming: selectedUpcoming.count, past: selectedPast.count)
    }

    /// More upcoming rows are selected than one run tracks.
    public var showsCapNote: Bool { selectedUpcoming.count > calendarMaxTrackPerRun }

    /// What tapping a row opens: a row waiting for a pick opens Add flight by number; a row lacking details opens its
    /// action (section 3.5). Nil when the row is not tappable.
    public func tapPrefill(_ find: CalendarFind) -> AddFlightPrefill? {
        if find.state != .new { return nil }
        if let status = statuses[find.id], status.needsPick { return find.upcomingRow?.numberPrefill }
        if find.confidence == .needsDetails { return find.action.prefill }
        return nil
    }
}

public enum CalendarImportState: Equatable, Sendable {
    /// Nothing read yet: the explainer and "Find my flights" (which asks for access).
    case intro
    /// The user said no (or only write access, or restricted): only Settings can change it now.
    case permissionDenied(restricted: Bool)
    case scanning
    case results(CalendarResults)
    case unavailable
}

/// "Find my flights" on iOS: free for everyone (calendar import v2).
@MainActor
public final class CalendarImportModel {
    /// The reader's window: from now − 366 days to now + 366 days (finds are then kept within ±365 days of today).
    public static let scanDays = 366

    public private(set) var state: CalendarImportState = .intro
    public var onChange: ((CalendarImportState) -> Void)?

    private let calendar: DeviceCalendarReading
    private let airports: AirportCatalogLoading
    private let flights: FlightRepository
    private let logbook: LogbookRepository
    private let passport: PassportSource?
    private let pickup: CalendarPickupStoring?
    private let clock: FlyClock
    private let homeTimeZone: String
    private let runner: CalendarBulkRunner
    private let trackedKeys: () async -> Set<TrackedKey>
    private var stopRequested = false

    public init(
        calendar: DeviceCalendarReading, airports: AirportCatalogLoading, flights: FlightRepository,
        logbook: LogbookRepository, passport: PassportSource? = nil, pickup: CalendarPickupStoring? = nil,
        clock: FlyClock, homeTimeZone: String, trackedKeys: @escaping () async -> Set<TrackedKey> = { [] }
    ) {
        self.trackedKeys = trackedKeys
        self.calendar = calendar
        self.airports = airports
        self.flights = flights
        self.logbook = logbook
        self.passport = passport
        self.pickup = pickup
        self.clock = clock
        self.homeTimeZone = homeTimeZone
        runner = CalendarBulkRunner(flights: flights, logbook: logbook)
    }

    /// On open: with access already granted, scan at once; otherwise show the explainer (no prompt before the tap).
    public func start() async {
        switch calendar.authorization() {
        case .fullAccess:
            await scan()
        case .notDetermined:
            set(.intro)
        case .writeOnly, .denied:
            set(.permissionDenied(restricted: false))
        case .restricted:
            set(.permissionDenied(restricted: true))
        }
    }

    /// "Find my flights": asks for full access when it was never asked, then scans.
    public func scanTapped() async {
        if case .scanning = state { return }
        switch calendar.authorization() {
        case .fullAccess:
            await scan()
        case .notDetermined:
            if await calendar.requestFullAccess() {
                await scan()
            } else {
                set(.permissionDenied(restricted: false))
            }
        case .writeOnly, .denied:
            set(.permissionDenied(restricted: false))
        case .restricted:
            set(.permissionDenied(restricted: true))
        }
    }

    /// Back in the foreground (for example from iOS Settings, where the user turned calendar access on): when the
    /// screen still shows the explainer or the "access is off" state and access is now granted, scan. Never asks.
    public func recheckAccess() async {
        switch state {
        case .intro, .permissionDenied: break
        case .scanning, .results, .unavailable: return
        }
        guard calendar.authorization() == .fullAccess else { return }
        await scan()
    }

    public func scan() async {
        if case .scanning = state { return }
        if case .results(let r) = state, r.isRunning { return }
        set(.scanning)
        let now = clock.now()
        let owner = pickup?.scanOwner
        let span = Double(Self.scanDays) * 86_400
        let read = await calendar.events(from: now.addingTimeInterval(-span), to: now.addingTimeInterval(span))
        switch read {
        case .noPermission:
            set(.permissionDenied(restricted: false))
        case .unavailable:
            set(.unavailable)
        case .events(let events, let truncated, let google):
            let catalog = await airports.load()
            let tracked = await flights.trackedFlights().map(\.flight)
            let today = clock.today(tz: homeTimeZone)
            // Parse off the main actor while `my_logbook()` loads.
            let parse = Task.detached(priority: .userInitiated) {
                let parser = CalendarFlightParser(catalog: catalog)
                return buildCalendarFinds(events.flatMap(parser.candidates), trackedUpcoming: tracked, known: .empty, today: today)
            }
            let known = await logbook.myLogbook().value?.known ?? .empty
            let finds = await parse.value.withKnown(known).withAdded(await trackedKeys(), today: today)
            // Signed out, or another Google account, while reading: these flights belong to nobody here now.
            guard pickup?.scanOwner == owner else {
                set(.intro)
                return
            }
            pickup?.update(today: today) { $0 = $0.withFullScan(finds.all, now: Int64(now.timeIntervalSince1970), wasRead: read.wasRead) }
            set(.results(CalendarResults(finds: finds, eventsRead: events.count, truncated: truncated, google: google)))
        }
    }

    /// Back on screen (e.g. after a row was added in Add flight): marks newly tracked flights.
    public func refreshTracked() async {
        guard case .results(let before) = state, !before.isRunning else { return }
        let tracked = await flights.trackedFlights().map(\.flight)
        mutate { r in
            r.finds = r.finds.withTracked(tracked)
            for f in r.finds.upcoming where f.state == .tracked {
                if r.statuses[f.id]?.needsPick == true { r.statuses[f.id] = nil }
            }
        }
    }

    // MARK: selection

    public func toggle(_ id: String) {
        mutate { r in
            guard !r.isRunning else { return }
            let rules = r
            if let i = r.finds.upcoming.firstIndex(where: { $0.id == id }), rules.isSelectable(r.finds.upcoming[i]) {
                r.finds.upcoming[i].selected.toggle()
            }
            if let i = r.finds.past.firstIndex(where: { $0.id == id }), rules.isSelectable(r.finds.past[i]) {
                r.finds.past[i].selected.toggle()
            }
        }
    }

    /// "Select all" / "Unselect all" of one list (selectable rows only).
    public func setAll(_ kind: CalendarFindKind, selected: Bool) {
        mutate { r in
            guard !r.isRunning else { return }
            let rules = r
            let change: (CalendarFind) -> CalendarFind = { f in
                guard rules.isSelectable(f) else { return f }
                var c = f
                c.selected = selected
                return c
            }
            switch kind {
            case .upcoming: r.finds.upcoming = r.finds.upcoming.map(change)
            case .past: r.finds.past = r.finds.past.map(change)
            }
        }
    }

    // MARK: bulk run

    /// The primary button: past finds first, then up to 20 upcoming, then the finish state.
    public func addSelected() async {
        guard case .results(let start) = state, !start.isRunning, start.finish == nil else { return }
        let past = start.selectedPast
        stopRequested = false
        var runStatuses: [String: CalendarRowStatus] = [:]
        let apply: (String, CalendarRowStatus) -> Void = { [weak self] id, status in
            if status != .searching { runStatuses[id] = status }
            self?.setStatus(id, status)
        }
        if !past.isEmpty {
            mutate { r in
                r.run = CalendarRunProgress(stage: .past, done: 0, total: past.count)
                r.stopping = false
            }
            await runner.addPast(past, onStatus: apply)
        }
        if case .results(let afterPast) = state, !afterPast.selectedUpcoming.isEmpty, !stopRequested {
            // Rows tracked meanwhile (another screen, another device) are skipped.
            let tracked = await flights.trackedFlights().map(\.flight)
            mutate { r in r.finds = r.finds.withTracked(tracked) }
            if case .results(let fresh) = state {
                let rows = fresh.selectedUpcoming.sorted(by: calendarUpcomingOrder).prefix(calendarMaxTrackPerRun).compactMap(\.upcomingRow)
                mutate { r in
                    r.run = CalendarRunProgress(stage: .upcoming, done: 0, total: rows.count)
                }
                await runner.trackUpcoming(
                    rows,
                    shouldStop: { [weak self] in self?.stopRequested ?? true },
                    onProgress: { [weak self] done, total in
                        self?.mutate { r in r.run = CalendarRunProgress(stage: .upcoming, done: done, total: total) }
                    },
                    onStatus: apply
                )
            }
        }
        let counts = CalendarFinishCounts(statuses: runStatuses.values)
        mutate { r in
            r.run = nil
            r.stopping = false
            r.finish = CalendarFinish(counts: counts)
        }
        stopRequested = false
        guard let passport else { return }
        if case .passport(let p) = await passport.passport(year: nil) {
            mutate { r in
                guard r.finish != nil else { return }
                r.finish?.teaser = CalendarPassportTeaser(p)
            }
        }
    }

    /// "Stop": the run ends after the current row; rows not reached keep their earlier state, still selected.
    public func stop() {
        guard case .results(let r) = state, r.isRunning else { return }
        stopRequested = true
        mutate { $0.stopping = true }
    }

    /// "Review the rest": back to the list, statuses kept.
    public func reviewRest() {
        mutate { $0.finish = nil }
    }

    private func setStatus(_ id: String, _ status: CalendarRowStatus) {
        mutate { r in
            r.statuses[id] = status
            let deselect = status.isDone || status.needsPick || status == .failedPast
            guard deselect else { return }
            if let i = r.finds.upcoming.firstIndex(where: { $0.id == id }) { r.finds.upcoming[i].selected = false }
            if let i = r.finds.past.firstIndex(where: { $0.id == id }) { r.finds.past[i].selected = false }
        }
    }

    private func mutate(_ change: (inout CalendarResults) -> Void) {
        guard case .results(var r) = state else { return }
        change(&r)
        set(.results(r))
    }

    private func set(_ next: CalendarImportState) {
        state = next
        onChange?(next)
    }
}
