import Foundation

// P4 section 4a: terminal maps for any airport, built on demand from OpenStreetMap by the `terminal-map` Edge Function
// (supabase/functions/terminal-map/handler.ts). Order: the bundled file (TerminalMap.swift), else the downloaded copy
// in Application Support/TerminalMaps while it is fresh, else `GET terminal-map?iata=XXX` (Pro), saved, then drawn.
// Same rules as Android's `feature/terminalmap` (TerminalMapRepository.kt, TerminalMapRemote.kt, TerminalMapCache.kt).

extension TerminalMapContract {
    /// The Edge Function.
    public static let function = "terminal-map"
    /// Under Application Support.
    public static let cacheDirectory = "TerminalMaps"
    /// A downloaded map is used without asking the server for 30 days (the server's own TTL).
    public static let cacheMaxAge: TimeInterval = 30 * 86_400
    /// "OpenStreetMap has no terminals here" is asked again after 7 days.
    public static let emptyMaxAge: TimeInterval = 7 * 86_400
    /// A map the server called stale (it is refreshing it) is asked for again after a day.
    public static let staleRecheck: TimeInterval = 86_400
    /// The server waits up to 40 s for a first build before answering 202.
    public static let requestTimeout: TimeInterval = 65
    /// 202 without `retry_after_s`.
    public static let defaultRetryAfter = 10
    /// The screen keeps retrying a building map for about this long, then offers "Try again".
    public static let buildingBudget: TimeInterval = 60
    /// Downloaded airports kept on the phone (least recently confirmed go first).
    public static let maxCachedAirports = 40

    /// Three letters or digits.
    public static func isValidIATA(_ iata: String) -> Bool {
        let code = iata.trimmingCharacters(in: .whitespaces)
        return code.count == 3 && code.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
    }
}

// MARK: - the HTTP answer

/// One raw answer of `GET terminal-map?iata=XXX`: status, body and the two headers the app reads.
public struct TerminalMapHTTP: Equatable, Sendable {
    public var status: Int
    public var body: Data
    public var etag: String?
    public var retryAfter: Int?

    public init(status: Int, body: Data, etag: String? = nil, retryAfter: Int? = nil) {
        self.status = status
        self.body = body
        self.etag = etag
        self.retryAfter = retryAfter
    }
}

/// What one request told us.
public enum TerminalMapAnswer: Equatable, Sendable {
    /// 200 with a map: the FeatureCollection's bytes. `serverStale`: the server is refreshing an old copy.
    case map(geojson: Data, etag: String?, serverStale: Bool)
    /// 304: the copy sent as If-None-Match is still current.
    case notModified
    /// 200 `status: "empty"`: OpenStreetMap has no terminal data for this airport.
    case empty
    /// 202 `status: "building"`.
    case building(retryAfter: Int)
    /// 402 `pro_required`.
    case proRequired
    /// 503 `map_unavailable` (OpenStreetMap unreachable), 5xx, or an unreadable answer.
    case unavailable
    /// 404 `not_found` / 400 `bad_input`.
    case unknownAirport
}

public func parseTerminalMapAnswer(_ http: TerminalMapHTTP) -> TerminalMapAnswer {
    let body = JSON.object(from: http.body)
    let retry = JSON.int(body?["retry_after_s"]) ?? http.retryAfter
    switch http.status {
    case 304:
        return .notModified
    case 200:
        switch JSON.string(body?["status"]) {
        case "ok":
            guard let geo = body?["geojson"] as? [String: Any], JSON.string(geo["type"]) == "FeatureCollection",
                  let data = try? JSONSerialization.data(withJSONObject: geo) else { return .unavailable }
            let etag = JSON.string(body?["etag"]) ?? http.etag.map(bareETag)
            return .map(geojson: data, etag: etag, serverStale: JSON.bool(body?["stale"]) == true)
        case "empty":
            return .empty
        default:
            return .unavailable
        }
    case 202:
        return .building(retryAfter: min(max(retry ?? TerminalMapContract.defaultRetryAfter, 1), 60))
    case 402:
        return .proRequired
    case 400, 404:
        return .unknownAirport
    default:
        return .unavailable
    }
}

/// `W/"abc"` → `abc`.
func bareETag(_ header: String) -> String {
    var text = header.trimmingCharacters(in: .whitespaces)
    if text.hasPrefix("W/") { text = String(text.dropFirst(2)) }
    return text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
}

/// The value of If-None-Match for a saved copy (the server compares quoted strong ETags).
public func terminalMapIfNoneMatch(_ etag: String?) -> String? {
    guard let etag, !etag.isEmpty else { return nil }
    return "\"\(etag)\""
}

public enum TerminalMapFetchResult: Equatable, Sendable {
    case http(TerminalMapHTTP)
    case offline
    case notConfigured
    case failed
}

/// The network side (app: `LiveTerminalMapFetcher` over URLSession with the user's JWT).
@MainActor
public protocol TerminalMapFetching: AnyObject {
    /// `background`: a prefetch, which must not use an expensive (cellular) or constrained (Low Data Mode) network.
    func fetch(iata: String, ifNoneMatch: String?, background: Bool, flightID: String?) async -> TerminalMapFetchResult
}

// MARK: - the download cache

public struct CachedTerminalMap: Equatable, Sendable {
    public var iata: String
    /// OpenStreetMap has no terminal data (no file).
    public var empty: Bool
    public var geojson: Data?
    public var etag: String?
    /// When the server last confirmed this copy. Freshness counts from here.
    public var checkedAt: Date

    public init(iata: String, empty: Bool, geojson: Data?, etag: String?, checkedAt: Date) {
        self.iata = iata
        self.empty = empty
        self.geojson = geojson
        self.etag = etag
        self.checkedAt = checkedAt
    }

    public func isFresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(checkedAt)
        return age >= 0 && age < (empty ? TerminalMapContract.emptyMaxAge : TerminalMapContract.cacheMaxAge)
    }
}

public protocol TerminalMapCaching: Sendable {
    func read(_ iata: String) -> CachedTerminalMap?
    func saveMap(_ iata: String, geojson: Data, etag: String?, checkedAt: Date) throws
    func saveEmpty(_ iata: String, checkedAt: Date) throws
    /// A 304: the copy is current again.
    func touch(_ iata: String, checkedAt: Date)
}

public enum TerminalMapCacheError: Error, Sendable {
    case badAirportCode
}

/// `{directory}/{IATA}.geojson` next to `{directory}/{IATA}.meta.json`. Atomic writes; at most `maxAirports`.
public struct FileTerminalMapCache: TerminalMapCaching {
    public let directory: URL
    public let maxAirports: Int

    public init(directory: URL, maxAirports: Int = TerminalMapContract.maxCachedAirports) {
        self.directory = directory
        self.maxAirports = maxAirports
    }

    private struct Meta: Codable {
        var status: String
        var etag: String?
        var checkedAt: Double
    }

    private func code(_ iata: String) -> String? {
        let code = iata.trimmingCharacters(in: .whitespaces).uppercased()
        return TerminalMapContract.isValidIATA(code) ? code : nil
    }

    private func mapURL(_ code: String) -> URL { directory.appendingPathComponent("\(code).geojson") }
    private func metaURL(_ code: String) -> URL { directory.appendingPathComponent("\(code).meta.json") }

    private func meta(_ code: String) -> Meta? {
        guard let data = try? Data(contentsOf: metaURL(code)) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    private func write(_ meta: Meta, _ code: String) throws {
        try JSONEncoder().encode(meta).write(to: metaURL(code), options: .atomic)
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func read(_ iata: String) -> CachedTerminalMap? {
        guard let code = code(iata), let meta = meta(code) else { return nil }
        let checkedAt = Date(timeIntervalSince1970: meta.checkedAt)
        switch meta.status {
        case "empty":
            return CachedTerminalMap(iata: code, empty: true, geojson: nil, etag: nil, checkedAt: checkedAt)
        case "ok":
            guard let data = try? Data(contentsOf: mapURL(code)) else { return nil }
            return CachedTerminalMap(iata: code, empty: false, geojson: data, etag: meta.etag, checkedAt: checkedAt)
        default:
            return nil
        }
    }

    public func saveMap(_ iata: String, geojson: Data, etag: String?, checkedAt: Date) throws {
        guard let code = code(iata) else { throw TerminalMapCacheError.badAirportCode }
        try ensureDirectory()
        try geojson.write(to: mapURL(code), options: .atomic)
        try write(Meta(status: "ok", etag: etag, checkedAt: checkedAt.timeIntervalSince1970), code)
        prune(keeping: code)
    }

    public func saveEmpty(_ iata: String, checkedAt: Date) throws {
        guard let code = code(iata) else { throw TerminalMapCacheError.badAirportCode }
        try ensureDirectory()
        try write(Meta(status: "empty", etag: nil, checkedAt: checkedAt.timeIntervalSince1970), code)
        try? FileManager.default.removeItem(at: mapURL(code))
        prune(keeping: code)
    }

    public func touch(_ iata: String, checkedAt: Date) {
        guard let code = code(iata), var meta = meta(code) else { return }
        meta.checkedAt = checkedAt.timeIntervalSince1970
        try? write(meta, code)
    }

    /// Drops the least recently confirmed airports above `maxAirports`, never `keep` (the airport just written: a map
    /// the server called stale is saved with a back-dated `checkedAt`, so it would otherwise often be the oldest).
    private func prune(keeping keep: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let codes = names.filter { $0.hasSuffix(".meta.json") }.map { String($0.dropLast(".meta.json".count)) }
        guard codes.count > maxAirports else { return }
        let oldest = codes.filter { $0 != keep }.map { ($0, meta($0)?.checkedAt ?? 0) }.sorted { $0.1 < $1.1 }.prefix(codes.count - maxAirports)
        for (code, _) in oldest {
            try? FileManager.default.removeItem(at: metaURL(code))
            try? FileManager.default.removeItem(at: mapURL(code))
        }
    }
}

// MARK: - repository

public enum TerminalMapOrigin: Equatable, Sendable {
    case bundled, cache, network
}

public enum TerminalMapLoadResult: Equatable, Sendable {
    /// A map to draw. `stale`: a saved copy past its 30 days that could not be refreshed (offline, server busy).
    case ready(Data, origin: TerminalMapOrigin, stale: Bool)
    case building(retryAfter: Int)
    case empty
    case proRequired
    /// Unknown airport, or no backend in this build.
    case notAvailable
    /// No connection and nothing saved.
    case offline
    /// OpenStreetMap or the server failed and nothing is saved.
    case unavailable
}

/// What the screen asks for a map.
@MainActor
public protocol TerminalMapProviding: AnyObject {
    func load(iata: String, flightID: String?) async -> TerminalMapLoadResult
}

/// Bundled file, then fresh saved copy, then the network (see the top of this file). Never throws.
@MainActor
public final class TerminalMapRepository: TerminalMapProviding {
    private let bundled: TerminalMapLoading
    private let cache: any TerminalMapCaching
    private let fetcher: TerminalMapFetching?
    private let now: @MainActor () -> Date

    public init(
        bundled: TerminalMapLoading, cache: any TerminalMapCaching, fetcher: TerminalMapFetching?,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.bundled = bundled
        self.cache = cache
        self.fetcher = fetcher
        self.now = now
    }

    public func load(iata: String, flightID: String? = nil) async -> TerminalMapLoadResult {
        await load(iata: iata, background: false, flightID: flightID)
    }

    /// Background prefetch: one request at most, on an inexpensive network unless `urgent`, never a wait for a build.
    public func prefetch(iata: String, urgent: Bool) async -> TerminalMapLoadResult {
        await load(iata: iata, background: !urgent)
    }

    private func load(iata: String, background: Bool, flightID: String? = nil) async -> TerminalMapLoadResult {
        let code = iata.trimmingCharacters(in: .whitespaces).uppercased()
        guard TerminalMapContract.isValidIATA(code) else { return .notAvailable }
        // Neither a bundled file nor another user's download grants flight-scoped access.
        if flightID == nil, let data = await bundled.geojson(iata: code) { return .ready(data, origin: .bundled, stale: false) }

        let cache = self.cache
        let saved: CachedTerminalMap? = flightID == nil ? await Task.detached(priority: .userInitiated) { cache.read(code) }.value : nil
        let started = now()
        if let saved, saved.isFresh(now: started) {
            if saved.empty { return .empty }
            if let data = saved.geojson { return .ready(data, origin: .cache, stale: false) }
        }
        let fallback: TerminalMapLoadResult? = saved.flatMap { s -> TerminalMapLoadResult? in
            guard !s.empty, let data = s.geojson else { return nil }
            return .ready(data, origin: .cache, stale: true)
        }
        guard let fetcher else { return fallback ?? .notAvailable }
        let etag = saved.flatMap { $0.empty ? nil : $0.etag }
        let http: TerminalMapHTTP
        switch await fetcher.fetch(iata: code, ifNoneMatch: terminalMapIfNoneMatch(etag), background: background, flightID: flightID) {
        case .http(let answer): http = answer
        case .offline: return fallback ?? .offline
        case .notConfigured: return fallback ?? .notAvailable
        case .failed: return fallback ?? .unavailable
        }
        let checked = now()
        switch parseTerminalMapAnswer(http) {
        case let .map(geojson, newETag, serverStale):
            // Only a body the app can read replaces the saved copy.
            guard parseTerminalMap(geojson, iata: code) != nil else { return fallback ?? .unavailable }
            let at = serverStale ? checked.addingTimeInterval(TerminalMapContract.staleRecheck - TerminalMapContract.cacheMaxAge) : checked
            _ = await Task.detached(priority: .utility) { try? cache.saveMap(code, geojson: geojson, etag: newETag, checkedAt: at) }.value
            return .ready(geojson, origin: .network, stale: false)
        case .notModified:
            guard let saved, !saved.empty, let data = saved.geojson else { return .unavailable }
            await Task.detached(priority: .utility) { cache.touch(code, checkedAt: checked) }.value
            return .ready(data, origin: .cache, stale: false)
        case .empty:
            _ = await Task.detached(priority: .utility) { try? cache.saveEmpty(code, checkedAt: checked) }.value
            return .empty
        case .building(let retryAfter):
            return fallback ?? .building(retryAfter: retryAfter)
        case .proRequired:
            return .proRequired
        case .unknownAirport:
            return .notAvailable
        case .unavailable:
            return fallback ?? .unavailable
        }
    }

    /// Downloads the maps of upcoming flights, one airport at a time. Returns the airports still building.
    @discardableResult
    public func prefetch(_ plan: TerminalMapPrefetchPlan) async -> [String] {
        var building: [String] = []
        for iata in plan.airports {
            switch await prefetch(iata: iata, urgent: plan.urgent) {
            case .building: building.append(iata)
            case .proRequired, .offline: return building
            default: break
            }
        }
        return building
    }
}

/// The bundled files only (no download): what `TerminalMapModel(request:loader:)` uses.
@MainActor
final class BundledOnlyTerminalMaps: TerminalMapProviding {
    private let loader: TerminalMapLoading
    init(loader: TerminalMapLoading) { self.loader = loader }
    func load(iata: String, flightID: String?) async -> TerminalMapLoadResult {
        guard flightID == nil else { return .proRequired }
        guard let data = await loader.geojson(iata: iata) else { return .notAvailable }
        return .ready(data, origin: .bundled, stale: false)
    }
}

// MARK: - building backoff

/// The wait before retry number `attempt` (0-based) while the server builds a map: the server's `retry_after_s` or a
/// growing step, whichever is longer (at most 20 s), until about `budget` seconds of waiting. Nil when spent.
public func terminalMapBuildingDelay(
    attempt: Int, retryAfter: Int, waited: TimeInterval, budget: TimeInterval = TerminalMapContract.buildingBudget
) -> TimeInterval? {
    let steps: [TimeInterval] = [3, 5, 10, 15, 15]
    let step = steps[min(max(attempt, 0), steps.count - 1)]
    let delay = min(max(step, TimeInterval(max(retryAfter, 0))), 20)
    return waited + delay > budget ? nil : delay
}

// MARK: - prefetch plan

public struct TerminalMapPrefetchPlan: Equatable, Sendable {
    /// Departure and arrival airports of upcoming tracked flights, soonest first, without duplicates.
    public var airports: [String]
    /// A flight leaves within a day: any network may be used, not only Wi-Fi.
    public var urgent: Bool

    public init(airports: [String], urgent: Bool) {
        self.airports = airports
        self.urgent = urgent
    }

    public static let none = TerminalMapPrefetchPlan(airports: [], urgent: false)
}

/// Pro only; active flights that have not landed and leave within 7 days; at most 6 airports.
public func terminalMapPrefetchPlan(_ tracked: [TrackedFlightDetails], isPro: Bool, now: Date) -> TerminalMapPrefetchPlan {
    guard isPro else { return .none }
    let ahead: TimeInterval = 7 * 86_400
    let upcoming: [(Date, Flight)] = tracked.compactMap { item in
        guard !item.tracking.isArchived else { return nil }
        let f = item.flight
        guard let dep = f.actDep ?? f.estDep ?? f.schedDep else { return nil }
        let arr = f.actArr ?? f.estArr ?? f.schedArr ?? dep.addingTimeInterval(6 * 3600)
        if arr < now || dep.timeIntervalSince(now) > ahead { return nil }
        return (dep, f)
    }
    .sorted { $0.0 < $1.0 }
    var airports: [String] = []
    for (_, f) in upcoming {
        for code in [f.depIata, f.arrIata].map({ $0.trimmingCharacters(in: .whitespaces).uppercased() })
        where TerminalMapContract.isValidIATA(code) && !airports.contains(code) {
            airports.append(code)
        }
    }
    let urgent = upcoming.contains { $0.0.timeIntervalSince(now) <= 86_400 }
    let list = Array(airports.prefix(6))
    return TerminalMapPrefetchPlan(airports: list, urgent: urgent && !list.isEmpty)
}
