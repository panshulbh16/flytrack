import Foundation

// The Flight log (docs/AIR_TIME_SPEC.md section 3): every past flight of the account, from `my_past_flights`
// (migration 42). The server sorts, searches, groups and counts; this file reads its pages and holds the list state.

// MARK: - sort

/// `p_sort`.
public enum FlightLogSort: String, CaseIterable, Sendable, Equatable {
    case dateDesc = "date_desc"
    case dateAsc = "date_asc"
    case from
    case to
    case airline
    case plane
    case reg

    public static func fromWire(_ value: String?) -> FlightLogSort {
        value.flatMap(FlightLogSort.init(rawValue:)) ?? .dateDesc
    }

    /// The chip that shows this sort as selected.
    public var chip: FlightLogSortChip {
        switch self {
        case .dateDesc, .dateAsc: return .date
        case .from: return .from
        case .to: return .to
        case .airline: return .airline
        case .plane: return .plane
        case .reg: return .reg
        }
    }

    /// The group header is a year.
    public var groupsByYear: Bool { self == .dateDesc || self == .dateAsc }
}

/// The sort chips, in display order. Date has two directions.
public enum FlightLogSortChip: String, CaseIterable, Sendable, Equatable {
    case date, from, to, airline, plane, reg
}

/// Tapping the selected Date chip flips its direction; Date from another chip starts newest first; any other chip
/// gives its own key.
public func nextSort(_ current: FlightLogSort, tapped: FlightLogSortChip) -> FlightLogSort {
    switch tapped {
    case .date:
        return current == .dateDesc ? .dateAsc : .dateDesc
    case .from: return .from
    case .to: return .to
    case .airline: return .airline
    case .plane: return .plane
    case .reg: return .reg
    }
}

// MARK: - wire models (section 8.3)

public enum PastFlightOrigin: String, Sendable, Equatable {
    /// A flight the user tracked: opens the flight detail.
    case tracked
    /// Added from the calendar: no detail.
    case calendar
}

/// One row of `my_past_flights`.
public struct PastFlight: Hashable, Sendable, Identifiable {
    /// "t:<flight id>" or "l:<logbook id>": stable, the list key.
    public var id: String
    public var src: PastFlightOrigin
    public var flightId: String?
    public var logbookId: String?
    /// Nil together with `number` for a calendar flight without a number.
    public var carrier: String?
    public var number: String?
    public var airlineName: String?
    public var date: LocalDate?
    public var dep: String
    public var arr: String
    public var depCity: String?
    public var arrCity: String?
    public var depCountry: String?
    public var arrCountry: String?
    public var distanceKm: Int?
    public var aircraftModel: String?
    public var aircraftReg: String?
    /// Arrival delay in minutes; negative when early, nil when not known.
    public var arrDelayMin: Int?
    /// The group this row belongs to under the answer's sort ("" = not known).
    public var group: String

    public init(
        id: String, src: PastFlightOrigin, flightId: String? = nil, logbookId: String? = nil, carrier: String? = nil,
        number: String? = nil, airlineName: String? = nil, date: LocalDate? = nil, dep: String, arr: String,
        depCity: String? = nil, arrCity: String? = nil, depCountry: String? = nil, arrCountry: String? = nil,
        distanceKm: Int? = nil, aircraftModel: String? = nil, aircraftReg: String? = nil, arrDelayMin: Int? = nil,
        group: String = ""
    ) {
        self.id = id
        self.src = src
        self.flightId = flightId
        self.logbookId = logbookId
        self.carrier = carrier
        self.number = number
        self.airlineName = airlineName
        self.date = date
        self.dep = dep
        self.arr = arr
        self.depCity = depCity
        self.arrCity = arrCity
        self.depCountry = depCountry
        self.arrCountry = arrCountry
        self.distanceKm = distanceKm
        self.aircraftModel = aircraftModel
        self.aircraftReg = aircraftReg
        self.arrDelayMin = arrDelayMin
        self.group = group
    }

    /// "6E 1248"; nil for a flight without a number.
    public var flightLabel: String? {
        guard let carrier, let number, !carrier.isEmpty, !number.isEmpty else { return nil }
        return "\(carrier) \(number)"
    }

    /// "SIN → BLR".
    public var routeCodes: String { "\(dep) → \(arr)" }

    /// A tracked flight opens its detail; a calendar flight does nothing on tap.
    public var opensDetail: Bool { flightId != nil }
}

/// One entry of `groups`: a group key and how many flights of the whole filtered set it holds.
public struct FlightLogGroup: Hashable, Sendable {
    public var key: String
    public var count: Int

    public init(key: String, count: Int) {
        self.key = key
        self.count = count
    }
}

/// One page of `my_past_flights`.
public struct PastFlightsPage: Hashable, Sendable {
    public var scope: PassportScope
    public var year: Int?
    public var sort: FlightLogSort
    public var q: String?
    /// The free 12-month rule cut the answer.
    public var proLimited: Bool
    public var visibleFrom: LocalDate?
    /// Flights of the asked scope that the 12-month rule hid.
    public var hidden: Int
    public var total: Int
    public var limit: Int
    public var offset: Int
    public var hasMore: Bool
    public var groups: [FlightLogGroup]
    public var rows: [PastFlight]

    public init(
        scope: PassportScope = .all, year: Int? = nil, sort: FlightLogSort = .dateDesc, q: String? = nil, proLimited: Bool = false,
        visibleFrom: LocalDate? = nil, hidden: Int = 0, total: Int = 0, limit: Int = 50, offset: Int = 0, hasMore: Bool = false,
        groups: [FlightLogGroup] = [], rows: [PastFlight] = []
    ) {
        self.scope = scope
        self.year = year
        self.sort = sort
        self.q = q
        self.proLimited = proLimited
        self.visibleFrom = visibleFrom
        self.hidden = hidden
        self.total = total
        self.limit = limit
        self.offset = offset
        self.hasMore = hasMore
        self.groups = groups
        self.rows = rows
    }
}

/// Reads a `my_past_flights` answer. Nil when the JSON is not an object.
public func parsePastFlights(_ data: Data) -> PastFlightsPage? {
    JSON.object(from: data).map { parsePastFlights($0) }
}

/// Rows the app cannot show (no id, no airports) are dropped. An unknown scope reads as the last 12 months and an
/// unknown sort as newest first, the safest defaults.
public func parsePastFlights(_ o: [String: Any]) -> PastFlightsPage {
    func text(_ value: Any?) -> String? { JSON.string(value)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    func list(_ key: String) -> [[String: Any]] { (o[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] } }

    let rows: [PastFlight] = list("rows").compactMap { r in
        guard let id = text(r["id"]), let dep = text(r["dep"]), let arr = text(r["arr"]) else { return nil }
        let carrier = text(r["carrier"])
        let number = text(r["number"])
        let numbered = carrier != nil && number != nil
        let flightId = text(r["flight_id"])
        let fallbackOrigin: PastFlightOrigin = flightId != nil ? .tracked : .calendar
        let origin: PastFlightOrigin = text(r["src"]).flatMap(PastFlightOrigin.init(rawValue:)) ?? fallbackOrigin
        return PastFlight(
            id: id, src: origin, flightId: flightId, logbookId: text(r["logbook_id"]),
            carrier: numbered ? carrier : nil, number: numbered ? number : nil, airlineName: text(r["airline_name"]),
            date: text(r["date"]).flatMap(LocalDate.parse), dep: dep, arr: arr,
            depCity: text(r["dep_city"]), arrCity: text(r["arr_city"]),
            depCountry: text(r["dep_country"]), arrCountry: text(r["arr_country"]),
            distanceKm: JSON.int(r["distance_km"]), aircraftModel: text(r["aircraft_model"]), aircraftReg: text(r["aircraft_reg"]),
            arrDelayMin: JSON.int(r["arr_delay_min"]), group: JSON.string(r["group"]) ?? ""
        )
    }
    let groups: [FlightLogGroup] = list("groups").compactMap { g in
        JSON.string(g["key"]).map { FlightLogGroup(key: $0, count: max(0, JSON.int(g["count"]) ?? 0)) }
    }
    let offset = max(0, JSON.int(o["offset"]) ?? 0)
    let total = max(0, JSON.int(o["total"]) ?? rows.count)
    return PastFlightsPage(
        scope: PassportScope.fromWire(JSON.string(o["scope"])),
        year: JSON.int(o["year"]),
        sort: FlightLogSort.fromWire(JSON.string(o["sort"])),
        q: text(o["q"]),
        proLimited: JSON.bool(o["pro_limited"]) ?? false,
        visibleFrom: text(o["visible_from"]).flatMap(LocalDate.parse),
        hidden: max(0, JSON.int(o["hidden"]) ?? 0),
        total: total,
        limit: max(1, JSON.int(o["limit"]) ?? 50),
        offset: offset,
        hasMore: JSON.bool(o["has_more"]) ?? (offset + rows.count < total),
        groups: groups,
        rows: rows
    )
}

// MARK: - sections

/// A run of rows with the same group, under one header.
public struct FlightLogSection: Hashable, Sendable, Identifiable {
    /// Position and key: unique even if a key came back twice.
    public var id: String
    /// The group key; "" is the "Not known" section.
    public var key: String
    /// Flights of this group in the whole filtered set (from the server), not just the rows loaded so far.
    public var count: Int
    public var rows: [PastFlight]

    public init(id: String, key: String, count: Int, rows: [PastFlight]) {
        self.id = id
        self.key = key
        self.count = count
        self.rows = rows
    }

    public var isUnknown: Bool { key.isEmpty }
}

/// Walks the rows in order and starts a section whenever the group changes. The count comes from `groups` by key,
/// or is the number of rows seen when the server sent none for that key.
public func flightLogSections(rows: [PastFlight], groups: [FlightLogGroup]) -> [FlightLogSection] {
    var counts: [String: Int] = [:]
    for group in groups where counts[group.key] == nil { counts[group.key] = group.count }
    var sections: [FlightLogSection] = []
    for row in rows {
        if let last = sections.indices.last, sections[last].key == row.group {
            sections[last].rows.append(row)
        } else {
            sections.append(FlightLogSection(id: "\(sections.count):\(row.group)", key: row.group, count: 0, rows: [row]))
        }
    }
    for index in sections.indices {
        sections[index].count = counts[sections[index].key] ?? sections[index].rows.count
    }
    return sections
}

// MARK: - loading

/// The longest query the server reads.
public let flightLogQueryLimit = 40

/// Trimmed and cut to 40 characters; nil when nothing is left (no filter).
public func cleanFlightLogQuery(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix(flightLogQueryLimit)).trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
}

/// One call of `my_past_flights`.
public struct PastFlightsQuery: Hashable, Sendable {
    public var selection: AirTimeSelection
    public var sort: FlightLogSort
    public var q: String?
    public var limit: Int
    public var offset: Int

    public init(selection: AirTimeSelection, sort: FlightLogSort, q: String?, limit: Int, offset: Int) {
        self.selection = selection
        self.sort = sort
        self.q = q
        self.limit = limit
        self.offset = offset
    }

    /// `p_scope`.
    public var scopeArgument: String {
        switch selection {
        case .overview: return "all"
        case .year: return "year"
        }
    }
}

public enum PastFlightsResult: Sendable, Equatable {
    case page(PastFlightsPage)
    case offline
    case notConfigured
    case failed
}

@MainActor
public protocol PastFlightsSource: AnyObject {
    func pastFlights(_ query: PastFlightsQuery) async -> PastFlightsResult
}

public struct FlightLogState: Equatable, Sendable {
    public var selection: AirTimeSelection
    public var sort: FlightLogSort
    /// The search text as typed.
    public var query: String
    /// The first page is loading.
    public var isLoading: Bool
    /// At least one first page has been answered for the filters on screen.
    public var loaded: Bool
    public var rows: [PastFlight]
    public var groups: [FlightLogGroup]
    public var total: Int
    public var hasMore: Bool
    public var proLimited: Bool
    public var hidden: Int
    public var isLoadingMore: Bool
    /// The first page failed.
    public var problem: PassportProblem?
    /// A later page failed: the footer offers "Try again".
    public var moreFailed: Bool

    public init(
        selection: AirTimeSelection = .overview, sort: FlightLogSort = .dateDesc, query: String = "", isLoading: Bool = true,
        loaded: Bool = false, rows: [PastFlight] = [], groups: [FlightLogGroup] = [], total: Int = 0, hasMore: Bool = false,
        proLimited: Bool = false, hidden: Int = 0, isLoadingMore: Bool = false, problem: PassportProblem? = nil, moreFailed: Bool = false
    ) {
        self.selection = selection
        self.sort = sort
        self.query = query
        self.isLoading = isLoading
        self.loaded = loaded
        self.rows = rows
        self.groups = groups
        self.total = total
        self.hasMore = hasMore
        self.proLimited = proLimited
        self.hidden = hidden
        self.isLoadingMore = isLoadingMore
        self.problem = problem
        self.moreFailed = moreFailed
    }

    public var sections: [FlightLogSection] { flightLogSections(rows: rows, groups: groups) }

    /// The query the server gets (nil = no filter).
    public var cleanQuery: String? { cleanFlightLogQuery(query) }

    /// "N older flights are in Pro" closes the list only when the free plan hid something.
    public var showsHiddenRow: Bool { proLimited && hidden > 0 }

    /// A search that found nothing (not the same as an account without flights).
    public var isNoMatch: Bool { loaded && rows.isEmpty && cleanQuery != nil && problem == nil }

    /// No flights at all for this chip.
    public var isEmpty: Bool { loaded && rows.isEmpty && cleanQuery == nil && problem == nil }
}

/// The Flight log list: one page of 50 at a time, reloaded from the first page whenever the chip, the sort or the
/// search text changes. A change while a request is running makes that request's answer stale; it is dropped.
@MainActor
public final class FlightLogModel {
    public static let pageSize = 50
    /// The server reads no offset beyond this.
    public static let maxOffset = 5000
    /// The next page is asked for when one of the last rows comes into view.
    public static let prefetchRows = 10
    /// Typing pauses this long before the search is sent.
    public static let queryDelay: TimeInterval = 0.3

    public private(set) var state: FlightLogState
    public var onChange: ((FlightLogState) -> Void)?

    private let source: PastFlightsSource
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var generation = 0
    private var typing = 0
    /// The query of the newest first-page request.
    private var sentQuery: String?

    public init(
        source: PastFlightsSource, selection: AirTimeSelection = .overview,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.source = source
        self.sleep = sleep
        state = FlightLogState(selection: selection)
    }

    /// The screen came on screen: load once; coming back from a flight keeps the list where it was.
    public func load() async {
        guard !state.loaded else { return }
        await reload()
    }

    /// Pull to refresh, "Try again" on the first page, and after a flight was removed.
    public func refresh() async { await reload() }

    public func select(_ selection: AirTimeSelection) async {
        guard selection != state.selection else { return }
        state.selection = selection
        await reload()
    }

    /// A sort chip was tapped: keeps the search and the chip, starts again from the first page.
    public func tap(_ chip: FlightLogSortChip) async {
        let next = nextSort(state.sort, tapped: chip)
        guard next != state.sort else { return }
        state.sort = next
        await reload()
    }

    /// The search text changed. The request goes out once typing has paused, and only when the cleaned query differs.
    public func setQuery(_ text: String) async {
        guard text != state.query else { return }
        state.query = text
        publish()
        typing += 1
        let mine = typing
        await sleep(Self.queryDelay)
        guard mine == typing, state.cleanQuery != sentQuery || !state.loaded else { return }
        await reload()
    }

    /// A row came into view; one of the last ten asks for the next page.
    public func rowAppeared(_ id: String) async {
        guard state.hasMore, !state.isLoadingMore, !state.isLoading, !state.moreFailed else { return }
        guard let index = state.rows.firstIndex(where: { $0.id == id }), index >= state.rows.count - Self.prefetchRows else { return }
        await loadMore()
    }

    /// The next page, appended. Also the footer's "Try again".
    public func loadMore() async {
        guard state.loaded, state.hasMore, !state.isLoadingMore, !state.isLoading else { return }
        let offset = state.rows.count
        guard offset <= Self.maxOffset else {
            state.hasMore = false
            publish()
            return
        }
        let mine = generation
        state.isLoadingMore = true
        state.moreFailed = false
        publish()
        let result = await source.pastFlights(query(offset: offset))
        guard mine == generation else { return }
        state.isLoadingMore = false
        if case .page(let page) = result {
            let known = Set(state.rows.map(\.id))
            let fresh = page.rows.filter { !known.contains($0.id) }
            state.rows += fresh
            apply(page)
            // A page that brought nothing new would ask for the same offset for ever.
            if fresh.isEmpty { state.hasMore = false }
        } else {
            state.moreFailed = true
        }
        publish()
    }

    private func reload() async {
        generation += 1
        let mine = generation
        sentQuery = state.cleanQuery
        state.isLoading = true
        state.isLoadingMore = false
        state.moreFailed = false
        state.problem = nil
        publish()
        let result = await source.pastFlights(query(offset: 0))
        guard mine == generation else { return }
        state.isLoading = false
        switch result {
        case .page(let page):
            state.rows = page.rows
            apply(page)
            state.loaded = true
        case .offline:
            state.problem = .offline
        case .notConfigured:
            state.problem = .notConfigured
        case .failed:
            state.problem = .failed
        }
        publish()
    }

    private func apply(_ page: PastFlightsPage) {
        state.groups = page.groups
        state.total = page.total
        state.proLimited = page.proLimited
        state.hidden = page.hidden
        state.hasMore = page.hasMore && state.rows.count < page.total
    }

    private func query(offset: Int) -> PastFlightsQuery {
        PastFlightsQuery(selection: state.selection, sort: state.sort, q: state.cleanQuery, limit: Self.pageSize, offset: offset)
    }

    private func publish() { onChange?(state) }
}
