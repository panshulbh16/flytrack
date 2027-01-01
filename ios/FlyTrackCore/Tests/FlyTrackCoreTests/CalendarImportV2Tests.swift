import Foundation
import XCTest
@testable import FlyTrackCore

// Calendar import v2 ("Find my flights", docs/CALENDAR_IMPORT_V2_CONTRACTS.md) on iOS: finds (section 3, every worked
// example of 3.7), auto-pick and the bulk runner (section 5), logbook JSON (section 4), auto-pickup (section 6), the
// screen model, Passport `sources` and the past prefill of Add flight. The same cases as Android's CalendarFindsTest,
// CalendarBulkTest, CalendarLogbookTest and CalendarAutoPickupTest.

// MARK: - helpers

private let v2Airports: [String: CatalogAirport] = {
    func a(_ iata: String, _ city: String, _ country: String, _ lat: Double, _ lon: Double, _ tz: String) -> CatalogAirport {
        CatalogAirport(iata: iata, name: "\(city) Airport", city: city, country: country, lat: lat, lon: lon, tz: tz)
    }
    let list = [
        a("DEL", "New Delhi", "IN", 28.5665, 77.1031, "Asia/Kolkata"),
        a("BOM", "Mumbai", "IN", 19.0887, 72.8679, "Asia/Kolkata"),
        a("BLR", "Bengaluru", "IN", 13.1986, 77.7066, "Asia/Kolkata"),
        a("COK", "Kochi", "IN", 10.152, 76.4019, "Asia/Kolkata"),
        a("SIN", "Singapore", "SG", 1.3644, 103.9915, "Asia/Singapore"),
        a("DXB", "Dubai", "AE", 25.2532, 55.3657, "Asia/Dubai"),
        a("LHR", "London", "GB", 51.47, -0.4543, "Europe/London"),
        a("JFK", "New York", "US", 40.6413, -73.7781, "America/New_York"),
        a("FRA", "Frankfurt", "DE", 50.0379, 8.5622, "Europe/Berlin"),
    ]
    return Dictionary(uniqueKeysWithValues: list.map { ($0.iata, $0) })
}()

private let v2Today = LocalDate(year: 2026, month: 12, day: 1)

private func day(_ text: String) -> LocalDate { LocalDate.parse(text)! }

/// A parser candidate built by hand, so these tests pin the find rules rather than the parser.
/// `at` is "2026-12-12T06:00" (stated local departure); `allDay` is "2026-12-12".
private func cand(
    _ id: String, _ number: String = "", from: String? = nil, to: String? = nil, at: String? = nil, allDay: String? = nil,
    issues: [CalendarReviewIssue] = [], leg: Int? = nil, legCount: Int? = nil
) -> CalendarCandidate {
    CalendarCandidate(
        sourceId: "device:\(id)", from: from.flatMap { v2Airports[$0] }, to: to.flatMap { v2Airports[$0] }, legs: [], legDetails: [],
        startInstant: nil, endInstant: nil, departLocal: at ?? "", arriveLocal: "", number: number,
        needsReview: false, requiresCorrection: false, issues: issues, sortDate: at ?? allDay ?? "", allDayDate: allDay,
        leg: leg, legCount: legCount
    )
}

private func build(_ candidates: [CalendarCandidate], tracked: [Flight] = [], known: LogbookKnown = .empty) -> CalendarFinds {
    buildCalendarFinds(candidates, trackedUpcoming: tracked, known: known, today: v2Today)
}

private func leg(_ id: String, _ carrier: String = "6E", _ number: String = "2341", date: String = "2026-12-12", dep: String = "DEL", arr: String = "BOM") -> Flight {
    Flight(id: id, carrierIata: carrier, flightNumber: number, flightDate: day(date), depIata: dep, arrIata: arr)
}

private func tracked(_ flight: Flight) -> TrackedFlightDetails {
    TrackedFlightDetails(tracking: TrackedFlight(id: "t-\(flight.id)", userId: "user-1", flightId: flight.id), flight: flight)
}

private func row(_ id: String, _ flight: String = "6E 2341", date: String = "2026-12-12", from: String? = nil, to: String? = nil) -> CalendarUpcomingRow {
    CalendarUpcomingRow(id: id, flight: flight, date: day(date), fromIata: from, toIata: to)
}

/// Search answers by flight text, track answers by flight id; records the order of calls.
@MainActor
final class ScriptedFlights: FlightRepository {
    var tracked: [TrackedFlightDetails] = []
    var searchResults: [String: SearchResult] = [:]
    var defaultSearch: SearchResult = .notFound
    var trackResults: [String: TrackResult] = [:]
    var defaultTrack: TrackResult = .tracked(TrackedFlight(id: "t", userId: "u", flightId: "x"))
    var onLookup: (() -> Void)?
    var searches: [String] = []
    var tracks: [(String, TrackSource)] = []
    /// `tracking_quota()`; nil = unknown (offline, old server).
    var quota: TrackingQuota?
    var quotaCalls = 0

    func trackedFlights() async -> [TrackedFlightDetails] { tracked }
    func trackingQuota() async -> TrackingQuota? {
        quotaCalls += 1
        return quota
    }
    func trackedFlight(flightId: String) async -> TrackedFlightDetails? { nil }
    func flight(id: String) async -> Flight? { nil }
    func search(flightText: String, date: LocalDate) async -> SearchResult {
        searches.append(flightText)
        onLookup?()
        return searchResults[flightText] ?? defaultSearch
    }
    func track(flightId: String, extras: TrackExtras) async -> TrackResult {
        tracks.append((flightId, extras.source))
        return trackResults[flightId] ?? defaultTrack
    }
    func untrack(flightId: String) async -> ActionResult { .success }
    func archive(flightId: String, archived: Bool) async -> ActionResult { .success }
    func updateNotifyPrefs(flightId: String, prefs: [AlertType: Bool]) async -> ActionResult { .success }
    func updateTrackingDetails(flightId: String, extras: TrackExtras) async -> ActionResult { .success }
    func refresh() async -> ActionResult { .success }
    func applyServerSync(flightId: String, compactFlightJSON: String?) async -> ActionResult { .success }
}

@MainActor
final class FakeLogbook: LogbookRepository {
    var mine: RemoteResult<MyLogbook> = .ok(.empty)
    /// nil: every leg is inserted.
    var addAnswer: RemoteResult<AddLegsAnswer>?
    var batches: [[LogbookLegRequest]] = []
    var deleteAnswer: RemoteResult<Bool> = .ok(true)
    var deleted: [String] = []

    func addLegs(_ legs: [LogbookLegRequest]) async -> RemoteResult<AddLegsAnswer> {
        batches.append(legs)
        if let addAnswer { return addAnswer }
        return .ok(AddLegsAnswer(
            inserted: legs.count, skipped: 0,
            results: legs.indices.map { .inserted(id: "leg-\(batches.count)-\($0)") }, distanceKm: legs.count * 1138
        ))
    }
    func deleteLeg(id: String) async -> RemoteResult<Bool> {
        deleted.append(id)
        return deleteAnswer
    }
    func myLogbook() async -> RemoteResult<MyLogbook> { mine }
}

// MARK: - finds (section 3)

final class CalendarFindsTests: XCTestCase {
    func testE1SameNumberTwiceKeepsTheFirstId() throws {
        let finds = build([
            cand("e1b", "6E-2341", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
            cand("e1a", "6E 2341", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
        ])
        XCTAssertEqual(finds.upcoming.count, 1)
        let f = try XCTUnwrap(finds.upcoming.first)
        XCTAssertEqual(f.id, "device:e1a")
        XCTAssertEqual(f.nKey, "n:6E2341:2026-12-12")
        XCTAssertEqual(f.flight, "6E 2341")
        XCTAssertEqual(f.carrier, "6E")
        XCTAssertEqual(f.number, "2341")
        XCTAssertEqual(f.kind, .upcoming)
        XCTAssertEqual(f.confidence, .confident)
        XCTAssertEqual(f.state, .new)
        XCTAssertTrue(f.selected)
        XCTAssertEqual(f.departTime, "06:00")
        XCTAssertEqual(f.action, .byNumber(flight: "6E 2341", date: day("2026-12-12")))
    }

    func testE2LeadingZerosGoAndThePastIsKept() throws {
        let f = try XCTUnwrap(build([cand("e2", "SQ 0509", from: "SIN", to: "DEL", at: "2026-03-03T10:00")]).past.first)
        XCTAssertEqual(f.flight, "SQ 509")
        XCTAssertEqual(f.nKey, "n:SQ509:2026-03-03")
        XCTAssertEqual(f.kind, .past)
        XCTAssertEqual(f.confidence, .confident)
        XCTAssertTrue(f.selected)
        XCTAssertEqual(f.action, .nothing)
    }

    func testE3NumberedBeatsUnnumberedOnTheSameRoute() {
        let finds = build([
            cand("a-unnumbered", from: "DEL", to: "BOM", at: "2026-12-12T05:00"),
            cand("z-numbered", "6E 2341", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
        ])
        XCTAssertEqual(finds.upcoming.map(\.id), ["device:z-numbered"])
    }

    func testE4TwoUnnumberedOnOneRouteAndDayAreOneFind() throws {
        let finds = build([
            cand("e4a", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
            cand("e4b", from: "DEL", to: "BOM", at: "2026-12-12T18:00"),
        ])
        XCTAssertEqual(finds.upcoming.count, 1)
        let f = try XCTUnwrap(finds.upcoming.first)
        XCTAssertEqual(f.id, "device:e4a")
        XCTAssertEqual(f.confidence, .needsDetails)
        XCTAssertFalse(f.selected)
        XCTAssertFalse(f.isSelectable)
        XCTAssertEqual(f.action, .byRoute(from: "DEL", to: "BOM", date: day("2026-12-12")))
        XCTAssertEqual(f.action.prefill?.routeFrom, "DEL")
        XCTAssertEqual(f.action.prefill?.routeTo, "BOM")
    }

    func testE5TwoNumbersOnOneRouteAndDayAreTwoFlights() {
        let finds = build([
            cand("e5a", "6E 101", from: "DEL", to: "BOM", at: "2026-06-05T06:00"),
            cand("e5b", "6E 205", from: "DEL", to: "BOM", at: "2026-06-05T09:00"),
        ])
        XCTAssertEqual(finds.past.map(\.flight), ["6E 205", "6E 101"], "past: time descending")
    }

    func testE6OnlyADestinationIsKeptWithoutAnAction() throws {
        let f = try XCTUnwrap(build([cand("e6", to: "COK", allDay: "2026-12-20", issues: [.noFrom, .untimed])]).upcoming.first)
        XCTAssertNil(f.from)
        XCTAssertEqual(f.to?.iata, "COK")
        XCTAssertEqual(f.confidence, .needsDetails)
        XCTAssertEqual(f.action, .nothing)
        XCTAssertNil(f.action.prefill)
    }

    func testE7SplitLegTakesTheFirstLegsDateAndIsUnsure() {
        let finds = build([
            cand("e7:leg1", "EK 565", from: "BLR", to: "DXB", at: "2026-02-10T22:00", issues: [], leg: 1, legCount: 2),
            cand("e7:leg2", "EK 1", from: "DXB", to: "LHR", issues: [], leg: 2, legCount: 2),
        ])
        XCTAssertEqual(finds.past.count, 2)
        let leg1 = finds.past.first { $0.id == "device:e7:leg1" }
        let leg2 = finds.past.first { $0.id == "device:e7:leg2" }
        XCTAssertEqual(leg1?.date, day("2026-02-10"))
        XCTAssertEqual(leg1?.dateInherited, false)
        XCTAssertEqual(leg1?.confidence, .confident)
        XCTAssertEqual(leg2?.date, day("2026-02-10"))
        XCTAssertEqual(leg2?.dateInherited, true)
        XCTAssertEqual(leg2?.confidence, .unsure)
        XCTAssertEqual(leg2?.selected, false)
        XCTAssertEqual(leg2?.isSelectable, true)
        XCTAssertEqual(finds.past.map(\.id), ["device:e7:leg1", "device:e7:leg2"], "same day: 22:00 before no time")
    }

    func testE8ToE10KnownMarksPastFindsInPassport() {
        let known = LogbookKnown(
            n: ["n:AI101:2026-11-20"],
            rAny: ["r:DEL-BOM:2026-10-02", "r:DEL-JFK:2026-11-20"],
            rUnnumbered: ["r:BLR-COK:2026-09-01"]
        )
        let finds = build([
            cand("e8", "AI 101", from: "DEL", to: "JFK", at: "2026-11-20T02:00"),
            cand("e9", from: "DEL", to: "BOM", at: "2026-10-02T06:00"),
            cand("e10", "6E 103", from: "BLR", to: "COK", at: "2026-09-01T06:00"),
            cand("free", "6E 104", from: "DEL", to: "BOM", at: "2026-10-03T06:00"),
        ], known: known)
        let byId = Dictionary(uniqueKeysWithValues: finds.past.map { ($0.id, $0) })
        XCTAssertEqual(byId["device:e8"]?.state, .inPassport)
        XCTAssertEqual(byId["device:e8"]?.selected, false)
        XCTAssertEqual(byId["device:e8"]?.isSelectable, false)
        XCTAssertEqual(byId["device:e9"]?.state, .inPassport)
        XCTAssertEqual(byId["device:e10"]?.state, .inPassport)
        XCTAssertEqual(byId["device:free"]?.state, .new)
    }

    func testANumberedFindIsNotInPassportByAnotherNumberOnTheRoute() {
        // r_any lists a numbered leg on the route: a different number is a different flight (rule 1.1).
        let finds = build([cand("x", "6E 103", from: "DEL", to: "BOM", at: "2026-10-02T06:00")],
                          known: LogbookKnown(n: ["n:6E999:2026-10-02"], rAny: ["r:DEL-BOM:2026-10-02"]))
        XCTAssertEqual(finds.past.first?.state, .new)
    }

    func testE11AndTheWindowEdges() {
        let finds = build([
            cand("e11", "6E 2341", from: "DEL", to: "BOM", at: "2027-12-05T06:00"),
            cand("last", "6E 1", from: "DEL", to: "BOM", allDay: "2027-12-01"),
            cand("first", "6E 2", from: "DEL", to: "BOM", allDay: "2025-12-01"),
            cand("before", "6E 3", from: "DEL", to: "BOM", allDay: "2025-11-30"),
            cand("today", "6E 4", from: "DEL", to: "BOM", allDay: "2026-12-01"),
            cand("yesterday", "6E 5", from: "DEL", to: "BOM", allDay: "2026-11-30"),
        ])
        XCTAssertEqual(finds.upcoming.map(\.id), ["device:today", "device:last"], "today is upcoming")
        XCTAssertEqual(finds.past.map(\.id), ["device:yesterday", "device:first"])
    }

    func testE12NumberWithoutAirportsIsConfident() throws {
        let f = try XCTUnwrap(build([cand("e12", "6E 2341", allDay: "2026-12-12", issues: [.noFrom, .noTo, .untimed])]).upcoming.first)
        XCTAssertNil(f.from)
        XCTAssertNil(f.to)
        XCTAssertEqual(f.confidence, .confident)
        XCTAssertTrue(f.selected)
    }

    func testDroppedWithoutNumberAndAirportOrWithoutDate() {
        let finds = build([
            cand("nothing", allDay: "2026-12-12"),
            cand("nodate", "6E 2341", from: "DEL", to: "BOM"),
        ])
        XCTAssertTrue(finds.isEmpty)
    }

    func testConfidenceTable() {
        let finds = build([
            cand("u-conflict", "6E 1", from: "DEL", to: "BOM", at: "2026-12-10T06:00", issues: [.conflict]),
            cand("u-same", "6E 2", from: "DEL", to: "DEL", at: "2026-12-10T07:00", issues: [.sameAirport]),
            cand("u-multi", "6E 3", from: "DEL", to: "BOM", at: "2026-12-10T08:00", issues: [.multiLeg, .untimed, .statedTimes]),
            cand("p-noroute", "6E 4", from: "DEL", at: "2026-05-01T06:00"),
            cand("p-unnumbered", from: "BLR", to: "COK", at: "2026-05-02T06:00"),
            cand("p-conflict", from: "BLR", to: "DEL", at: "2026-05-03T06:00", issues: [.conflict]),
            cand("p-nothing", from: "BLR", at: "2026-05-04T06:00"),
        ])
        let all = Dictionary(uniqueKeysWithValues: finds.all.map { ($0.id, $0) })
        XCTAssertEqual(all["device:u-conflict"]?.confidence, .unsure)
        XCTAssertEqual(all["device:u-same"]?.confidence, .unsure)
        XCTAssertEqual(all["device:u-multi"]?.confidence, .confident, "untimed, multi-leg, stated times do not lower it")
        XCTAssertEqual(all["device:p-noroute"]?.confidence, .needsDetails)
        XCTAssertEqual(all["device:p-noroute"]?.action, .pastByNumber(flight: "6E 4", date: day("2026-05-01")))
        XCTAssertEqual(all["device:p-noroute"]?.action.prefill?.past, true)
        XCTAssertEqual(all["device:p-noroute"]?.action.prefill?.flight, "6E 4")
        XCTAssertEqual(all["device:p-unnumbered"]?.confidence, .confident, "a number is optional for the logbook")
        XCTAssertEqual(all["device:p-conflict"]?.confidence, .unsure)
        XCTAssertEqual(all["device:p-nothing"]?.action, CalendarFindAction.nothing)
    }

    func testSortOrders() {
        let finds = build([
            cand("u3", "6E 3", from: "DEL", to: "BOM", allDay: "2026-12-12"),
            cand("u2", "6E 2", from: "DEL", to: "BOM", at: "2026-12-12T18:00"),
            cand("u1", "6E 1", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
            cand("u0", "6E 9", from: "DEL", to: "BOM", allDay: "2026-12-05"),
            cand("p3", "6E 13", from: "DEL", to: "BOM", allDay: "2026-06-05"),
            cand("p2", "6E 12", from: "DEL", to: "BOM", at: "2026-06-05T06:00"),
            cand("p1", "6E 11", from: "DEL", to: "BOM", at: "2026-06-05T18:00"),
            cand("p0", "6E 19", from: "DEL", to: "BOM", allDay: "2026-07-01"),
        ])
        XCTAssertEqual(finds.upcoming.map(\.id), ["device:u0", "device:u1", "device:u2", "device:u3"])
        XCTAssertEqual(finds.past.map(\.id), ["device:p0", "device:p1", "device:p2", "device:p3"])
    }

    func testTrackedStateWithNumberAndRoute() {
        let finds = build([
            cand("n", "6E 2341", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
            cand("r", from: "BLR", to: "COK", at: "2026-12-13T06:00"),
        ], tracked: [leg("a"), leg("b", "6E", "77", date: "2026-12-13", dep: "BLR", arr: "COK")])
        XCTAssertEqual(finds.upcoming.map(\.state), [.tracked, .tracked])
        XCTAssertEqual(finds.upcoming.map(\.selected), [false, false])
        // withTracked marks a flight tracked later.
        let later = build([cand("n", "6E 2341", from: "DEL", to: "BOM", at: "2026-12-12T06:00")])
        XCTAssertEqual(later.upcoming.first?.state, .new)
        XCTAssertEqual(later.withTracked([leg("a")]).upcoming.first?.state, .tracked)
        XCTAssertEqual(later.withKnown(.empty), later)
    }

    func testParserEventsEndToEnd() {
        let parser = CalendarFlightParser(catalog: AirportList(Array(v2Airports.values)))
        let events = [
            CalendarEvent(id: "a", summary: "Flight 6E 2341 DEL → BOM",
                          start: CalendarEventTime(dateTime: "2026-12-12T06:00:00+05:30"), end: CalendarEventTime(dateTime: "2026-12-12T08:10:00+05:30")),
            CalendarEvent(id: "b", summary: "Flight 6E 101 DEL → BOM",
                          start: CalendarEventTime(dateTime: "2026-06-05T06:00:00+05:30"), end: CalendarEventTime(dateTime: "2026-06-05T08:10:00+05:30")),
        ]
        let finds = build(events.flatMap(parser.candidates))
        XCTAssertEqual(finds.upcoming.map(\.nKey), ["n:6E2341:2026-12-12"])
        XCTAssertEqual(finds.past.map(\.nKey), ["n:6E101:2026-06-05"])
        XCTAssertEqual(finds.past.first?.logbookRequest,
                       LogbookLegRequest(carrier: "6E", number: "101", dep: "DEL", arr: "BOM", date: day("2026-06-05"), depTime: "06:00"))
    }
}

// MARK: - auto-pick and the runner (section 5)

final class CalendarPickTests: XCTestCase {
    func testThePickRules() {
        // 6E 2341 returns DEL → BOM only.
        XCTAssertEqual(pickCalendarLeg([leg("a")], date: day("2026-12-12"), fromIata: nil, toIata: nil)?.id, "a")
        // AI 101 returns DEL → FRA and FRA → JFK; the calendar says DEL.
        let ai = [leg("x", "AI", "101", dep: "DEL", arr: "FRA"), leg("y", "AI", "101", dep: "FRA", arr: "JFK")]
        XCTAssertEqual(pickCalendarLeg(ai, date: day("2026-12-12"), fromIata: "DEL", toIata: nil)?.id, "x")
        // No airport in the calendar (E12) and two legs: pick one.
        XCTAssertNil(pickCalendarLeg(ai, date: day("2026-12-12"), fromIata: nil, toIata: nil))
        XCTAssertNil(pickCalendarLeg([], date: day("2026-12-12"), fromIata: "DEL", toIata: nil))
    }

    func testSameDayFirstThenRoute() {
        let legs = [leg("other-day", date: "2026-12-13"), leg("day", date: "2026-12-12")]
        XCTAssertEqual(pickCalendarLeg(legs, date: day("2026-12-12"), fromIata: nil, toIata: nil)?.id, "day")
        let twoFromDel = [leg("a", dep: "DEL", arr: "BOM"), leg("b", dep: "DEL", arr: "GOI")]
        XCTAssertEqual(pickCalendarLeg(twoFromDel, date: day("2026-12-12"), fromIata: "DEL", toIata: "GOI")?.id, "b")
        XCTAssertNil(pickCalendarLeg(twoFromDel, date: day("2026-12-12"), fromIata: "DEL", toIata: nil))
        XCTAssertNil(pickCalendarLeg(twoFromDel, date: day("2026-12-12"), fromIata: "BLR", toIata: nil))
    }
}

@MainActor
final class CalendarBulkRunnerTests: XCTestCase {
    private func run(
        _ rows: [CalendarUpcomingRow], _ flights: ScriptedFlights, stopAfter: Int? = nil
    ) async -> (statuses: [String: CalendarRowStatus], progress: [Int]) {
        let runner = CalendarBulkRunner(flights: flights, logbook: FakeLogbook())
        var statuses: [String: CalendarRowStatus] = [:]
        var progress: [Int] = []
        await runner.trackUpcoming(
            rows,
            shouldStop: { stopAfter.map { flights.searches.count >= $0 } ?? false },
            onProgress: { done, _ in progress.append(done) },
            onStatus: { id, status in statuses[id] = status }
        )
        return (statuses, progress)
    }

    func testSequentialTrackedAndAlreadyTracked() async {
        let flights = ScriptedFlights()
        flights.searchResults = ["6E 1": .found([leg("a", "6E", "1")]), "6E 2": .found([leg("b", "6E", "2")])]
        flights.trackResults = ["b": .alreadyTracked(TrackedFlight(id: "t", userId: "u", flightId: "b"))]
        let result = await run([row("r1", "6E 1"), row("r2", "6E 2")], flights)
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2"])
        XCTAssertEqual(flights.tracks.map { $0.0 }, ["a", "b"])
        XCTAssertEqual(flights.tracks.map { $0.1 }, [.calendar, .calendar])
        XCTAssertEqual(result.statuses, ["r1": .trackedNow, "r2": .trackedNow])
        XCTAssertEqual(result.progress, [0, 1, 2])
    }

    func testPickOneAndNotFound() async {
        let flights = ScriptedFlights()
        flights.searchResults = [
            "AI 101": .found([leg("x", "AI", "101", dep: "DEL", arr: "FRA"), leg("y", "AI", "101", dep: "FRA", arr: "JFK")]),
            "6E 9": .found([]),
            "6E 8": .notFound,
        ]
        let result = await run([row("p", "AI 101"), row("e", "6E 9"), row("n", "6E 8")], flights)
        XCTAssertEqual(result.statuses, ["p": .pickOne, "e": .notFound, "n": .notFound])
        XCTAssertTrue(flights.tracks.isEmpty)
    }

    func testRateLimitStopsTheRun() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.searchResults = ["6E 2": .rateLimited]
        let result = await run([row("1", "6E 1"), row("2", "6E 2"), row("3", "6E 3")], flights)
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2"])
        XCTAssertEqual(result.statuses, ["1": .trackedNow, "2": .limit, "3": .limit])
    }

    func testOfflineInSearchOrTrackStops() async {
        let flights = ScriptedFlights()
        flights.searchResults = ["6E 1": .offline]
        var result = await run([row("1", "6E 1"), row("2", "6E 2")], flights)
        XCTAssertEqual(result.statuses, ["1": .offline, "2": .offline])
        let tracking = ScriptedFlights()
        tracking.defaultSearch = .found([leg("a")])
        tracking.defaultTrack = .offline
        result = await run([row("1", "6E 1"), row("2", "6E 2")], tracking)
        XCTAssertEqual(tracking.searches.count, 1)
        XCTAssertEqual(result.statuses, ["1": .offline, "2": .offline])
    }

    func testTrackingLimitStops() async {
        // Unknown quota and no hint (an old server): today's red "most flights allowed".
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.defaultTrack = .trackingLimitReached(nil)
        let result = await run([row("1", "6E 1"), row("2", "6E 2")], flights)
        XCTAssertEqual(flights.searches.count, 1)
        XCTAssertEqual(result.statuses, ["1": .trackingLimit, "2": .trackingLimit])
    }

    // MARK: Pro tiers (docs/PRO_TIERS.md section 4.3)

    private func freeQuota(remaining: Int, active: Int = 0) -> TrackingQuota {
        TrackingQuota(plan: "free", limit: 5, active: active, remaining: remaining, overLimit: active > 5)
    }

    func testFreeQuotaStopsAtTheLimitWithoutSearchingTheRest() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.quota = freeQuota(remaining: 2, active: 3)
        let result = await run([row("1", "6E 1"), row("2", "6E 2"), row("3", "6E 3"), row("4", "6E 4")], flights)
        XCTAssertEqual(flights.quotaCalls, 1, "asked once per run")
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2"], "rows past the limit cost no search")
        XCTAssertEqual(result.statuses, ["1": .trackedNow, "2": .trackedNow, "3": .needsPro, "4": .needsPro])
        XCTAssertEqual(result.progress, [0, 1, 2, 4])
    }

    func testFullFreePlanSearchesNothing() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.quota = freeQuota(remaining: 0, active: 7) // grandfathered above the limit
        let result = await run([row("1", "6E 1"), row("2", "6E 2")], flights)
        XCTAssertTrue(flights.searches.isEmpty)
        XCTAssertTrue(flights.tracks.isEmpty)
        XCTAssertEqual(result.statuses, ["1": .needsPro, "2": .needsPro])
    }

    func testProQuotaRunsEveryRow() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.quota = TrackingQuota(plan: "pro", limit: 300, active: 299, remaining: 1, overLimit: false)
        let result = await run([row("1", "6E 1"), row("2", "6E 2")], flights)
        XCTAssertEqual(flights.searches.count, 2, "Pro is never cut short by the app; the server's cap decides")
        XCTAssertEqual(result.statuses, ["1": .trackedNow, "2": .trackedNow])
    }

    func testUnknownQuotaKeepsTheOldFlow() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        let result = await run([row("1", "6E 1"), row("2", "6E 2"), row("3", "6E 3")], flights)
        XCTAssertEqual(flights.quotaCalls, 1)
        XCTAssertEqual(flights.searches.count, 3)
        XCTAssertEqual(result.statuses.values.filter { $0 == .trackedNow }.count, 3)
    }

    func testRaceAtTheFreeLimitBecomesNeedsPro() async {
        // Another device took the last slot after the quota was read.
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.quota = freeQuota(remaining: 3)
        flights.defaultTrack = .trackingLimitReached(nil)
        let result = await run([row("1", "6E 1"), row("2", "6E 2"), row("3", "6E 3")], flights)
        XCTAssertEqual(flights.searches.count, 1)
        XCTAssertEqual(result.statuses, ["1": .needsPro, "2": .needsPro, "3": .needsPro])
    }

    func testLimitHintDecidesWhenTheQuotaIsUnknown() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.defaultTrack = .trackingLimitReached(TrackingLimitHint.freeLimit)
        var result = await run([row("1", "6E 1"), row("2", "6E 2")], flights)
        XCTAssertEqual(result.statuses, ["1": .needsPro, "2": .needsPro])
        let cap = ScriptedFlights()
        cap.defaultSearch = .found([leg("a")])
        cap.quota = freeQuota(remaining: 5) // stale: the user went Pro meanwhile and is at the cap
        cap.defaultTrack = .trackingLimitReached(TrackingLimitHint.abuseCap)
        result = await run([row("1", "6E 1")], cap)
        XCTAssertEqual(result.statuses, ["1": .trackingLimit])
        XCTAssertEqual(calendarLimitStatus(hint: nil, knownFree: false), .trackingLimit)
        XCTAssertEqual(calendarLimitStatus(hint: nil, knownFree: true), .needsPro)
        XCTAssertEqual(calendarLimitStatus(hint: TrackingLimitHint.abuseCap, knownFree: true), .trackingLimit)
        XCTAssertEqual(calendarLimitStatus(hint: TrackingLimitHint.freeLimit, knownFree: false), .needsPro)
    }

    func testNeedsProIsNotAFailureInARow() async {
        // Rows that fail use no free slot, and rows never searched do not count as failures.
        let flights = ScriptedFlights()
        flights.searchResults = ["6E 1": .providerError, "6E 2": .providerError]
        flights.defaultSearch = .found([leg("a")])
        flights.quota = freeQuota(remaining: 1)
        let result = await run((1...5).map { row("\($0)", "6E \($0)") }, flights)
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2", "6E 3"])
        XCTAssertEqual(result.statuses["1"], .failed)
        XCTAssertEqual(result.statuses["2"], .failed)
        XCTAssertEqual(result.statuses["3"], .trackedNow)
        XCTAssertEqual(result.statuses["4"], .needsPro)
        XCTAssertEqual(result.statuses["5"], .needsPro)
        XCTAssertTrue(CalendarRowStatus.needsPro.isRetry)
        XCTAssertFalse(CalendarRowStatus.needsPro.isDone)
        XCTAssertFalse(CalendarRowStatus.needsPro.needsPick)
    }

    func testRowsThatAreNotTrackedUseNoFreeSlot() async {
        // Review fix: a not-found, pick-one or already tracked row must not push a later row to "Free plan is full"
        // while a slot is still free (same rule as Android's CalendarBulkRunner).
        let flights = ScriptedFlights()
        flights.searchResults = [
            "6E 1": .notFound,
            "6E 2": .found([leg("b", "6E", "2")]),
            "6E 3": .found([leg("c", "6E", "3")]),
            "6E 4": .found([leg("d", "6E", "4")]),
        ]
        flights.trackResults = ["b": .alreadyTracked(TrackedFlight(id: "t", userId: "u", flightId: "b"))]
        flights.quota = freeQuota(remaining: 1, active: 4)
        let result = await run([row("1", "6E 1"), row("2", "6E 2"), row("3", "6E 3"), row("4", "6E 4")], flights)
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2", "6E 3"], "the row after the last free slot is not searched")
        XCTAssertEqual(result.statuses, ["1": .notFound, "2": .trackedNow, "3": .trackedNow, "4": .needsPro])
    }

    func testSingleRowResolveOnAFullFreePlan() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        flights.quota = freeQuota(remaining: 0, active: 5)
        let runner = CalendarBulkRunner(flights: flights, logbook: FakeLogbook())
        let status = await runner.resolve(row("1"))
        XCTAssertEqual(status, .needsPro)
        XCTAssertTrue(flights.searches.isEmpty, "no search for a row that cannot be tracked")
        flights.quota = freeQuota(remaining: 1, active: 4)
        let tracked = await runner.resolve(row("1"))
        XCTAssertEqual(tracked, .trackedNow)
        flights.defaultTrack = .trackingLimitReached(nil)
        let raced = await runner.resolve(row("1"))
        XCTAssertEqual(raced, .needsPro)
    }

    func testThreeProviderErrorsInARowStop() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .providerError
        flights.searchResults = ["6E 1": .found([leg("a")]), "6E 3": .badInput(.other)]
        let rows = (1...7).map { row("\($0)", "6E \($0)") }
        let result = await run(rows, flights)
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2", "6E 3", "6E 4"])
        XCTAssertEqual(result.statuses["1"], .trackedNow)
        XCTAssertEqual(result.statuses["4"], .failed)
        XCTAssertEqual(result.statuses["7"], .failed)
        XCTAssertEqual(result.progress.last, 7)
    }

    func testAFailureThenASuccessResetsTheCount() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .providerError
        flights.searchResults = ["6E 3": .found([leg("a")])]
        _ = await run((1...6).map { row("\($0)", "6E \($0)") }, flights)
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2", "6E 3", "6E 4", "6E 5", "6E 6"])
    }

    func testNotConfiguredFailsEverything() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .notConfigured
        let result = await run([row("1"), row("2")], flights)
        XCTAssertEqual(result.statuses, ["1": .failed, "2": .failed])
        XCTAssertEqual(flights.searches.count, 1)
    }

    func testStopEndsAfterTheCurrentRow() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("a")])
        let result = await run([row("1", "6E 1"), row("2", "6E 2"), row("3", "6E 3")], flights, stopAfter: 1)
        XCTAssertEqual(flights.searches, ["6E 1"])
        XCTAssertEqual(result.statuses, ["1": .trackedNow], "rows not reached keep no status")
    }

    func testSingleRowResolve() async {
        let flights = ScriptedFlights()
        flights.defaultSearch = .rateLimited
        let runner = CalendarBulkRunner(flights: flights, logbook: FakeLogbook())
        let status = await runner.resolve(row("1"))
        XCTAssertEqual(status, .limit)
    }

    func testFinishCountsAndPrimaryButton() {
        let counts = CalendarFinishCounts(statuses: [CalendarRowStatus.trackedNow, .added, .added, .pickOne, .notFound, .limit, .failedPast, .inPassport])
        XCTAssertEqual(counts, CalendarFinishCounts(tracked: 1, added: 2, pick: 2, retry: 2))
        XCTAssertTrue(counts.anything)
        XCTAssertTrue(counts.hasRest)
        // Pro tiers: rows left by the free plan get the upsell, not the "try again" line.
        let free = CalendarFinishCounts(statuses: [CalendarRowStatus.trackedNow, .needsPro, .needsPro, .offline])
        XCTAssertEqual(free, CalendarFinishCounts(tracked: 1, added: 0, pick: 0, retry: 1, needsPro: 2))
        XCTAssertTrue(CalendarFinishCounts(statuses: [CalendarRowStatus.needsPro]).hasRest)
        XCTAssertFalse(CalendarFinishCounts(statuses: [CalendarRowStatus.inPassport]).anything)
        XCTAssertEqual(CalendarPrimaryAction(upcoming: 3, past: 0), .trackAll(3))
        XCTAssertEqual(CalendarPrimaryAction(upcoming: 0, past: 12), .addPast(12))
        XCTAssertEqual(CalendarPrimaryAction(upcoming: 3, past: 12), .addAll(15))
        XCTAssertEqual(CalendarPrimaryAction(upcoming: 0, past: 0), .nothingSelected)
    }
}

// MARK: - logbook (section 4)

@MainActor
final class CalendarLogbookTests: XCTestCase {
    func testRequestJSONHasOnlyTheAllowedFields() throws {
        let numbered = LogbookLegRequest(carrier: "6E", number: "2341", dep: "DEL", arr: "BOM", date: day("2026-03-12"), depTime: "06:00")
        let bare = LogbookLegRequest(carrier: nil, number: nil, dep: "BLR", arr: "COK", date: day("2026-02-01"), depTime: nil)
        let data = try JSONEncoder().encode([numbered, bare])
        let list = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(Set(list[0].keys), ["carrier", "number", "dep", "arr", "date", "dep_time"])
        XCTAssertEqual(list[0]["carrier"] as? String, "6E")
        XCTAssertEqual(list[0]["number"] as? String, "2341")
        XCTAssertEqual(list[0]["date"] as? String, "2026-03-12")
        XCTAssertEqual(list[0]["dep_time"] as? String, "06:00")
        XCTAssertEqual(Set(list[1].keys), ["carrier", "number", "dep", "arr", "date", "dep_time"])
        XCTAssertTrue(list[1]["carrier"] is NSNull)
        XCTAssertTrue(list[1]["number"] is NSNull)
        XCTAssertTrue(list[1]["dep_time"] is NSNull)
    }

    func testAFindSendsParsedFieldsOnly() throws {
        let finds = build([
            cand("event-id-with-secret", "6E 2341", from: "DEL", to: "BOM", at: "2026-03-12T06:00"),
            cand("noroute", "6E 1", from: "DEL", at: "2026-03-13T06:00"),
        ])
        let request = try XCTUnwrap(finds.past.first { $0.id == "device:event-id-with-secret" }?.logbookRequest)
        XCTAssertEqual(request, LogbookLegRequest(carrier: "6E", number: "2341", dep: "DEL", arr: "BOM", date: day("2026-03-12"), depTime: "06:00"))
        let text = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        XCTAssertFalse(text.contains("event-id"))
        XCTAssertNil(finds.past.first { $0.id == "device:noroute" }?.logbookRequest)
    }

    func testAnswerParsingAndRowStatuses() throws {
        let json = #"{"inserted":1,"skipped":3,"results":[{"status":"inserted","id":"8b6f"},{"status":"skipped","reason":"duplicate"},{"status":"skipped","reason":"tracked"},{"status":"skipped","reason":"unknown_airport"}],"distance_km":1138}"#
        let answer = try XCTUnwrap(parseAddLegsAnswer(Data(json.utf8)))
        XCTAssertEqual(answer.inserted, 1)
        XCTAssertEqual(answer.skipped, 3)
        XCTAssertEqual(answer.distanceKm, 1138)
        XCTAssertEqual(answer.results.map(calendarRowStatus), [.added, .inPassport, .inPassport, .failedPast])
        XCTAssertEqual(answer.results.first, .inserted(id: "8b6f"))
        XCTAssertNil(parseAddLegsAnswer(Data("[]".utf8)))
        XCTAssertEqual(parseAddLegsAnswer(Data(#"{"inserted":0,"skipped":0,"results":[],"distance_km":0}"#.utf8))?.results, [])
    }

    func testPastRunsInChunksOf200() async {
        let logbook = FakeLogbook()
        let runner = CalendarBulkRunner(flights: ScriptedFlights(), logbook: logbook)
        let finds = build((1...450).map { cand("p\($0)", "6E \($0)", from: "DEL", to: "BOM", allDay: "2026-06-01") }).past
        XCTAssertEqual(finds.count, 450)
        var statuses: [String: CalendarRowStatus] = [:]
        let km = await runner.addPast(finds) { statuses[$0] = $1 }
        XCTAssertEqual(logbook.batches.map(\.count), [200, 200, 50])
        XCTAssertEqual(statuses.count, 450)
        XCTAssertTrue(statuses.values.allSatisfy { $0 == .added })
        XCTAssertEqual(km, 450 * 1138)
    }

    func testAWholeCallFailure() async {
        let finds = build([cand("p", from: "DEL", to: "BOM", allDay: "2026-06-01")]).past
        let offline = FakeLogbook()
        offline.addAnswer = .offline
        var statuses: [String: CalendarRowStatus] = [:]
        await CalendarBulkRunner(flights: ScriptedFlights(), logbook: offline).addPast(finds) { statuses[$0] = $1 }
        XCTAssertEqual(statuses["device:p"], .offline)
        let refused = FakeLogbook()
        refused.addAnswer = .refused(code: "22023", message: "batch_too_large")
        await CalendarBulkRunner(flights: ScriptedFlights(), logbook: refused).addPast(finds) { statuses[$0] = $1 }
        XCTAssertEqual(statuses["device:p"], .failedPast)
    }

    func testMyLogbookParsing() throws {
        let json = #"""
        {"legs":[
          {"id":"8b6f","carrier":"6E","number":"2341","flight":"6E 2341","dep":"DEL","arr":"BOM","date":"2026-03-12","dep_time":"06:00","distance_km":1138,"source":"calendar"},
          {"id":"1c2d","carrier":null,"number":null,"flight":null,"dep":"BLR","arr":"COK","date":"2026-02-01","dep_time":null,"distance_km":351,"source":"calendar"},
          {"id":"bad","dep":"BLR","arr":"COK","date":"2026-02-31","distance_km":1}
        ],
        "known":{"n":["n:6E2341:2026-03-12","n:AI101:2026-11-20"],"r_any":["r:DEL-BOM:2026-03-12","r:BLR-COK:2026-02-01"],"r_unnumbered":["r:BLR-COK:2026-02-01"]}}
        """#
        let book = try XCTUnwrap(parseMyLogbook(Data(json.utf8)))
        XCTAssertEqual(book.legs.map(\.id), ["8b6f", "1c2d"])
        XCTAssertEqual(book.legs[0].title, "6E 2341 · DEL → BOM")
        XCTAssertEqual(book.legs[0].depTime, "06:00")
        XCTAssertEqual(book.legs[1].title, "BLR → COK")
        XCTAssertNil(book.legs[1].flight)
        XCTAssertNil(book.legs[1].carrier)
        XCTAssertEqual(book.legs[1].distanceKm, 351)
        XCTAssertEqual(book.known.n, ["n:6E2341:2026-03-12", "n:AI101:2026-11-20"])
        XCTAssertEqual(book.known.rAny.count, 2)
        XCTAssertEqual(book.known.rUnnumbered, ["r:BLR-COK:2026-02-01"])
        XCTAssertEqual(parseMyLogbook(Data(#"{"legs":[]}"#.utf8)), MyLogbook.empty)
        XCTAssertNil(parseMyLogbook(Data("null".utf8)))
    }

    func testDeleteAnswer() {
        XCTAssertEqual(rpcBoolAnswer(Data("true".utf8)), true)
        XCTAssertEqual(rpcBoolAnswer(Data(" false\n".utf8)), false)
        XCTAssertNil(rpcBoolAnswer(Data("null".utf8)))
    }
}

// MARK: - auto-pickup (section 6)

@MainActor
final class CalendarAutoPickupTests: XCTestCase {
    private let upcoming = build([
        cand("a", "6E 2341", from: "DEL", to: "BOM", at: "2026-12-12T06:00"),
        cand("unsure", "6E 9", from: "DEL", to: "BOM", at: "2026-12-13T06:00", issues: [.conflict]),
        cand("route", from: "BLR", to: "COK", at: "2026-12-14T06:00"),
    ]).upcoming

    func testTheDueRule() {
        let now: Int64 = 1_800_000_000
        XCTAssertTrue(calendarAutoScanDue(autoPickup: true, permissionGranted: true, lastAutoScanAt: nil, now: now))
        XCTAssertFalse(calendarAutoScanDue(autoPickup: false, permissionGranted: true, lastAutoScanAt: nil, now: now))
        XCTAssertFalse(calendarAutoScanDue(autoPickup: true, permissionGranted: false, lastAutoScanAt: nil, now: now))
        XCTAssertFalse(calendarAutoScanDue(autoPickup: true, permissionGranted: true, lastAutoScanAt: now - 300 + 1, now: now))
        XCTAssertTrue(calendarAutoScanDue(autoPickup: true, permissionGranted: true, lastAutoScanAt: now - 300, now: now))
        XCTAssertTrue(calendarAutoScanDue(autoPickup: true, permissionGranted: true, lastAutoScanAt: now + 60, now: now), "clock set back")
    }

    func testOnlyConfidentNewUpcomingFindsAreNewOnce() {
        var state = CalendarPickupState()
        XCTAssertEqual(newCalendarFinds(upcoming, state: state).map(\.id), ["device:a"])
        state = state.withAutoScan(upcoming, now: 100)
        XCTAssertEqual(state.pending.map(\.flight), ["6E 2341"])
        XCTAssertEqual(state.pending.first?.key, "n:6E2341:2026-12-12")
        XCTAssertEqual(state.pending.first?.fromIata, "DEL")
        XCTAssertEqual(state.seen.map(\.id), ["device:a"])
        XCTAssertEqual(state.lastScanAt, 100)
        // The next scan finds nothing new.
        let again = state.withAutoScan(upcoming, now: 200)
        XCTAssertEqual(again.pending.count, 1)
        XCTAssertEqual(again.seen.count, 1)
    }

    func testAnEditedTimeIsNotNewAgain() {
        let state = CalendarPickupState().withAutoScan(upcoming, now: 100)
        let edited = build([cand("a-moved", "6E 2341", from: "DEL", to: "BOM", at: "2026-12-12T07:00")]).upcoming
        XCTAssertTrue(newCalendarFinds(edited, state: state).isEmpty, "same n-key, new id")
    }

    func testDismissedNeverReturns() {
        var state = CalendarPickupState().withAutoScan(upcoming, now: 100)
        state = state.dismissing(state.pending)
        XCTAssertTrue(state.pending.isEmpty)
        XCTAssertEqual(state.dismissed.map(\.key), ["n:6E2341:2026-12-12"])
        // Even with seen wiped, the dismissed id and key keep it out.
        state.seen = []
        XCTAssertTrue(newCalendarFinds(upcoming, state: state).isEmpty)
        XCTAssertTrue(state.withAutoScan(upcoming, now: 300).pending.isEmpty)
    }

    func testAFullScanMarksSeenAndClearsPending() {
        var state = CalendarPickupState().withAutoScan(upcoming, now: 100)
        let past = build([cand("p", "6E 5", from: "DEL", to: "BOM", at: "2026-06-01T06:00")]).past
        state = state.withFullScan(upcoming + past, now: 400)
        XCTAssertTrue(state.pending.isEmpty)
        XCTAssertEqual(Set(state.seen.map(\.id)), ["device:a", "device:unsure", "device:route", "device:p"])
        XCTAssertEqual(state.seen.first { $0.id == "device:route" }?.key, "r:BLR-COK:2026-12-14")
        XCTAssertEqual(state.lastScanAt, 400)
    }

    func testPruneAndCaps() {
        var state = CalendarPickupState()
        state.seen = (0..<2_005).map { CalendarPickupEntry(id: "s\($0)", key: "k\($0)", date: v2Today.adding(days: $0 % 300)) }
        state.seen.append(CalendarPickupEntry(id: "old", key: "old", date: v2Today.adding(days: -3)))
        state.dismissed = [CalendarPickupEntry(id: "d", key: "d", date: v2Today.adding(days: -2))]
        state.pending = (0..<25).map {
            CalendarPendingFind(id: "p\($0)", key: "n:6E\($0):x", flight: "6E \($0)", carrier: "6E", number: "\($0)",
                                fromIata: nil, toIata: nil, date: v2Today.adding(days: $0), departTime: nil)
        }
        let pruned = state.pruned(today: v2Today)
        XCTAssertEqual(pruned.seen.count, 2_000)
        XCTAssertFalse(pruned.seen.contains { $0.id == "old" })
        XCTAssertEqual(pruned.dismissed.count, 1, "today − 2 is kept")
        XCTAssertEqual(pruned.pending.count, 20)
        XCTAssertEqual(pruned.pending.first?.id, "p0", "the soonest upcoming flights stay")
        XCTAssertEqual(pruned.pending.last?.id, "p19", "the furthest away are dropped")
    }

    func testStoreWipeAndCodable() throws {
        let store = InMemoryCalendarPickupStore()
        store.update(today: v2Today) {
            $0.autoPickup = false
            $0.promoDone = true
            $0 = $0.withAutoScan(self.upcoming, now: 5)
        }
        let data = try JSONEncoder().encode(store.state)
        XCTAssertEqual(try JSONDecoder().decode(CalendarPickupState.self, from: data), store.state)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Flight"), "parsed fields only")
        store.clear()
        XCTAssertTrue(store.state.autoPickup)
        XCTAssertFalse(store.state.promoDone)
        XCTAssertTrue(store.state.pending.isEmpty)
        XCTAssertNil(store.state.lastAutoScanAt)
    }

    func testBannerEntries() {
        let state = CalendarPickupState().withAutoScan(upcoming, now: 1)
        XCTAssertEqual(visibleCalendarBannerEntries(state.pending, today: v2Today, tracked: []).count, 1)
        XCTAssertTrue(visibleCalendarBannerEntries(state.pending, today: day("2026-12-13"), tracked: []).isEmpty, "date passed")
        XCTAssertTrue(visibleCalendarBannerEntries(state.pending, today: v2Today, tracked: [leg("a")]).isEmpty, "tracked now")
        XCTAssertEqual(state.pending.first?.upcomingRow, row("device:a", from: "DEL", to: "BOM"))
    }

    func testTwoSourcesAndConflictingCopies() async {
        for conflict in [true, false] {
            let (model, store, flights, device) = automaticFixture()
            guard case .events(let events, _, _) = device.read, var other = events.first else { return XCTFail() }
            other.id = "google:copy"
            if conflict { other.summary = "Flight 6E 2341 DEL → BLR" }
            device.read = .events(events + [other], truncated: false)
            _ = await model.runIfDue()
            XCTAssertEqual(flights.searches.count, conflict ? 0 : 1)
            XCTAssertEqual(store.state.importedCount ?? 0, conflict ? 0 : 1)
        }
    }

    func testCancelledOrMissingEventDoesNotRetryPendingBooking() async {
        for cancelled in [true, false] {
            let (model, store, flights, device) = automaticFixture()
            store.state.automaticTracking = false
            _ = await model.runIfDue()
            XCTAssertEqual(store.state.pending.count, 1)
            guard case .events(let events, _, _) = device.read, var event = events.first else { return XCTFail() }
            event.status = "cancelled"
            device.read = .events(cancelled ? [event] : [], truncated: false)
            store.state.automaticTracking = true
            _ = await model.runIfDue(manual: true)
            XCTAssertTrue(flights.searches.isEmpty)
        }
    }

    func testUnknownQuotaOrDifferentOwnerNeverStartsSearch() async {
        for mismatch in [true, false] {
            let (model, store, flights, _) = automaticFixture()
            if mismatch { store.state.automaticOwner = "another-user" } else { flights.quota = nil }
            _ = await model.runIfDue()
            XCTAssertTrue(flights.searches.isEmpty)
        }
    }

    func testUnsafeAutomaticMatchesStayForReview() async {
        var good = leg("a")
        good.status = .scheduled
        good.schedDep = parseInstant("2026-12-12T00:30:00Z")
        var cancelled = good
        cancelled.status = .cancelled
        var moved = good
        moved.schedDep = parseInstant("2026-12-12T06:30:00Z")
        var wrongRoute = good
        wrongRoute.arrIata = "BLR"
        var wrongDay = good
        wrongDay.flightDate = day("2026-12-13")
        var wrongCarrier = good
        wrongCarrier.carrierIata = "AI"
        for legs in [[cancelled], [good, good], [wrongRoute], [wrongDay], [wrongCarrier], [moved]] {
            let (model, store, flights, _) = automaticFixture()
            flights.defaultSearch = .found(legs)
            for _ in 0..<2 { _ = await model.runIfDue(manual: true) }
            XCTAssertTrue(flights.tracks.isEmpty, "Unexpected track for \(legs.first?.id ?? "-")")
            XCTAssertEqual(flights.searches.count, 1)
            XCTAssertEqual(store.state.pending.count, 1)
        }
    }

    func testRevokeLogoutOptOutOrDismissDuringLookup() async {
        for scenario in 0...4 {
            let (model, store, flights, device) = automaticFixture()
            flights.onLookup = {
                switch scenario {
                case 0: store.clear()
                case 1: store.state.automaticTracking = false
                case 2: device.auth = .denied
                case 3: store.state = store.state.dismissing(store.state.pending)
                default: store.state.lastAutoScanAt = nil
                }
            }
            _ = await model.runIfDue()
            XCTAssertEqual(flights.searches.count, 1)
            XCTAssertTrue(flights.tracks.isEmpty)
            XCTAssertNil(store.state.importedCount)
        }
    }

    func testNoProviderCostForTrackedDismissedOrDeleted() async {
        for scenario in 0...2 {
            let (model, store, flights, _) = automaticFixture()
            switch scenario {
            case 0: flights.tracked = [tracked(leg("a"))]
            case 1:
                store.state.automaticTracking = false
                _ = await model.runIfDue()
                store.state = store.state.dismissing(store.state.pending)
                store.state.automaticTracking = true
            default: store.state.resolvedCalendarKeys = ["n:6E2341:2026-12-12": "2026-12-12"]
            }
            _ = await model.runIfDue(manual: true)
            XCTAssertTrue(flights.searches.isEmpty)
        }
    }

    private func automaticFixture() -> (CalendarAutoPickupModel, InMemoryCalendarPickupStore, ScriptedFlights, FakeDeviceCalendar) {
        let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([CalendarEvent(
            id: "e1", summary: "Flight 6E 2341 DEL → BOM",
            start: CalendarEventTime(dateTime: "2026-12-12T06:00:00+05:30"), end: CalendarEventTime(dateTime: "2026-12-12T08:10:00+05:30")
        )], truncated: false)
        let store = InMemoryCalendarPickupStore()
        store.state.automaticTracking = true
        let flights = ScriptedFlights()
        flights.quota = TrackingQuota(plan: "pro", limit: 300, active: 0, remaining: 300, overLimit: false)
        var match = leg("a")
        match.status = .scheduled
        match.schedDep = parseInstant("2026-12-12T00:30:00Z")
        flights.defaultSearch = .found([match])
        let model = CalendarAutoPickupModel(
            calendar: device, airports: FixedCatalog(), flights: flights, store: store, clock: clock, homeTimeZone: "Asia/Kolkata"
        )
        return (model, store, flights, device)
    }

    func testConsentOfflineQuotaAndNoReimport() async {
        let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([CalendarEvent(
            id: "e1", summary: "Flight 6E 2341 DEL → BOM",
            start: CalendarEventTime(dateTime: "2026-12-12T06:00:00+05:30"), end: CalendarEventTime(dateTime: "2026-12-12T08:10:00+05:30")
        )], truncated: false)
        let store = InMemoryCalendarPickupStore()
        let flights = ScriptedFlights()
        let model = CalendarAutoPickupModel(
            calendar: device, airports: FixedCatalog(), flights: flights, store: store, clock: clock, homeTimeZone: "Asia/Kolkata"
        )
        _ = await model.runIfDue()
        XCTAssertEqual(flights.quotaCalls, 0)
        store.state.automaticTracking = true
        flights.quota = TrackingQuota(plan: "free", limit: 5, active: 5, remaining: 0, overLimit: false)
        _ = await model.runIfDue(manual: true)
        XCTAssertTrue(flights.searches.isEmpty)
        flights.quota?.remaining = 1
        flights.defaultSearch = .offline
        _ = await model.runIfDue(manual: true)
        XCTAssertTrue(flights.tracks.isEmpty)
        var match = leg("one")
        match.status = .scheduled
        match.schedDep = parseInstant("2026-12-12T00:30:00Z")
        flights.defaultSearch = .found([match])
        for _ in 0..<3 { _ = await model.runIfDue(manual: true) }
        XCTAssertEqual(flights.tracks.map { $0.0 }, ["one"])
        XCTAssertEqual(flights.searches.count, 2)
        XCTAssertEqual(store.state.importedCount, 1)
        let restored = try? JSONDecoder().decode(CalendarPickupState.self, from: JSONEncoder().encode(store.state))
        XCTAssertEqual(restored, store.state)
        store.clear()
        XCTAssertNil(store.state.automaticTracking)
    }

    func testTheQuietScan() async {
        let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([CalendarEvent(
            id: "e1", summary: "Flight 6E 2341 DEL → BOM",
            start: CalendarEventTime(dateTime: "2026-12-12T06:00:00+05:30"), end: CalendarEventTime(dateTime: "2026-12-12T08:10:00+05:30")
        )], truncated: false)
        let store = InMemoryCalendarPickupStore()
        let model = CalendarAutoPickupModel(
            calendar: device, airports: FixedCatalog(), flights: ScriptedFlights(), store: store, clock: clock, homeTimeZone: "Asia/Kolkata"
        )
        let first = await model.runIfDue()
        XCTAssertEqual(first, .scanned(added: 1))
        XCTAssertEqual(store.state.pending.map(\.flight), ["6E 2341"])
        XCTAssertEqual(store.state.lastAutoScanAt, Int64(clock.now().timeIntervalSince1970))
        XCTAssertEqual(device.ranges.first?.0, clock.now().addingTimeInterval(-86_400))
        XCTAssertEqual(device.ranges.first?.1, clock.now().addingTimeInterval(366 * 86_400))
        // A foreground refresh is due at five minutes, without duplicate suggestions.
        clock.advance(seconds: 299)
        let second = await model.runIfDue()
        XCTAssertEqual(second, .skipped)
        XCTAssertEqual(device.ranges.count, 1)
        clock.advance(seconds: 1)
        let third = await model.runIfDue()
        XCTAssertEqual(third, .scanned(added: 0))
        XCTAssertEqual(store.state.pending.count, 1)
        // Off, or no permission: nothing is read and nothing is asked.
        store.state.autoPickup = false
        clock.advance(seconds: 13 * 3_600)
        let off = await model.runIfDue()
        XCTAssertEqual(off, .skipped)
        store.state.autoPickup = true
        device.auth = .notDetermined
        let denied = await model.runIfDue()
        XCTAssertEqual(denied, .skipped)
        XCTAssertEqual(device.requests, 0)
        XCTAssertEqual(device.ranges.count, 2)
    }

    func testTheThrottleIsSetBeforeAnUnreadableCalendar() async {
        let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .unavailable
        let store = InMemoryCalendarPickupStore()
        let model = CalendarAutoPickupModel(
            calendar: device, airports: FixedCatalog(), flights: ScriptedFlights(), store: store, clock: clock, homeTimeZone: "Asia/Kolkata"
        )
        let outcome = await model.runIfDue()
        XCTAssertEqual(outcome, .unreadable)
        XCTAssertNotNil(store.state.lastAutoScanAt)
    }
}

// MARK: - the screen model

@MainActor
final class CalendarImportV2ModelTests: XCTestCase {
    private let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)

    private func event(_ id: String, _ summary: String, _ start: String) -> CalendarEvent {
        CalendarEvent(id: id, summary: summary, start: CalendarEventTime(dateTime: start), end: CalendarEventTime(dateTime: start))
    }

    private func model(
        _ device: FakeDeviceCalendar, flights: ScriptedFlights, logbook: FakeLogbook, passport: FakePassportSource? = nil,
        pickup: InMemoryCalendarPickupStore? = nil
    ) -> CalendarImportModel {
        CalendarImportModel(
            calendar: device, airports: FixedCatalog(), flights: flights, logbook: logbook, passport: passport, pickup: pickup,
            clock: clock, homeTimeZone: "Asia/Kolkata"
        )
    }

    private struct NotResults: Error {}

    private func results(_ m: CalendarImportModel) throws -> CalendarResults {
        guard case .results(let r) = m.state else {
            XCTFail("not results: \(m.state)")
            throw NotResults()
        }
        return r
    }

    func testScanAddAllAndFinish() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([
            event("u1", "Flight 6E 2341 DEL → BOM", "2026-12-12T06:00:00+05:30"),
            event("p1", "Flight 6E 101 DEL → BOM", "2026-06-05T06:00:00+05:30"),
            event("p2", "Flight 6E 205 DEL → BOM", "2026-06-05T09:00:00+05:30"),
        ], truncated: false)
        let flights = ScriptedFlights()
        flights.searchResults = ["6E 2341": .found([leg("f1")])]
        let logbook = FakeLogbook()
        logbook.mine = .ok(MyLogbook(legs: [], known: LogbookKnown(n: ["n:6E205:2026-06-05"])))
        let passport = FakePassportSource()
        passport.result = .passport(try XCTUnwrap(parsePassport(Data(#"{"scope":"all","year":2026,"flights":47,"distance_km":82000,"airports":[{"iata":"DEL","count":9},{"iata":"BOM","count":3}]}"#.utf8), fallbackYear: 2026)))
        let pickup = InMemoryCalendarPickupStore()
        let m = model(device, flights: flights, logbook: logbook, passport: passport, pickup: pickup)
        await m.start()
        var r = try results(m)
        XCTAssertEqual(r.finds.upcoming.map(\.flight), ["6E 2341"])
        XCTAssertEqual(r.finds.past.map(\.flight), ["6E 205", "6E 101"])
        XCTAssertEqual(r.finds.past.first?.state, .inPassport)
        XCTAssertEqual(r.primaryAction, .addAll(2))
        XCTAssertFalse(r.showsCapNote)
        // Pickup history keeps only recent flights, even after a full calendar scan.
        XCTAssertEqual(pickup.state.seen.map(\.id), ["device:u1"])

        await m.addSelected()
        r = try results(m)
        XCTAssertEqual(logbook.batches.count, 1)
        XCTAssertEqual(logbook.batches.first, [LogbookLegRequest(carrier: "6E", number: "101", dep: "DEL", arr: "BOM", date: day("2026-06-05"), depTime: "06:00")])
        XCTAssertEqual(flights.searches, ["6E 2341"])
        XCTAssertEqual(flights.tracks.map { $0.1 }, [.calendar])
        XCTAssertEqual(r.statuses["device:u1"], .trackedNow)
        XCTAssertEqual(r.statuses["device:p1"], .added)
        XCTAssertNil(r.run)
        XCTAssertEqual(r.finish?.counts, CalendarFinishCounts(tracked: 1, added: 1, pick: 0, retry: 0))
        XCTAssertEqual(r.finish?.teaser, CalendarPassportTeaser(flights: 47, distanceKm: 82000, airports: 2))
        XCTAssertEqual(passport.years, [nil])
        XCTAssertEqual(r.primaryAction, .nothingSelected)
        m.reviewRest()
        XCTAssertNil(try results(m).finish)
        XCTAssertEqual(try results(m).statuses["device:u1"], .trackedNow, "statuses are kept")
    }

    func testCapOfTwentyPerRun() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events((1...25).map { i in
            event("u\(i)", "Flight 6E \(1000 + i) DEL → BOM", LocalDate(year: 2026, month: 12, day: 2).adding(days: i).iso + "T06:00:00+05:30")
        }, truncated: false)
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("f")])
        let m = model(device, flights: flights, logbook: FakeLogbook())
        await m.start()
        XCTAssertEqual(try results(m).primaryAction, .trackAll(25))
        XCTAssertTrue(try results(m).showsCapNote)
        await m.addSelected()
        XCTAssertEqual(flights.searches.count, 20)
        XCTAssertEqual(flights.searches.first, "6E 1001", "soonest first")
        let r = try results(m)
        XCTAssertEqual(r.selectedUpcoming.count, 5, "the rest stay selected")
        XCTAssertEqual(r.primaryAction, .trackAll(5))
        XCTAssertFalse(r.showsCapNote)
    }

    func testFreePlanTrackAllStopsWithAnUpsellNotAnError() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events((1...4).map { i in
            event("u\(i)", "Flight 6E \(1000 + i) DEL → BOM", LocalDate(year: 2026, month: 12, day: 2).adding(days: i).iso + "T06:00:00+05:30")
        } + [event("p1", "Flight 6E 101 DEL → BOM", "2026-06-05T06:00:00+05:30")], truncated: false)
        let flights = ScriptedFlights()
        flights.defaultSearch = .found([leg("f")])
        flights.quota = TrackingQuota(plan: "free", limit: 5, active: 3, remaining: 2, overLimit: false)
        let logbook = FakeLogbook()
        let m = model(device, flights: flights, logbook: logbook)
        await m.start()
        XCTAssertEqual(try results(m).primaryAction, .addAll(5))
        await m.addSelected()
        let r = try results(m)
        XCTAssertEqual(logbook.batches.first?.count, 1, "past flights go to the logbook and never count")
        XCTAssertEqual(flights.searches, ["6E 1001", "6E 1002"], "soonest first, then the free limit")
        XCTAssertEqual(r.statuses["device:u3"], .needsPro)
        XCTAssertEqual(r.statuses["device:u4"], .needsPro)
        XCTAssertEqual(r.finish?.counts, CalendarFinishCounts(tracked: 2, added: 1, pick: 0, retry: 0, needsPro: 2))
        XCTAssertEqual(r.selectedUpcoming.map(\.id), ["device:u3", "device:u4"], "the rest stay selected for later")
        XCTAssertEqual(r.primaryAction, .trackAll(2))
    }

    func testPickOneRowOpensAddFlightByNumberAndRetryRowsStaySelected() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([
            event("u1", "Flight 6E 2341 DEL → BOM", "2026-12-12T06:00:00+05:30"),
            event("u2", "Flight 6E 2342 DEL → BOM", "2026-12-13T06:00:00+05:30"),
        ], truncated: false)
        let flights = ScriptedFlights()
        flights.searchResults = [
            "6E 2341": .found([leg("x", dep: "BLR", arr: "DEL"), leg("y", dep: "BLR", arr: "HYD")]),
            "6E 2342": .rateLimited,
        ]
        let m = model(device, flights: flights, logbook: FakeLogbook())
        await m.start()
        await m.addSelected()
        let r = try results(m)
        let u1 = try XCTUnwrap(r.finds.upcoming.first { $0.id == "device:u1" })
        let u2 = try XCTUnwrap(r.finds.upcoming.first { $0.id == "device:u2" })
        XCTAssertEqual(r.statuses[u1.id], .pickOne)
        XCTAssertFalse(r.isSelectable(u1))
        XCTAssertEqual(r.tapPrefill(u1), AddFlightPrefill(flight: "6E 2341", date: "2026-12-12", source: .calendar))
        XCTAssertEqual(r.statuses[u2.id], .limit)
        XCTAssertTrue(u2.selected)
        XCTAssertEqual(r.finish?.counts, CalendarFinishCounts(tracked: 0, added: 0, pick: 1, retry: 1))
        XCTAssertEqual(r.finish?.counts.anything, false)
    }

    func testToggleAndSelectAll() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([
            event("u1", "Flight 6E 2341 DEL → BOM", "2026-12-12T06:00:00+05:30"),
            event("p1", "Flight 6E 101 DEL → BOM", "2026-06-05T06:00:00+05:30"),
        ], truncated: false)
        let m = model(device, flights: ScriptedFlights(), logbook: FakeLogbook())
        await m.start()
        m.toggle("device:u1")
        XCTAssertEqual(try results(m).primaryAction, .addPast(1))
        m.setAll(.past, selected: false)
        XCTAssertEqual(try results(m).primaryAction, .nothingSelected)
        m.setAll(.upcoming, selected: true)
        XCTAssertEqual(try results(m).primaryAction, .trackAll(1))
    }

    func testManualFallbackNeedsNoCalendarRetry() async {
        for restricted in [false, true] {
            let device = FakeDeviceCalendar()
            device.auth = restricted ? .restricted : .denied
            let finder = model(device, flights: ScriptedFlights(), logbook: FakeLogbook())
            await finder.start()
            await finder.recheckAccess()
            XCTAssertEqual(finder.state, .permissionDenied(restricted: restricted))
            XCTAssertEqual(device.requests, 0)
            XCTAssertTrue(device.ranges.isEmpty)
        }
    }

    func testBackFromSettingsWithAccessScansWithoutAsking() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .denied
        device.read = .events([event("u1", "Flight 6E 2341 DEL → BOM", "2026-12-12T06:00:00+05:30")], truncated: false)
        let m = model(device, flights: ScriptedFlights(), logbook: FakeLogbook())
        await m.start()
        XCTAssertEqual(m.state, .permissionDenied(restricted: false))
        // Still off: nothing changes and nothing is read.
        await m.recheckAccess()
        XCTAssertEqual(m.state, .permissionDenied(restricted: false))
        XCTAssertTrue(device.ranges.isEmpty)
        // Turned on in iOS Settings: the screen scans on its own.
        device.auth = .fullAccess
        await m.recheckAccess()
        XCTAssertEqual(try results(m).finds.upcoming.map(\.flight), ["6E 2341"])
        XCTAssertEqual(device.requests, 0, "never asks")
        // Results on screen: a foreground does not scan again.
        await m.recheckAccess()
        XCTAssertEqual(device.ranges.count, 1)
    }

    func testTheExplainerDoesNotAskOnForeground() async {
        let device = FakeDeviceCalendar()
        let m = model(device, flights: ScriptedFlights(), logbook: FakeLogbook())
        await m.start()
        XCTAssertEqual(m.state, .intro)
        await m.recheckAccess()
        XCTAssertEqual(m.state, .intro)
        XCTAssertEqual(device.requests, 0)
        XCTAssertTrue(device.ranges.isEmpty)
    }

    func testAFailedLogbookStillScans() async throws {
        let device = FakeDeviceCalendar()
        device.auth = .fullAccess
        device.read = .events([event("p1", "Flight 6E 101 DEL → BOM", "2026-06-05T06:00:00+05:30")], truncated: false)
        let logbook = FakeLogbook()
        logbook.mine = .offline
        let m = model(device, flights: ScriptedFlights(), logbook: logbook)
        await m.start()
        XCTAssertEqual(try results(m).finds.past.first?.state, .new)
    }
}

// MARK: - Passport and Add flight

final class CalendarPassportTests: XCTestCase {
    func testSourcesAndAnUnnumberedLongestLeg() throws {
        let json = #"{"scope":"all","year":2026,"flights":5,"distance_km":9000,"sources":{"tracked":3,"calendar":2},"longest":{"flight_id":null,"logbook_id":"1c2d","carrier":"","number":"","dep":"BLR","arr":"DXB","distance_km":2700}}"#
        let p = try XCTUnwrap(parsePassport(Data(json.utf8), fallbackYear: 2026))
        XCTAssertEqual(p.flightSources, PassportSources(tracked: 3, calendar: 2))
        let longest = try XCTUnwrap(p.longest)
        XCTAssertNil(longest.flightId)
        XCTAssertEqual(longest.logbookId, "1c2d")
        XCTAssertNil(longest.flightLabel)
        XCTAssertEqual(longest.routeLabel, "BLR → DXB")
    }

    func testOldAnswersDefaultToTracked() throws {
        let json = #"{"scope":"all","year":2026,"flights":4,"longest":{"flight_id":"f","carrier":"AI","number":"101","dep":"DEL","arr":"JFK","distance_km":11752}}"#
        let p = try XCTUnwrap(parsePassport(Data(json.utf8), fallbackYear: 2026))
        XCTAssertNil(p.sources)
        XCTAssertEqual(p.flightSources, PassportSources(tracked: 4, calendar: 0))
        XCTAssertEqual(p.longest?.routeLabel, "AI 101 · DEL → JFK")
        XCTAssertNil(p.longest?.logbookId)
    }
}

@MainActor
final class CalendarPastPrefillTests: XCTestCase {
    func testAPastPrefillOpensInPastModeAndSearchesThePast() async {
        let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)
        let past = FakeP3Search()
        let m = AddFlightModel(
            prefill: AddFlightPrefill(flight: "6E 4", date: "2026-05-01", source: .calendar, past: true),
            flights: FakeFlights(), clock: clock, homeTimeZone: "Asia/Kolkata", backendConfigured: true, googleConfigured: false,
            isAnonymous: true, defaultAlerts: MemoryAlerts(), past: past
        )
        XCTAssertTrue(m.state.pastMode)
        XCTAssertEqual(m.state.date, day("2026-05-01"))
        await m.start()
        XCTAssertEqual(past.pastSearches.first?.0, "6E 4")
        XCTAssertEqual(past.pastSearches.first?.1, day("2026-05-01"))
    }

    func testWithoutPastSearchItStaysUpcoming() {
        let clock = ManualClock(parseInstant("2026-12-01T04:00:00Z")!)
        let m = AddFlightModel(
            prefill: AddFlightPrefill(flight: "6E 4", date: "2026-05-01", source: .calendar, past: true),
            flights: FakeFlights(), clock: clock, homeTimeZone: "Asia/Kolkata", backendConfigured: true, googleConfigured: false,
            isAnonymous: true, defaultAlerts: MemoryAlerts(), past: nil
        )
        XCTAssertFalse(m.state.pastMode)
    }
}
