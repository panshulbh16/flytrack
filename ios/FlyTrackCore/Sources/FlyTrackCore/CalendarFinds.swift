import Foundation

// Calendar import v2 ("Find my flights"): from parser candidates to the rows the results screen lists
// (docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 3), and the auto-pick of a search result (section 5.4).
// Pure; the same rules as Android's CalendarFinds.kt / CalendarBulk.kt. Finds hold parsed fields only, never event text.

/// Finds are kept from today − 365 days to today + 365 days (section 2).
public let calendarWindowDays = 365

public enum CalendarFindKind: String, Sendable, Equatable {
    case upcoming, past
}

public enum CalendarFindConfidence: String, Sendable, Equatable {
    /// Preselected.
    case confident
    /// Selectable, not preselected ("Check the details before adding").
    case unsure
    /// Not selectable; the row may open Add flight (`CalendarFind.action`).
    case needsDetails
}

public enum CalendarFindState: String, Sendable, Equatable {
    case new, tracked, inPassport
}

/// What tapping a row opens (section 3.5).
public enum CalendarFindAction: Hashable, Sendable {
    /// Add flight, flight-number tab, prefilled; source calendar.
    case byNumber(flight: String, date: LocalDate)
    /// Add flight, "By route" tab from `from` (and `to` when known); source calendar.
    case byRoute(from: String, to: String?, date: LocalDate)
    /// Add flight in past mode (P3 B6) with the number and date: the user's own single past search.
    case pastByNumber(flight: String, date: LocalDate)
    /// Nothing to open.
    case nothing

    /// What Add flight opens with; nil for `.nothing`.
    public var prefill: AddFlightPrefill? {
        switch self {
        case .byNumber(let flight, let date):
            return AddFlightPrefill(flight: flight, date: date.iso, source: .calendar)
        case .byRoute(let from, let to, let date):
            return AddFlightPrefill(date: date.iso, source: .calendar, routeFrom: from, routeTo: to)
        case .pastByNumber(let flight, let date):
            return AddFlightPrefill(flight: flight, date: date.iso, source: .calendar, past: true)
        case .nothing:
            return nil
        }
    }
}

/// One row of the results screen.
public struct CalendarFind: Hashable, Sendable, Identifiable {
    /// The parser's source id: per device, never sent to the server.
    public var id: String
    public var kind: CalendarFindKind
    /// "6E 2341", nil when the event names no flight number.
    public var flight: String?
    public var carrier: String?
    public var number: String?
    public var from: CatalogAirport?
    public var to: CatalogAirport?
    public var date: LocalDate
    /// A split leg that took the first leg's date.
    public var dateInherited: Bool
    /// "06:00" at the departure airport, when the event states it.
    public var departTime: String?
    public var issues: [CalendarReviewIssue]
    public var leg: Int?
    public var legCount: Int?
    public var confidence: CalendarFindConfidence
    public var state: CalendarFindState
    public var selected: Bool
    public var action: CalendarFindAction

    public init(
        id: String, kind: CalendarFindKind, flight: String?, carrier: String?, number: String?, from: CatalogAirport?,
        to: CatalogAirport?, date: LocalDate, dateInherited: Bool, departTime: String?, issues: [CalendarReviewIssue],
        leg: Int?, legCount: Int?, confidence: CalendarFindConfidence, state: CalendarFindState, selected: Bool,
        action: CalendarFindAction
    ) {
        self.id = id
        self.kind = kind
        self.flight = flight
        self.carrier = carrier
        self.number = number
        self.from = from
        self.to = to
        self.date = date
        self.dateInherited = dateInherited
        self.departTime = departTime
        self.issues = issues
        self.leg = leg
        self.legCount = legCount
        self.confidence = confidence
        self.state = state
        self.selected = selected
        self.action = action
    }

    public var isNumbered: Bool { carrier != nil && number != nil }

    public var routeOk: Bool {
        guard let from, let to else { return false }
        return from.iata != to.iata
    }

    /// `n:6E2341:2026-12-12`, nil when unnumbered.
    public var nKey: String? {
        guard let carrier, let number else { return nil }
        return calendarNKey(carrier: carrier, number: number, date: date)
    }

    /// `r:DEL-BOM:2026-12-12`, nil unless both airports are known.
    public var rKey: String? {
        guard let from, let to else { return nil }
        return calendarRKey(dep: from.iata, arr: to.iata, date: date)
    }

    /// A row the user can tick: new and not lacking details.
    public var isSelectable: Bool { state == .new && confidence != .needsDetails }
}

public struct CalendarFinds: Hashable, Sendable {
    public var upcoming: [CalendarFind]
    public var past: [CalendarFind]

    public init(upcoming: [CalendarFind] = [], past: [CalendarFind] = []) {
        self.upcoming = upcoming
        self.past = past
    }

    public var isEmpty: Bool { upcoming.isEmpty && past.isEmpty }
    public var all: [CalendarFind] { upcoming + past }
}

/// What the logbook and the tracked flights already hold (`my_logbook().known`, section 4.4).
public struct LogbookKnown: Hashable, Sendable {
    public var n: Set<String>
    public var rAny: Set<String>
    public var rUnnumbered: Set<String>

    public init(n: Set<String> = [], rAny: Set<String> = [], rUnnumbered: Set<String> = []) {
        self.n = n
        self.rAny = rAny
        self.rUnnumbered = rUnnumbered
    }

    public static let empty = LogbookKnown()
}

public func calendarNKey(carrier: String, number: String, date: LocalDate) -> String {
    "n:\(carrier.uppercased())\(number.uppercased()):\(date.iso)"
}

public func calendarRKey(dep: String, arr: String, date: LocalDate) -> String {
    "r:\(dep.uppercased())-\(arr.uppercased()):\(date.iso)"
}

/// A candidate plus the fields the build steps need.
private struct PreparedCandidate {
    var c: CalendarCandidate
    var date: LocalDate
    var inherited: Bool
    var number: FlightNumber?
    var departTime: String?

    var rKey: String? {
        guard let from = c.from, let to = c.to else { return nil }
        return calendarRKey(dep: from.iata, arr: to.iata, date: date)
    }
}

/// "06:00" from the parser's "2026-12-12T06:00" (v1 rule).
func calendarDepartTime(_ departLocal: String) -> String? {
    guard departLocal.utf16.count >= 16 else { return nil }
    return (departLocal as NSString).substring(with: NSRange(location: 11, length: 5))
}

/// Section 3.2: `candidates` (already split into legs) to the upcoming and past finds. `trackedUpcoming` are the
/// non-archived tracked flights; `known` comes from `my_logbook()` (empty when it failed). `today` is the local date
/// in the home time zone.
public func buildCalendarFinds(
    _ candidates: [CalendarCandidate], trackedUpcoming: [Flight], known: LogbookKnown, today: LocalDate
) -> CalendarFinds {
    let first = today.adding(days: -calendarWindowDays)
    let last = today.adding(days: calendarWindowDays)
    var ownDates: [String: LocalDate] = [:]
    for c in candidates {
        if let d = calendarCandidateDate(c) { ownDates[c.sourceId] = d }
    }
    var prepared: [PreparedCandidate] = []
    for c in candidates {
        let parsed = c.number.isEmpty ? nil : parseFlightNumber(c.number)
        // Step 1: a "Flight" reminder with no number and no airport is not worth a row.
        if parsed == nil && c.from == nil && c.to == nil { continue }
        // Step 2: the date, inherited from leg 1 of the same event for later legs.
        var inherited = false
        var date = ownDates[c.sourceId]
        if date == nil, let leg = c.leg, leg > 1, let range = c.sourceId.range(of: ":leg", options: .backwards) {
            let prefix = String(c.sourceId[..<range.lowerBound])
            if let firstLeg = ownDates["\(prefix):leg1"] {
                date = firstLeg
                inherited = true
            }
        }
        guard let date else { continue }
        // Step 3: the window.
        if date < first || date > last { continue }
        prepared.append(PreparedCandidate(c: c, date: date, inherited: inherited, number: parsed, departTime: calendarDepartTime(c.departLocal)))
    }
    // Both passes read the candidates in the upcoming order (3.6), so both platforms keep the same row.
    prepared.sort { l, r in
        if l.date != r.date { return l.date < r.date }
        let lt = l.departTime ?? "99:99"
        let rt = r.departTime ?? "99:99"
        if lt != rt { return lt < rt }
        return l.c.sourceId < r.c.sourceId
    }

    // Step 4: the "same flight" rule, numbered rows first so they beat unnumbered ones.
    var kept: [PreparedCandidate] = []
    var nKeys = Set<String>()
    for p in prepared {
        guard let n = p.number else { continue }
        if nKeys.insert(calendarNKey(carrier: n.carrier, number: n.number, date: p.date)).inserted { kept.append(p) }
    }
    var rKeys = Set(kept.compactMap(\.rKey))
    for p in prepared where p.number == nil {
        if let r = p.rKey {
            if rKeys.insert(r).inserted { kept.append(p) }
        } else {
            // Only one airport: never dropped in this step.
            kept.append(p)
        }
    }

    let finds = kept.map { calendarFind($0, today: today, tracked: trackedUpcoming, known: known) }
    return CalendarFinds(
        upcoming: finds.filter { $0.kind == .upcoming }.sorted(by: calendarUpcomingOrder),
        past: finds.filter { $0.kind == .past }.sorted(by: calendarPastOrder)
    )
}

/// Upcoming: date ascending, then time ascending (missing = "99:99"), then id.
public func calendarUpcomingOrder(_ l: CalendarFind, _ r: CalendarFind) -> Bool {
    if l.date != r.date { return l.date < r.date }
    let lt = l.departTime ?? "99:99"
    let rt = r.departTime ?? "99:99"
    if lt != rt { return lt < rt }
    return l.id < r.id
}

/// Past: date descending, then time descending (missing = "00:00"), then id.
public func calendarPastOrder(_ l: CalendarFind, _ r: CalendarFind) -> Bool {
    if l.date != r.date { return l.date > r.date }
    let lt = l.departTime ?? "00:00"
    let rt = r.departTime ?? "00:00"
    if lt != rt { return lt > rt }
    return l.id < r.id
}

private func calendarFind(_ p: PreparedCandidate, today: LocalDate, tracked: [Flight], known: LogbookKnown) -> CalendarFind {
    let c = p.c
    let kind: CalendarFindKind = p.date < today ? .past : .upcoming
    let flight = p.number?.display
    let routeOk = c.from != nil && c.to != nil && c.from?.iata != c.to?.iata
    let clean = !c.issues.contains(.conflict) && !c.issues.contains(.sameAirport) && !p.inherited
    let confidence: CalendarFindConfidence
    switch kind {
    case .upcoming:
        confidence = flight == nil ? .needsDetails : (clean ? .confident : .unsure)
    case .past:
        confidence = !routeOk ? .needsDetails : (clean ? .confident : .unsure)
    }
    let state: CalendarFindState
    switch kind {
    case .upcoming:
        let hit = tracked.contains { $0.matchesCalendar(flight: flight, from: c.from?.iata, to: c.to?.iata, date: p.date) }
        state = hit ? .tracked : .new
    case .past:
        let n = p.number.map { calendarNKey(carrier: $0.carrier, number: $0.number, date: p.date) }
        state = calendarInPassport(nKey: n, rKey: p.rKey, routeOk: routeOk, known: known) ? .inPassport : .new
    }
    let action: CalendarFindAction
    switch kind {
    case .upcoming:
        if let flight {
            action = .byNumber(flight: flight, date: p.date)
        } else if let from = c.from {
            action = .byRoute(from: from.iata, to: c.to.flatMap { $0.iata == from.iata ? nil : $0.iata }, date: p.date)
        } else {
            action = .nothing
        }
    case .past:
        if !routeOk, let flight {
            action = .pastByNumber(flight: flight, date: p.date)
        } else {
            action = .nothing
        }
    }
    return CalendarFind(
        id: c.sourceId,
        kind: kind,
        flight: flight,
        carrier: p.number?.carrier,
        number: p.number?.number,
        from: c.from,
        to: c.to,
        date: p.date,
        dateInherited: p.inherited,
        departTime: p.departTime,
        issues: c.issues,
        leg: c.leg,
        legCount: c.legCount,
        confidence: confidence,
        state: state,
        selected: state == .new && confidence == .confident,
        action: action
    )
}

/// Section 3.4, past finds: the same flight (1.1) as something `my_logbook().known` lists.
func calendarInPassport(nKey: String?, rKey: String?, routeOk: Bool, known: LogbookKnown) -> Bool {
    if let nKey {
        return known.n.contains(nKey) || (rKey.map { known.rUnnumbered.contains($0) } ?? false)
    }
    guard routeOk, let rKey else { return false }
    return known.rAny.contains(rKey)
}

extension CalendarFinds {
    /// Re-checks the TRACKED state of new upcoming finds (back from Add flight, before a run).
    public func withTracked(_ tracked: [Flight]) -> CalendarFinds {
        var copy = self
        copy.upcoming = upcoming.map { f in
            guard f.state == .new else { return f }
            let hit = tracked.contains { $0.matchesCalendar(flight: f.flight, from: f.from?.iata, to: f.to?.iata, date: f.date) }
            guard hit else { return f }
            var t = f
            t.state = .tracked
            t.selected = false
            return t
        }
        return copy
    }

    /// Today's finds the user already added and archived (Air Time counts them), which `withTracked` cannot see.
    /// A later flight they archived (hid) stays new, so Track can bring it back.
    public func withAdded(_ added: Set<TrackedKey>, today: LocalDate) -> CalendarFinds {
        if added.isEmpty { return self }
        var copy = self
        copy.upcoming = upcoming.map { f in
            guard f.state == .new, f.date <= today, f.trackedKey.map(added.contains) == true else { return f }
            var t = f
            t.state = .inPassport
            t.selected = false
            return t
        }
        return copy
    }

    /// Re-applies the past state with `known`.
    public func withKnown(_ known: LogbookKnown) -> CalendarFinds {
        if known == .empty { return self }
        var copy = self
        copy.past = past.map { f in
            guard f.state == .new, calendarInPassport(nKey: f.nKey, rKey: f.rKey, routeOk: f.routeOk, known: known) else { return f }
            var t = f
            t.state = .inPassport
            t.selected = false
            return t
        }
        return copy
    }
}

// MARK: - auto-pick (section 5.4)

/// The leg of a search result that is the calendar's flight, or nil when the user must pick. Legs on the calendar's
/// date first; then one leg, or the leg from the calendar's departure airport (and arrival).
public func pickCalendarLeg(_ legs: [Flight], date: LocalDate, fromIata: String?, toIata: String?) -> Flight? {
    if legs.isEmpty { return nil }
    let onDay = legs.filter { $0.flightDate == date }
    let sameDay = onDay.isEmpty ? legs : onDay
    if sameDay.count == 1 { return sameDay[0] }
    if let fromIata {
        let byFrom = sameDay.filter { $0.depIata == fromIata }
        if byFrom.count == 1 { return byFrom[0] }
        if byFrom.count > 1, let toIata {
            let byRoute = byFrom.filter { $0.arrIata == toIata }
            if byRoute.count == 1 { return byRoute[0] }
        }
    }
    return nil
}

public func pickCalendarLeg(_ legs: [Flight], find: CalendarFind) -> Flight? {
    pickCalendarLeg(legs, date: find.date, fromIata: find.from?.iata, toIata: find.to?.iata)
}
