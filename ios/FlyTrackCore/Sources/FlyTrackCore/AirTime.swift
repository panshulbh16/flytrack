import Foundation

// Air Time (docs/AIR_TIME_SPEC.md): the stats and history feature. The server decides every number, the year list
// and the 12-month cut (`my_passport`, migration 42); this file reads its answer, formats the figures and holds the
// state shared by the Air Time tab, the Flight log, the Route map and the Delay report.

// MARK: - wire models (section 8.2)

/// The delayed flight with the largest arrival delay.
public struct DelayedWorst: Hashable, Sendable {
    /// Nil when the server sent none (not tappable).
    public var flightId: String?
    public var carrier: String
    public var number: String
    public var dep: String
    public var arr: String
    public var date: LocalDate?
    public var arrDelayMin: Int

    public init(flightId: String?, carrier: String, number: String, dep: String, arr: String, date: LocalDate?, arrDelayMin: Int) {
        self.flightId = flightId
        self.carrier = carrier
        self.number = number
        self.dep = dep
        self.arr = arr
        self.date = date
        self.arrDelayMin = arrDelayMin
    }
}

/// Arrival-based delay figures. Delayed = reached the gate 15 minutes or more after the planned arrival time.
public struct DelayedStats: Hashable, Sendable {
    /// Delayed flights.
    public var count: Int
    /// Flights with a known arrival delay.
    public var known: Int
    /// Whole percent of `known`; nil when `known` is 0.
    public var pct: Int?
    /// Time lost, whole minutes.
    public var totalMin: Int
    public var worst: DelayedWorst?

    public init(count: Int = 0, known: Int = 0, pct: Int? = nil, totalMin: Int = 0, worst: DelayedWorst? = nil) {
        self.count = count
        self.known = known
        self.pct = pct
        self.totalMin = totalMin
        self.worst = worst
    }
}

/// One row of `airline_delay`.
public struct AirlineDelay: Hashable, Sendable {
    public var carrier: String
    public var name: String?
    public var totalMin: Int
    /// Delayed flights of this airline.
    public var delayed: Int
    /// Flights of this airline with a known arrival delay.
    public var flights: Int

    public init(carrier: String, name: String?, totalMin: Int, delayed: Int, flights: Int) {
        self.carrier = carrier
        self.name = name
        self.totalMin = totalMin
        self.delayed = delayed
        self.flights = flights
    }
}

/// One unordered airport pair of `routes`, with how many flights flew it in either direction.
public struct AirTimeRoute: Hashable, Sendable {
    public var dep: String
    public var arr: String
    public var depPoint: GeoPoint
    public var arrPoint: GeoPoint
    public var n: Int

    public init(dep: String, arr: String, depPoint: GeoPoint, arrPoint: GeoPoint, n: Int) {
        self.dep = dep
        self.arr = arr
        self.depPoint = depPoint
        self.arrPoint = arrPoint
        self.n = n
    }
}

/// One answer of `my_passport`: the fields the app already knew (`base`) and the Air Time additions.
public struct AirTime: Hashable, Sendable {
    public var base: Passport
    public var longHaul: Int
    /// Distance as laps of the Earth, one decimal.
    public var earthLaps: Double
    public var aircraftTop: CountedAircraft?
    public var delayed: DelayedStats
    /// Average arrival delay of the delayed flights; nil when none was delayed.
    public var avgDelayMin: Int?
    public var airlineDelay: [AirlineDelay]
    public var routes: [AirTimeRoute]
    /// Unique airport pairs before the server's cap of 300.
    public var routesTotal: Int
    /// Every year with at least one flight, newest first. Not cut by the year asked for or by the 12-month rule.
    public var years: [Int]
    /// The years whose answer would be cut to the last 12 months for this account.
    public var lockedYears: [Int]
    public var memberSince: LocalDate?
    public var completedOnly: Bool

    public init(
        base: Passport, longHaul: Int, earthLaps: Double, aircraftTop: CountedAircraft?, delayed: DelayedStats,
        avgDelayMin: Int?, airlineDelay: [AirlineDelay], routes: [AirTimeRoute], routesTotal: Int, years: [Int],
        lockedYears: [Int], memberSince: LocalDate?, completedOnly: Bool = false
    ) {
        self.base = base
        self.longHaul = longHaul
        self.earthLaps = earthLaps
        self.aircraftTop = aircraftTop
        self.delayed = delayed
        self.avgDelayMin = avgDelayMin
        self.airlineDelay = airlineDelay
        self.routes = routes
        self.routesTotal = routesTotal
        self.years = years
        self.lockedYears = lockedYears
        self.memberSince = memberSince
        self.completedOnly = completedOnly
    }

    public var isEmpty: Bool { base.isEmpty }

    /// Airports that appear in `routes`, each once, with its coordinates.
    public var routeAirports: [String: GeoPoint] {
        var points: [String: GeoPoint] = [:]
        for route in routes {
            points[route.dep] = route.depPoint
            points[route.arr] = route.arrPoint
        }
        return points
    }
}

/// Reads a `my_passport` answer with the Air Time additions. Nil when the JSON is not an object.
public func parseAirTime(_ data: Data, fallbackYear: Int) -> AirTime? {
    JSON.object(from: data).map { parseAirTime($0, fallbackYear: fallbackYear) }
}

/// Every new field is optional on the wire (a server before migration 42 omits them); section 8.2 gives the defaults.
public func parseAirTime(_ o: [String: Any], fallbackYear: Int) -> AirTime {
    func text(_ value: Any?) -> String? { JSON.string(value)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    func list(_ key: String) -> [[String: Any]] { (o[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] } }
    func years(_ key: String) -> [Int]? { (o[key] as? [Any]).map { $0.compactMap { JSON.int($0) } } }

    let base = parsePassport(o, fallbackYear: fallbackYear)
    let delayed = JSON.object(o["delayed"])
    let worst = JSON.object(delayed?["worst"])
    let top = JSON.object(o["aircraft_top"])
    let routes: [AirTimeRoute] = list("routes").compactMap { r in
        guard let dep = text(r["dep"]), let arr = text(r["arr"]),
              let depLat = strictNumber(r["dep_lat"]), let depLon = strictNumber(r["dep_lon"]),
              let arrLat = strictNumber(r["arr_lat"]), let arrLon = strictNumber(r["arr_lon"]) else { return nil }
        return AirTimeRoute(
            dep: dep, arr: arr, depPoint: GeoPoint(lat: depLat, lon: depLon), arrPoint: GeoPoint(lat: arrLat, lon: arrLon),
            n: max(1, JSON.int(r["n"]) ?? 1)
        )
    }
    let localLaps = (Double(base.distanceKm) / earthCircumferenceKm * 10).rounded(.toNearestOrAwayFromZero) / 10
    let topFromServer: CountedAircraft? = top.flatMap { t in
        text(t["model"]).map { CountedAircraft(model: $0, count: max(0, JSON.int(t["count"]) ?? 0)) }
    }
    return AirTime(
        base: base,
        longHaul: max(0, JSON.int(o["long_haul"]) ?? 0),
        earthLaps: strictNumber(o["earth_laps"]).map { max(0, $0) } ?? localLaps,
        aircraftTop: o["aircraft_top"] == nil ? base.aircraft.first : topFromServer,
        delayed: DelayedStats(
            count: max(0, JSON.int(delayed?["count"]) ?? 0),
            known: max(0, JSON.int(delayed?["known"]) ?? 0),
            pct: JSON.int(delayed?["pct"]).map { min(100, max(0, $0)) },
            totalMin: max(0, JSON.int(delayed?["total_min"]) ?? 0),
            worst: worst.flatMap { w in
                guard let dep = text(w["dep"]), let arr = text(w["arr"]), let minutes = JSON.int(w["arr_delay_min"]) else { return nil }
                return DelayedWorst(
                    flightId: text(w["flight_id"]), carrier: text(w["carrier"]) ?? "", number: text(w["number"]) ?? "",
                    dep: dep, arr: arr, date: text(w["date"]).flatMap(LocalDate.parse), arrDelayMin: minutes
                )
            }
        ),
        avgDelayMin: JSON.int(o["avg_delay_min"]),
        airlineDelay: list("airline_delay").compactMap { a in
            text(a["carrier"]).map {
                AirlineDelay(
                    carrier: $0, name: text(a["name"]), totalMin: max(0, JSON.int(a["total_min"]) ?? 0),
                    delayed: max(0, JSON.int(a["delayed"]) ?? 0), flights: max(0, JSON.int(a["flights"]) ?? 0)
                )
            }
        },
        routes: routes,
        routesTotal: max(routes.count, JSON.int(o["routes_total"]) ?? routes.count),
        years: years("years") ?? [base.year],
        lockedYears: years("locked_years") ?? [],
        memberSince: text(o["member_since"]).flatMap(LocalDate.parse),
        completedOnly: JSON.bool(o["completed_only"]) == true
    )
}

/// A JSON number: not a string, not a boolean, not null.
private func strictNumber(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber else { return nil }
    let type = String(cString: number.objCType)
    if type == "c" || type == "B" { return nil }
    return number.doubleValue
}

// MARK: - formatters (section 8.7)

/// Time in the air split for display: "11d 15h", "21h 24m" or "45m".
public struct AirTimeParts: Hashable, Sendable {
    public var days: Int
    public var hours: Int
    public var minutes: Int

    public init(days: Int, hours: Int, minutes: Int) {
        self.days = days
        self.hours = hours
        self.minutes = minutes
    }
}

/// Under an hour: minutes only. Under a day: hours and minutes. Otherwise days and hours (minutes dropped).
public func airTimeParts(_ minutes: Int) -> AirTimeParts {
    let m = max(0, minutes)
    if m < 60 { return AirTimeParts(days: 0, hours: 0, minutes: m) }
    if m < 1440 { return AirTimeParts(days: 0, hours: m / 60, minutes: m % 60) }
    return AirTimeParts(days: m / 1440, hours: (m % 1440) / 60, minutes: 0)
}

/// "11d 15h", "21h 24m", "45m" (English; the app's catalog holds the same three patterns).
public func airTimeText(_ minutes: Int) -> String {
    let parts = airTimeParts(minutes)
    if parts.days > 0 { return "\(parts.days)d \(parts.hours)h" }
    if parts.hours > 0 { return "\(parts.hours)h \(parts.minutes)m" }
    return "\(parts.minutes)m"
}

public enum LostTimeUnit: String, Sendable, Equatable {
    case minutes, hours
}

/// The one big figure of "time lost to delays": whole minutes under an hour, otherwise hours rounded to nearest.
public struct LostTimeParts: Hashable, Sendable {
    public var value: Int
    public var unit: LostTimeUnit

    public init(value: Int, unit: LostTimeUnit) {
        self.value = value
        self.unit = unit
    }
}

public func lostTimeParts(_ minutes: Int) -> LostTimeParts {
    let m = max(0, minutes)
    if m < 60 { return LostTimeParts(value: m, unit: .minutes) }
    return LostTimeParts(value: (m + 30) / 60, unit: .hours)
}

/// "52 min", "12 h".
public func lostTimeText(_ minutes: Int) -> String {
    let parts = lostTimeParts(minutes)
    return parts.unit == .minutes ? "\(parts.value) min" : "\(parts.value) h"
}

/// "52 min", "1 h 12 min", "2 h".
public func durationText(_ minutes: Int) -> String {
    let m = max(0, minutes)
    if m < 60 { return "\(m) min" }
    return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
}

/// The share of the time in the air that was lost to delays, 0...1.
public func lostShare(lostMin: Int, airborneMin: Int) -> Double {
    guard airborneMin > 0 else { return 0 }
    return min(1, max(0, Double(lostMin) / Double(airborneMin)))
}

/// `lostShare` as a whole percent.
public func lostSharePercent(lostMin: Int, airborneMin: Int) -> Int {
    Int((lostShare(lostMin: lostMin, airborneMin: airborneMin) * 100).rounded(.toNearestOrAwayFromZero))
}

/// "4.9": one decimal, ASCII digits, the locale's decimal separator.
public func earthLapsText(_ laps: Double, locale: Locale = Locale(identifier: "en_US_POSIX")) -> String {
    let tenths = Int((max(0, laps) * 10).rounded(.toNearestOrAwayFromZero))
    let separator = locale.decimalSeparator ?? "."
    return "\(tenths / 10)\(separator)\(tenths % 10)"
}

/// The "around the world" line is not worth showing below a tenth of a lap.
public func showsEarthLaps(_ laps: Double) -> Bool { laps >= 0.1 }

/// 0 when `max` is not positive, else `value / max` clamped to 0...1.
public func barFraction(_ value: Double, max maximum: Double) -> Double {
    guard maximum > 0 else { return 0 }
    return min(1, Swift.max(0, value / maximum))
}

/// "IN" → the two regional-indicator scalars of the flag. Nil unless the code is two letters A–Z (after upper-casing).
public func flagEmoji(_ code: String) -> String? {
    let scalars = Array(code.uppercased().unicodeScalars)
    guard scalars.count == 2 else { return nil }
    var flag = String.UnicodeScalarView()
    for scalar in scalars {
        guard (0x41...0x5A).contains(scalar.value), let indicator = Unicode.Scalar(0x1F1E6 + (scalar.value - 0x41)) else { return nil }
        flag.append(indicator)
    }
    return String(flag)
}

/// Great-circle points for each route (`segments` + 1 per route), split into two lines where the route crosses the
/// antimeridian (consecutive longitudes more than 180° apart), so a flat map never draws a line across the world.
public func routeArcs(_ routes: [AirTimeRoute], segments: Int = 48) -> [[GeoPoint]] {
    let count = max(1, segments)
    var lines: [[GeoPoint]] = []
    for route in routes {
        var line: [GeoPoint] = []
        for step in 0...count {
            let point = GreatCircle.interpolate(route.depPoint, route.arrPoint, fraction: Double(step) / Double(count))
            if let last = line.last, abs(point.lon - last.lon) > 180 {
                lines.append(line)
                line = []
            }
            line.append(point)
        }
        if !line.isEmpty { lines.append(line) }
    }
    return lines
}

// MARK: - year chips (section 2.3)

/// What a chip asks the server for.
public enum AirTimeSelection: Hashable, Sendable {
    /// `my_passport(null)`: all time for Pro, the last 12 months otherwise.
    case overview
    case year(Int)

    /// `p_year`.
    public var yearArgument: Int? {
        switch self {
        case .overview: return nil
        case .year(let year): return year
        }
    }
}

public enum AirTimeChipKind: Hashable, Sendable {
    /// The overview chip of a Pro account: "All time".
    case all
    /// The overview chip of a free account: "Last 12 months".
    case last12
    case year(Int)
}

public struct AirTimeChip: Hashable, Sendable {
    public var kind: AirTimeChipKind
    /// A year whose older flights need Pro: shown with a lock.
    public var locked: Bool

    public init(kind: AirTimeChipKind, locked: Bool = false) {
        self.kind = kind
        self.locked = locked
    }

    public var selection: AirTimeSelection {
        switch kind {
        case .all, .last12: return .overview
        case .year(let year): return .year(year)
        }
    }
}

/// The overview chip, then one chip per year, newest first, without duplicates.
public func airTimeChips(years: [Int], lockedYears: [Int], isPro: Bool) -> [AirTimeChip] {
    var chips = [AirTimeChip(kind: isPro ? .all : .last12)]
    let locked = Set(lockedYears)
    for year in Set(years).sorted(by: >) {
        chips.append(AirTimeChip(kind: .year(year), locked: locked.contains(year)))
    }
    return chips
}

// MARK: - loading

public enum AirTimeResult: Sendable, Equatable {
    case airTime(AirTime)
    case offline
    case notConfigured
    case failed
}

/// `my_passport(p_year)`, read with the Air Time additions.
@MainActor
public protocol AirTimeSource: AnyObject {
    func airTime(year: Int?) async -> AirTimeResult
}

public struct AirTimeState: Equatable, Sendable {
    public var selection: AirTimeSelection
    /// A request for the selected chip is running.
    public var isLoading: Bool
    /// The selected chip's answer: fresh, or the one kept from earlier in this session.
    public var airTime: AirTime?
    /// The last request for the selected chip failed (the kept answer, if any, stays on screen).
    public var problem: PassportProblem?
    /// From the newest answer of any chip.
    public var years: [Int]
    public var lockedYears: [Int]
    /// The overview answer, when one is kept, says whether the account sees all time.
    public var overviewScope: PassportScope?
    /// The first rows of the Flight log for the selected chip (newest first).
    public var preview: [PastFlight]
    public var today: LocalDate

    public init(
        selection: AirTimeSelection = .overview, isLoading: Bool = true, airTime: AirTime? = nil, problem: PassportProblem? = nil,
        years: [Int] = [], lockedYears: [Int] = [], overviewScope: PassportScope? = nil, preview: [PastFlight] = [], today: LocalDate
    ) {
        self.selection = selection
        self.isLoading = isLoading
        self.airTime = airTime
        self.problem = problem
        self.years = years
        self.lockedYears = lockedYears
        self.overviewScope = overviewScope
        self.preview = preview
        self.today = today
    }

    /// The chips row. `isPro` is the account's plan as the app knows it; a kept overview answer overrides it.
    public func chips(isPro: Bool) -> [AirTimeChip] {
        let allTime = overviewScope.map { $0 == .all } ?? isPro
        return airTimeChips(years: years, lockedYears: lockedYears, isPro: allTime)
    }

    /// Nothing flown at all: the overview answer is empty.
    public var isEmptyOverview: Bool { selection == .overview && airTime?.isEmpty == true }
}

/// The state behind the Air Time tab, shared with the Flight log, the Route map and the Delay report. One answer is
/// kept per chip for the session: a kept chip shows at once and refreshes behind the scenes; a new chip loads.
@MainActor
public final class AirTimeModel {
    /// Rows of the Flight log preview on the tab.
    public static let previewRows = 5
    /// A kept answer older than this is refreshed when the tab is shown again.
    public static let staleAfter: TimeInterval = 60

    public private(set) var state: AirTimeState
    public var onChange: ((AirTimeState) -> Void)?

    private let source: AirTimeSource
    private let pastFlights: PastFlightsSource?
    private let clock: FlyClock
    private var cache: [AirTimeSelection: AirTime] = [:]
    private var previews: [AirTimeSelection: [PastFlight]] = [:]
    private var fetchedAt: [AirTimeSelection: Date] = [:]
    private var generation = 0

    public init(source: AirTimeSource, pastFlights: PastFlightsSource? = nil, clock: FlyClock) {
        self.source = source
        self.pastFlights = pastFlights
        self.clock = clock
        state = AirTimeState(today: passportToday(clock.now()))
    }

    /// The tab (or one of its screens) came on screen: show what is kept, and ask the server when nothing is kept
    /// or the kept answer is older than `staleAfter`.
    public func load() async {
        let selection = state.selection
        if let at = fetchedAt[selection], cache[selection] != nil, clock.now().timeIntervalSince(at) < Self.staleAfter {
            show(selection)
            state.isLoading = false
            publish()
            return
        }
        await fetch()
    }

    /// Pull to refresh, and "Try again".
    public func refresh() async { await fetch() }

    /// A chip was tapped. A kept answer shows at once and is refreshed; otherwise the screen loads.
    public func select(_ selection: AirTimeSelection) async {
        guard selection != state.selection else { return }
        state.selection = selection
        await fetch()
    }

    /// A flight was added to or removed from Air Time: every kept answer is out of date, so the next `load()` asks
    /// the server again. A request that is already running still finishes and shows its answer; dropping it here
    /// would leave the screen on its loading state with nothing left to end it.
    public func invalidate() {
        cache = [:]
        previews = [:]
        fetchedAt = [:]
    }

    /// Another account signed in, or the user signed out. An answer still on its way belongs to the previous
    /// account and is dropped.
    public func reset() {
        invalidate()
        generation += 1
        state = AirTimeState(isLoading: false, today: passportToday(clock.now()))
        publish()
    }

    private func show(_ selection: AirTimeSelection) {
        state.airTime = cache[selection]
        state.preview = previews[selection] ?? []
        state.problem = nil
    }

    private func fetch() async {
        state.today = passportToday(clock.now())
        let selection = state.selection
        generation += 1
        let mine = generation
        show(selection)
        state.isLoading = true
        publish()

        let result = await source.airTime(year: selection.yearArgument)
        // A newer request (another chip, a refresh, an invalidation) owns the screen now.
        guard mine == generation else { return }
        switch result {
        case .airTime(let answer):
            cache[selection] = answer
            fetchedAt[selection] = clock.now()
            state.years = answer.years
            state.lockedYears = answer.lockedYears
            if selection == .overview { state.overviewScope = answer.base.scope }
            // The selected year has no flights any more (the last one was removed): back to the overview chip.
            if case .year(let year) = selection, !answer.years.contains(year) {
                cache[selection] = nil
                fetchedAt[selection] = nil
                state.selection = .overview
                await fetch()
                return
            }
            state.airTime = answer
            state.problem = nil
        case .offline:
            state.problem = .offline
        case .notConfigured:
            state.problem = .notConfigured
        case .failed:
            state.problem = .failed
        }
        state.isLoading = false
        publish()

        guard case .airTime = result, let pastFlights else { return }
        let query = PastFlightsQuery(selection: selection, sort: .dateDesc, q: nil, limit: Self.previewRows, offset: 0)
        let page = await pastFlights.pastFlights(query)
        guard mine == generation else { return }
        if case .page(let page) = page {
            let rows = Array(page.rows.prefix(Self.previewRows))
            previews[selection] = rows
            state.preview = rows
            publish()
        }
    }

    private func publish() { onChange?(state) }
}
