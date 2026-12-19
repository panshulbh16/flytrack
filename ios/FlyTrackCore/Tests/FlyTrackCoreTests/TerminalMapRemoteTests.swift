import Foundation
import XCTest
@testable import FlyTrackCore

// P4 section 4a on iOS: on-demand terminal maps (TerminalMapRemote.swift). Answers are shaped as
// supabase/functions/terminal-map/handler.ts builds them; the same cases as Android's TerminalMapTest.kt.

private func sampleGeojson() throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "terminal_map_sample", withExtension: "geojson", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private enum Bodies {
    static func ok(etag: String = "e1", stale: Bool = false) throws -> TerminalMapHTTP {
        let geo = String(decoding: try sampleGeojson(), as: UTF8.self)
        let text = """
        {"iata":"DEL","icao":"VIDP","status":"ok","attribution":"© OpenStreetMap contributors (ODbL)","license":"ODbL-1.0",\
        "etag":"\(etag)","bytes":1234,"feature_counts":{"terminals":1,"gates":2,"pois":3},"fetched_at":"2026-11-20T00:00:00Z",\
        "osm_timestamp":null,"stale":\(stale),"refreshing":\(stale),"geojson":\(geo)}
        """
        return TerminalMapHTTP(status: 200, body: Data(text.utf8), etag: "\"\(etag)\"")
    }

    static let empty = TerminalMapHTTP(status: 200, body: Data("""
    {"iata":"GOI","icao":"VOGO","status":"empty","available":false,"feature_counts":null,"empty_reason":"no_terminals",\
    "fetched_at":"2026-11-20T00:00:00Z","stale":false,"attribution":"x","refreshing":false}
    """.utf8))
    static let building = TerminalMapHTTP(
        status: 202, body: Data(#"{"iata":"PNQ","status":"building","retry_after_s":10,"attribution":"x"}"#.utf8), retryAfter: 10
    )
    static let pro = TerminalMapHTTP(status: 402, body: Data(#"{"error":"pro_required"}"#.utf8))
    static let unknown = TerminalMapHTTP(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))
    static let unavailable = TerminalMapHTTP(
        status: 503, body: Data(#"{"error":"map_unavailable","iata":"DEL","status":"error","retry_after_s":120,"detail":"x"}"#.utf8), retryAfter: 120
    )
    static let notModified = TerminalMapHTTP(status: 304, body: Data(), etag: "\"e1\"")
}

@MainActor
private final class FakeBundle: TerminalMapLoading {
    var files: [String: Data] = [:]
    func geojson(iata: String) async -> Data? { files[iata.uppercased()] }
}

@MainActor
private final class FakeFetcher: TerminalMapFetching {
    var results: [TerminalMapFetchResult] = []
    var calls: [(iata: String, ifNoneMatch: String?, background: Bool)] = []
    var flightIDs: [String?] = []
    func fetch(iata: String, ifNoneMatch: String?, background: Bool, flightID: String?) async -> TerminalMapFetchResult {
        flightIDs.append(flightID)
        calls.append((iata, ifNoneMatch, background))
        return results.isEmpty ? .failed : results.removeFirst()
    }
}

@MainActor
private final class TestTimeline {
    var now = Date(timeIntervalSince1970: 1_795_000_000)
    func advance(days: Double) { now = now.addingTimeInterval(days * 86_400) }
}

private func tempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("tm-\(UUID().uuidString)", isDirectory: true)
}

final class TerminalMapAnswerTests: XCTestCase {
    func testParsesEveryAnswerOfTheContract() throws {
        guard case let .map(geojson, etag, stale) = parseTerminalMapAnswer(try Bodies.ok()) else { return XCTFail("map") }
        XCTAssertEqual(etag, "e1")
        XCTAssertFalse(stale)
        XCTAssertNotNil(parseTerminalMap(geojson, iata: "DEL"))
        guard case .map(_, _, true) = parseTerminalMapAnswer(try Bodies.ok(stale: true)) else { return XCTFail("stale") }
        XCTAssertEqual(parseTerminalMapAnswer(Bodies.empty), .empty)
        XCTAssertEqual(parseTerminalMapAnswer(Bodies.building), .building(retryAfter: 10))
        XCTAssertEqual(parseTerminalMapAnswer(Bodies.pro), .proRequired)
        XCTAssertEqual(parseTerminalMapAnswer(Bodies.unknown), .unknownAirport)
        XCTAssertEqual(parseTerminalMapAnswer(TerminalMapHTTP(status: 400, body: Data(#"{"error":"bad_input"}"#.utf8))), .unknownAirport)
        XCTAssertEqual(parseTerminalMapAnswer(Bodies.unavailable), .unavailable)
        XCTAssertEqual(parseTerminalMapAnswer(Bodies.notModified), .notModified)
        XCTAssertEqual(parseTerminalMapAnswer(TerminalMapHTTP(status: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))), .unavailable)
        XCTAssertEqual(parseTerminalMapAnswer(TerminalMapHTTP(status: 200, body: Data("<html>".utf8))), .unavailable)
        XCTAssertEqual(
            parseTerminalMapAnswer(TerminalMapHTTP(status: 200, body: Data(#"{"status":"ok","geojson":{"type":"Feature"}}"#.utf8))), .unavailable
        )
        XCTAssertEqual(parseTerminalMapAnswer(TerminalMapHTTP(status: 202, body: Data(), retryAfter: 7)), .building(retryAfter: 7))
        XCTAssertEqual(parseTerminalMapAnswer(TerminalMapHTTP(status: 202, body: Data())), .building(retryAfter: 10))
        // The ETag header is used when the body has none.
        let headerOnly = TerminalMapHTTP(
            status: 200, body: Data(#"{"status":"ok","geojson":{"type":"FeatureCollection","features":[]}}"#.utf8), etag: #"W/"abc""#
        )
        guard case .map(_, "abc", _) = parseTerminalMapAnswer(headerOnly) else { return XCTFail("etag") }
        XCTAssertEqual(terminalMapIfNoneMatch("abc"), #""abc""#)
        XCTAssertNil(terminalMapIfNoneMatch(nil))
        XCTAssertTrue(TerminalMapContract.isValidIATA("del"))
        XCTAssertFalse(TerminalMapContract.isValidIATA("../"))
        XCTAssertFalse(TerminalMapContract.isValidIATA("DELH"))
    }

    func testBackoffHonoursRetryAfterAndStopsAfterAboutAMinute() {
        var waited: TimeInterval = 0
        var delays: [TimeInterval] = []
        var attempt = 0
        while let d = terminalMapBuildingDelay(attempt: attempt, retryAfter: 10, waited: waited) {
            delays.append(d)
            waited += d
            attempt += 1
        }
        XCTAssertEqual(delays, [10, 10, 10, 15, 15])
        XCTAssertEqual(terminalMapBuildingDelay(attempt: 0, retryAfter: 0, waited: 0), 3)
        XCTAssertEqual(terminalMapBuildingDelay(attempt: 0, retryAfter: 300, waited: 0), 20)
    }
}

final class FileTerminalMapCacheTests: XCTestCase {
    func testSavesReadsTouchesAndExpires() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileTerminalMapCache(directory: dir)
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(cache.read("DEL"))
        try cache.saveMap("del", geojson: Data("{}".utf8), etag: "e1", checkedAt: t0)
        let saved = try XCTUnwrap(cache.read("DEL"))
        XCTAssertFalse(saved.empty)
        XCTAssertEqual(saved.etag, "e1")
        XCTAssertEqual(saved.geojson, Data("{}".utf8))
        XCTAssertTrue(saved.isFresh(now: t0.addingTimeInterval(TerminalMapContract.cacheMaxAge - 1)))
        XCTAssertFalse(saved.isFresh(now: t0.addingTimeInterval(TerminalMapContract.cacheMaxAge)))
        cache.touch("DEL", checkedAt: Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(cache.read("DEL")?.checkedAt, Date(timeIntervalSince1970: 5_000))

        try cache.saveEmpty("GOI", checkedAt: t0)
        let empty = try XCTUnwrap(cache.read("goi"))
        XCTAssertTrue(empty.empty)
        XCTAssertNil(empty.geojson)
        XCTAssertTrue(empty.isFresh(now: t0.addingTimeInterval(TerminalMapContract.emptyMaxAge - 1)))
        XCTAssertFalse(empty.isFresh(now: t0.addingTimeInterval(TerminalMapContract.emptyMaxAge)))
        XCTAssertNil(cache.read("../x"))
        XCTAssertThrowsError(try cache.saveEmpty("../x", checkedAt: t0))
    }

    func testBrokenMetaIsAMissAndOldestArePruned() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileTerminalMapCache(directory: dir, maxAirports: 2)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ nope".utf8).write(to: dir.appendingPathComponent("BOM.meta.json"))
        XCTAssertNil(cache.read("BOM"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("BOM.meta.json"))
        try cache.saveMap("DEL", geojson: Data("{}".utf8), etag: nil, checkedAt: Date(timeIntervalSince1970: 1))
        try cache.saveMap("BLR", geojson: Data("{}".utf8), etag: nil, checkedAt: Date(timeIntervalSince1970: 3))
        try cache.saveMap("HYD", geojson: Data("{}".utf8), etag: nil, checkedAt: Date(timeIntervalSince1970: 2))
        XCTAssertNil(cache.read("DEL"))
        XCTAssertNotNil(cache.read("BLR"))
        XCTAssertNotNil(cache.read("HYD"))
    }

    func testTheAirportJustSavedIsNeverPrunedEvenWhenBackDated() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileTerminalMapCache(directory: dir, maxAirports: 2)
        try cache.saveMap("DEL", geojson: Data("{}".utf8), etag: nil, checkedAt: Date(timeIntervalSince1970: 100))
        try cache.saveMap("BLR", geojson: Data("{}".utf8), etag: nil, checkedAt: Date(timeIntervalSince1970: 200))
        // A map the server called stale is saved with a back-dated checkedAt: it must still be on disk.
        try cache.saveMap("HYD", geojson: Data("{}".utf8), etag: nil, checkedAt: Date(timeIntervalSince1970: 1))
        XCTAssertNotNil(cache.read("HYD"))
        XCTAssertNil(cache.read("DEL"))
        XCTAssertNotNil(cache.read("BLR"))
        try cache.saveEmpty("GOI", checkedAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(cache.read("GOI")?.empty, true)
    }
}

@MainActor
final class TerminalMapRepositoryTests: XCTestCase {
    private var dir: URL!
    private let bundle = FakeBundle()
    private let fetcher = FakeFetcher()
    private let clock = TestTimeline()

    override func setUp() async throws {
        dir = tempDirectory()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func repo() -> TerminalMapRepository {
        let clock = self.clock
        return TerminalMapRepository(bundled: bundle, cache: FileTerminalMapCache(directory: dir), fetcher: fetcher, now: { clock.now })
    }

    func testTrialAndPassAuthorizeEachFlightBeforeUsingAnyLocalMap() async throws {
        bundle.files["DEL"] = try sampleGeojson()
        let source = repo()
        fetcher.results = [.http(try Bodies.ok()), .http(try Bodies.ok()), .http(Bodies.pro)]
        for id in ["trial", "pass"] {
            guard case .ready(_, .network, false) = await source.load(iata: "DEL", flightID: id) else {
                return XCTFail("Expected airport map for authorized flight")
            }
        }
        let denied = await source.load(iata: "DEL", flightID: "other")
        XCTAssertEqual(denied, .proRequired)
        XCTAssertEqual(fetcher.flightIDs, ["trial", "pass", "other"])
    }

    func testBundledFileWinsWithoutTheNetwork() async throws {
        bundle.files["DEL"] = try sampleGeojson()
        guard case .ready(_, .bundled, false) = await repo().load(iata: "del") else { return XCTFail("bundled") }
        XCTAssertTrue(fetcher.calls.isEmpty)
        let invalid = await repo().load(iata: "x")
        XCTAssertEqual(invalid, .notAvailable)
    }

    func testDownloadsSavesAndServesTheCopyFor30Days() async throws {
        let repo = repo()
        fetcher.results = [.http(try Bodies.ok())]
        guard case .ready(let data, .network, false) = await repo.load(iata: "DEL") else { return XCTFail("network") }
        XCTAssertNotNil(parseTerminalMap(data, iata: "DEL"))
        XCTAssertEqual(fetcher.calls.count, 1)
        XCTAssertNil(fetcher.calls[0].ifNoneMatch)
        XCTAssertFalse(fetcher.calls[0].background)

        clock.advance(days: 29)
        guard case .ready(_, .cache, false) = await repo.load(iata: "DEL") else { return XCTFail("cache") }
        XCTAssertEqual(fetcher.calls.count, 1)

        clock.advance(days: 2)
        fetcher.results = [.http(Bodies.notModified)]
        guard case .ready(_, .cache, false) = await repo.load(iata: "DEL") else { return XCTFail("304") }
        XCTAssertEqual(fetcher.calls.last?.ifNoneMatch, #""e1""#)
        guard case .ready(_, .cache, false) = await repo.load(iata: "DEL") else { return XCTFail("touched") }
        XCTAssertEqual(fetcher.calls.count, 2)
    }

    func testAStaleServerCopyIsAskedForAgainAfterADay() async throws {
        let repo = repo()
        fetcher.results = [.http(try Bodies.ok(stale: true)), .http(try Bodies.ok(etag: "e2"))]
        _ = await repo.load(iata: "DEL")
        clock.advance(days: 0.9)
        guard case .ready(_, .cache, _) = await repo.load(iata: "DEL") else { return XCTFail("cache") }
        clock.advance(days: 0.2)
        guard case .ready(_, .network, _) = await repo.load(iata: "DEL") else { return XCTFail("refetch") }
        XCTAssertEqual(fetcher.calls.count, 2)
    }

    func testOfflineOrServerTroubleFallsBackToAnOldCopy() async throws {
        let repo = repo()
        fetcher.results = [.http(try Bodies.ok())]
        _ = await repo.load(iata: "DEL")
        clock.advance(days: 31)
        for result in [TerminalMapFetchResult.offline, .failed, .http(Bodies.unavailable), .http(Bodies.building)] {
            fetcher.results = [result]
            guard case .ready(_, .cache, true) = await repo.load(iata: "DEL") else { return XCTFail("\(result)") }
        }
    }

    func testStatesWithoutACopy() async {
        let repo = repo()
        let cases: [(TerminalMapFetchResult, TerminalMapLoadResult)] = [
            (.http(Bodies.building), .building(retryAfter: 10)),
            (.http(Bodies.pro), .proRequired),
            (.http(Bodies.unknown), .notAvailable),
            (.http(Bodies.unavailable), .unavailable),
            (.offline, .offline),
            (.notConfigured, .notAvailable),
            (.failed, .unavailable),
            (.http(TerminalMapHTTP(status: 200, body: Data(#"{"status":"ok","geojson":{"type":"Feature"}}"#.utf8))), .unavailable),
        ]
        for (answer, expected) in cases {
            fetcher.results = [answer]
            let result = await repo.load(iata: "PNQ")
            XCTAssertEqual(result, expected, "\(answer)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("PNQ.geojson").path))
    }

    func testEmptyIsRememberedForAWeek() async throws {
        let repo = repo()
        fetcher.results = [.http(Bodies.empty)]
        let first = await repo.load(iata: "GOI")
        XCTAssertEqual(first, .empty)
        clock.advance(days: 6)
        let second = await repo.load(iata: "GOI")
        XCTAssertEqual(second, .empty)
        XCTAssertEqual(fetcher.calls.count, 1)
        clock.advance(days: 2)
        fetcher.results = [.http(try Bodies.ok())]
        guard case .ready = await repo.load(iata: "GOI") else { return XCTFail("refetch") }
    }

    func testPrefetchStaysOffCellularUnlessUrgent() async throws {
        let repo = repo()
        fetcher.results = [.http(try Bodies.ok()), .http(Bodies.building)]
        let building = await repo.prefetch(TerminalMapPrefetchPlan(airports: ["DEL", "PNQ"], urgent: false))
        XCTAssertEqual(building, ["PNQ"])
        XCTAssertEqual(fetcher.calls.map(\.background), [true, true])
        fetcher.results = [.http(Bodies.pro)]
        let none = await repo.prefetch(TerminalMapPrefetchPlan(airports: ["BOM", "BLR"], urgent: true))
        XCTAssertEqual(none, [])
        XCTAssertEqual(fetcher.calls.count, 3, "Pro required stops the run")
        XCTAssertEqual(fetcher.calls.last?.background, false)
    }
}

@MainActor
private final class ScriptedSource: TerminalMapProviding {
    var results: [TerminalMapLoadResult]
    var calls = 0
    init(_ results: [TerminalMapLoadResult]) { self.results = results }
    func load(iata: String, flightID: String?) async -> TerminalMapLoadResult {
        calls += 1
        return results.count > 1 ? results.removeFirst() : results[0]
    }
}

private final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TimeInterval] = []
    func add(_ value: TimeInterval) { lock.lock(); values.append(value); lock.unlock() }
    var all: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return values }
}

@MainActor
final class TerminalMapBuildingModelTests: XCTestCase {
    func testBuildingRetriesUntilReady() async throws {
        let source = ScriptedSource([.building(retryAfter: 10), .building(retryAfter: 10), .ready(try sampleGeojson(), origin: .network, stale: false)])
        let log = SleepLog()
        let model = TerminalMapModel(request: TerminalMapRequest(iata: "DEL", gate: "12", terminal: "T3"), source: source, sleep: { log.add($0) })
        var phases: [TerminalMapPhase] = []
        model.onChange = { phases.append($0.phase) }
        await model.load()
        XCTAssertEqual(model.state.phase, .ready)
        XCTAssertEqual(model.state.origin, .network)
        XCTAssertEqual(model.state.gateFeatures.map(\.id), ["node/7"])
        XCTAssertEqual(log.all, [10, 10])
        XCTAssertEqual(source.calls, 3)
        XCTAssertEqual(phases.first, .building)
    }

    func testBuildingGivesUpAfterAboutAMinuteAndRetryStartsOver() async {
        let source = ScriptedSource([.building(retryAfter: 10)])
        let log = SleepLog()
        let model = TerminalMapModel(request: TerminalMapRequest(iata: "PNQ"), source: source, sleep: { log.add($0) })
        await model.load()
        XCTAssertEqual(model.state.phase, .buildingSlow)
        XCTAssertEqual(source.calls, 6)
        XCTAssertEqual(log.all.reduce(0, +), 60)
        source.results = [.empty]
        await model.retry()
        XCTAssertEqual(model.state.phase, .empty)
    }

    func testEveryOtherStateAndAStaleCopy() async throws {
        let mapping: [(TerminalMapLoadResult, TerminalMapPhase)] = [
            (.empty, .empty), (.proRequired, .proRequired), (.notAvailable, .notAvailable), (.offline, .offline), (.unavailable, .unavailable),
        ]
        for (result, phase) in mapping {
            let model = TerminalMapModel(request: TerminalMapRequest(iata: "PNQ"), source: ScriptedSource([result]), sleep: { _ in })
            await model.load()
            XCTAssertEqual(model.state.phase, phase)
        }
        let stale = TerminalMapModel(
            request: TerminalMapRequest(iata: "DEL"), source: ScriptedSource([.ready(try sampleGeojson(), origin: .cache, stale: true)]), sleep: { _ in }
        )
        await stale.load()
        XCTAssertEqual(stale.state.phase, .ready)
        XCTAssertTrue(stale.state.stale)
    }
}

final class TerminalMapPrefetchPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    private func item(_ id: String, _ dep: String, _ arr: String, departsInHours hours: Double, archived: Bool = false) -> TrackedFlightDetails {
        var flight = Flight(
            id: id, carrierIata: "6E", flightNumber: "1", flightDate: LocalDate.parse("2026-11-28")!,
            depIata: dep, arrIata: arr, airlineName: nil, status: .scheduled
        )
        flight.schedDep = now.addingTimeInterval(hours * 3600)
        flight.schedArr = now.addingTimeInterval((hours + 2) * 3600)
        let tracking = TrackedFlight(id: "t-\(id)", userId: "u", flightId: id, archivedAt: archived ? now : nil)
        return TrackedFlightDetails(tracking: tracking, flight: flight)
    }

    func testUpcomingAirportsSoonestFirstProOnly() {
        let list = [
            item("a", "BOM", "BLR", departsInHours: 72),
            item("b", "DEL", "BOM", departsInHours: 10),
            item("c", "HYD", "MAA", departsInHours: 240),
            item("d", "CCU", "COK", departsInHours: -5),
            item("e", "AMD", "GOI", departsInHours: 24, archived: true),
        ]
        let plan = terminalMapPrefetchPlan(list, isPro: true, now: now)
        XCTAssertEqual(plan.airports, ["DEL", "BOM", "BLR"])
        XCTAssertTrue(plan.urgent)
        XCTAssertEqual(terminalMapPrefetchPlan(list, isPro: false, now: now), .none)
        let later = terminalMapPrefetchPlan([list[0]], isPro: true, now: now)
        XCTAssertEqual(later.airports, ["BOM", "BLR"])
        XCTAssertFalse(later.urgent)
        let many = (1...5).map { item("f\($0)", "A\($0)A", "B\($0)B", departsInHours: Double($0)) }
        XCTAssertEqual(terminalMapPrefetchPlan(many, isPro: true, now: now).airports.count, 6)
    }
}
