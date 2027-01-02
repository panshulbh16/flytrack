import Foundation
import XCTest
@testable import FlyTrackCore

// Air Time (docs/AIR_TIME_SPEC.md section 11.2): the same cases as Android's AirTimeTest, FlightLogTest,
// AirlineMonogramTest and InitialsTest. Each test names its case id (P1, F3, ...) in a comment.

private func airTimeFixtureData(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func airTimeFixtureObject(_ name: String) throws -> [String: Any] {
    try XCTUnwrap(JSON.object(from: try airTimeFixtureData(name)))
}

private func airTimeFixture() throws -> AirTime {
    try XCTUnwrap(parseAirTime(try airTimeFixtureData("air_time"), fallbackYear: 2026))
}

/// The keys migration 42 added to `my_passport`.
private let newAirTimeKeys = [
    "long_haul", "earth_laps", "aircraft_top", "delayed", "avg_delay_min", "airline_delay", "routes", "routes_total",
    "years", "locked_years", "member_since",
]

// MARK: - parsers

final class AirTimeParserTests: XCTestCase {
    // P1
    func testP1ReadsEveryNewField() throws {
        let airTime = try airTimeFixture()
        XCTAssertEqual(airTime.longHaul, 11)
        XCTAssertEqual(airTime.earthLaps, 4.9, accuracy: 0.0001)
        XCTAssertEqual(airTime.aircraftTop, CountedAircraft(model: "A321neo", count: 16))
        XCTAssertEqual(airTime.delayed.count, 29)
        XCTAssertEqual(airTime.delayed.known, 49)
        XCTAssertEqual(airTime.delayed.pct, 59)
        XCTAssertEqual(airTime.delayed.totalMin, 725)
        let worst = try XCTUnwrap(airTime.delayed.worst)
        XCTAssertEqual(worst.flightId, "9a1e77b0-0000-4000-8000-000000000003")
        XCTAssertEqual(worst.carrier, "AI")
        XCTAssertEqual(worst.number, "174")
        XCTAssertEqual(worst.dep, "SFO")
        XCTAssertEqual(worst.arr, "DEL")
        XCTAssertEqual(worst.date, LocalDate(year: 2024, month: 2, day: 23))
        XCTAssertEqual(worst.arrDelayMin, 72)
        XCTAssertEqual(airTime.avgDelayMin, 25)
        XCTAssertEqual(airTime.airlineDelay.map(\.carrier), ["6E", "AI", "EK"])
        XCTAssertEqual(airTime.airlineDelay.first, AirlineDelay(carrier: "6E", name: "IndiGo", totalMin: 310, delayed: 14, flights: 24))
        XCTAssertEqual(airTime.routes.count, 2)
        XCTAssertEqual(airTime.routes.first?.dep, "BLR")
        XCTAssertEqual(airTime.routes.first?.arr, "DEL")
        XCTAssertEqual(airTime.routes.first?.n, 11)
        XCTAssertEqual(airTime.routes.first?.depPoint.lat ?? 0, 13.1979, accuracy: 0.00001)
        XCTAssertEqual(airTime.routes.last?.arrPoint.lon ?? 0, -122.375, accuracy: 0.00001)
        XCTAssertEqual(airTime.routesTotal, 24)
        XCTAssertEqual(airTime.years, [2026, 2025, 2024, 2023])
        XCTAssertEqual(airTime.lockedYears, [])
        XCTAssertEqual(airTime.memberSince, LocalDate(year: 2025, month: 3, day: 14))
        XCTAssertEqual(Set(airTime.routeAirports.keys), ["BLR", "DEL", "SFO"])
    }

    // P1: every old field parses as before.
    func testP1OldFieldsAreUnchanged() throws {
        let airTime = try airTimeFixture()
        let old = try XCTUnwrap(parsePassport(try airTimeFixtureData("air_time"), fallbackYear: 2026))
        XCTAssertEqual(airTime.base, old)
        XCTAssertEqual(old.scope, .all)
        XCTAssertEqual(old.year, 2026)
        XCTAssertFalse(old.proLimited)
        XCTAssertEqual(old.flights, 53)
        XCTAssertEqual(old.distanceKm, 196_901)
        XCTAssertEqual(old.airborneMinutes, 16_740)
        XCTAssertEqual(old.blockMinutes, 18_010)
        XCTAssertEqual(old.sources, PassportSources(tracked: 49, calendar: 4))
        XCTAssertEqual(old.airports.count, 2)
        XCTAssertEqual(old.countries, ["AE", "IN", "MX", "MY", "SG", "US"])
        XCTAssertEqual(old.airlines.first?.name, "IndiGo")
        XCTAssertEqual(old.longest?.flightId, "5f0c2a9e-0000-4000-8000-000000000001")
        XCTAssertEqual(old.topRoute?.count, 6)
        XCTAssertEqual(old.delay.totalMin, 610)
        XCTAssertEqual(old.delay.onTimePct, 61)
        XCTAssertEqual(old.delay.worst?.depDelayMin, 64)
        XCTAssertEqual(old.co2Kg, 17_820)
        XCTAssertEqual(old.firstFlightDate, LocalDate(year: 2023, month: 12, day: 23))
    }

    // P2
    func testP2AnOldServerGetsTheDefaults() throws {
        var object = try airTimeFixtureObject("air_time")
        for key in newAirTimeKeys { object.removeValue(forKey: key) }
        let airTime = parseAirTime(object, fallbackYear: 2026)
        XCTAssertEqual(airTime.longHaul, 0)
        XCTAssertEqual(airTime.earthLaps, 4.9, accuracy: 0.0001)
        XCTAssertEqual(airTime.aircraftTop, CountedAircraft(model: "A321neo", count: 16))
        XCTAssertEqual(airTime.delayed, DelayedStats(count: 0, known: 0, pct: nil, totalMin: 0, worst: nil))
        XCTAssertNil(airTime.avgDelayMin)
        XCTAssertEqual(airTime.airlineDelay, [])
        XCTAssertEqual(airTime.routes, [])
        XCTAssertEqual(airTime.routesTotal, 0)
        XCTAssertEqual(airTime.years, [2026])
        XCTAssertEqual(airTime.lockedYears, [])
        XCTAssertNil(airTime.memberSince)
        XCTAssertEqual(airTime.base.flights, 53)
    }

    // P3
    func testP3RoutesWithoutNumericCoordinatesAreDropped() throws {
        let json = """
        { "flights": 3, "routes": [
          { "dep": "BLR", "arr": "DEL", "dep_lat": 13.1979, "dep_lon": 77.7063, "arr_lat": 28.5665, "arr_lon": 77.1031, "n": 2 },
          { "dep": "AAA", "arr": "BBB", "dep_lat": 1.5, "dep_lon": 2.5, "arr_lat": null, "arr_lon": 3.5, "n": 1 },
          { "dep": "CCC", "arr": "DDD", "dep_lat": "1.5", "dep_lon": 2.5, "arr_lat": 4.5, "arr_lon": 3.5, "n": 1 },
          { "dep": "DEL", "arr": "SFO", "dep_lat": 28.5665, "dep_lon": 77.1031, "arr_lat": 37.6188, "arr_lon": -122.375, "n": 1 }
        ], "routes_total": 4 }
        """
        let airTime = try XCTUnwrap(parseAirTime(Data(json.utf8), fallbackYear: 2026))
        XCTAssertEqual(airTime.routes.map(\.dep), ["BLR", "DEL"])
        XCTAssertEqual(airTime.routes.map(\.arr), ["DEL", "SFO"])
        XCTAssertEqual(airTime.routesTotal, 4)
    }

    // A null aircraft_top (no flight has a model) stays nil; it is not replaced by the list's first entry.
    func testANullTopPlaneStaysNil() throws {
        var object = try airTimeFixtureObject("air_time")
        object["aircraft_top"] = NSNull()
        XCTAssertNil(parseAirTime(object, fallbackYear: 2026).aircraftTop)
    }

    // S3: the server writes "no distance" as 0.0.
    func testZeroEarthLaps() throws {
        let airTime = try XCTUnwrap(parseAirTime(Data(#"{ "flights": 0, "distance_km": 0, "earth_laps": 0.0 }"#.utf8), fallbackYear: 2026))
        XCTAssertEqual(airTime.earthLaps, 0, accuracy: 0.0001)
        XCTAssertFalse(showsEarthLaps(airTime.earthLaps))
    }

    // P4
    func testP4ReadsAPageOfPastFlights() throws {
        let page = try XCTUnwrap(parsePastFlights(try airTimeFixtureData("past_flights")))
        XCTAssertEqual(page.scope, .all)
        XCTAssertNil(page.year)
        XCTAssertEqual(page.sort, .dateDesc)
        XCTAssertNil(page.q)
        XCTAssertFalse(page.proLimited)
        XCTAssertEqual(page.hidden, 0)
        XCTAssertEqual(page.total, 53)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.groups, [
            FlightLogGroup(key: "2026", count: 8), FlightLogGroup(key: "2025", count: 18),
            FlightLogGroup(key: "2024", count: 25), FlightLogGroup(key: "2023", count: 2),
        ])
        XCTAssertEqual(page.rows.count, 2)
        let tracked = page.rows[0]
        XCTAssertEqual(tracked.id, "t:5f0c2a9e-0000-4000-8000-000000000001")
        XCTAssertEqual(tracked.src, .tracked)
        XCTAssertEqual(tracked.flightId, "5f0c2a9e-0000-4000-8000-000000000001")
        XCTAssertNil(tracked.logbookId)
        XCTAssertEqual(tracked.flightLabel, "6E 1248")
        XCTAssertEqual(tracked.airlineName, "IndiGo")
        XCTAssertEqual(tracked.date, LocalDate(year: 2026, month: 11, day: 29))
        XCTAssertEqual(tracked.routeCodes, "SIN → BLR")
        XCTAssertEqual(tracked.depCity, "Singapore")
        XCTAssertEqual(tracked.arrCity, "Bengaluru")
        XCTAssertEqual(tracked.distanceKm, 3176)
        XCTAssertEqual(tracked.aircraftModel, "A321neo")
        XCTAssertEqual(tracked.aircraftReg, "VT-IUA")
        XCTAssertEqual(tracked.arrDelayMin, 22)
        XCTAssertEqual(tracked.group, "2026")
        XCTAssertTrue(tracked.opensDetail)
        let calendar = page.rows[1]
        XCTAssertEqual(calendar.src, .calendar)
        XCTAssertNil(calendar.carrier)
        XCTAssertNil(calendar.number)
        XCTAssertNil(calendar.flightLabel)
        XCTAssertNil(calendar.flightId)
        XCTAssertEqual(calendar.logbookId, "0b7d4c11-0000-4000-8000-000000000002")
        XCTAssertNil(calendar.aircraftModel)
        XCTAssertNil(calendar.arrDelayMin)
        XCTAssertFalse(calendar.opensDetail)
    }

    // P5
    func testP5ReadsTheFreeLimit() throws {
        var object = try airTimeFixtureObject("past_flights")
        object["pro_limited"] = true
        object["hidden"] = 12
        object["visible_from"] = "2025-12-01"
        object["scope"] = "last12"
        let page = parsePastFlights(object)
        XCTAssertTrue(page.proLimited)
        XCTAssertEqual(page.hidden, 12)
        XCTAssertEqual(page.visibleFrom, LocalDate(year: 2025, month: 12, day: 1))
        XCTAssertEqual(page.scope, .last12)
    }

    // P6
    func testP6UnknownValuesFallBack() throws {
        var object = try airTimeFixtureObject("past_flights")
        object["scope"] = "decade"
        object["sort"] = "seat"
        object.removeValue(forKey: "groups")
        let page = parsePastFlights(object)
        XCTAssertEqual(page.scope, .last12)
        XCTAssertEqual(page.sort, .dateDesc)
        XCTAssertEqual(page.groups, [])
        XCTAssertEqual(page.rows.count, 2)
    }
}

// MARK: - formatters

final class AirTimeFormatTests: XCTestCase {
    // F1, F2, F3, F4
    func testAirTimeText() {
        XCTAssertEqual(airTimeText(16_740), "11d 15h") // F1
        XCTAssertEqual(airTimeText(1284), "21h 24m") // F2
        XCTAssertEqual(airTimeText(45), "45m") // F3
        XCTAssertEqual(airTimeText(0), "0m")
        XCTAssertEqual(airTimeText(59), "59m")
        XCTAssertEqual(airTimeText(60), "1h 0m") // F4
        XCTAssertEqual(airTimeText(1440), "1d 0h")
        XCTAssertEqual(airTimeText(1439), "23h 59m")
        XCTAssertEqual(airTimeParts(16_740), AirTimeParts(days: 11, hours: 15, minutes: 0))
        XCTAssertEqual(airTimeParts(1284), AirTimeParts(days: 0, hours: 21, minutes: 24))
        XCTAssertEqual(airTimeParts(-5), AirTimeParts(days: 0, hours: 0, minutes: 0))
    }

    // F5, F6
    func testLostTimeText() {
        XCTAssertEqual(lostTimeText(52), "52 min") // F5
        XCTAssertEqual(lostTimeText(59), "59 min")
        XCTAssertEqual(lostTimeText(60), "1 h") // F6
        XCTAssertEqual(lostTimeText(89), "1 h")
        XCTAssertEqual(lostTimeText(90), "2 h")
        XCTAssertEqual(lostTimeText(725), "12 h")
        XCTAssertEqual(lostTimeParts(52), LostTimeParts(value: 52, unit: .minutes))
        XCTAssertEqual(lostTimeParts(725), LostTimeParts(value: 12, unit: .hours))
    }

    // F7
    func testDurationText() {
        XCTAssertEqual(durationText(72), "1 h 12 min")
        XCTAssertEqual(durationText(120), "2 h")
        XCTAssertEqual(durationText(29), "29 min")
        XCTAssertEqual(durationText(0), "0 min")
    }

    // F8
    func testLostShare() {
        XCTAssertEqual(lostSharePercent(lostMin: 725, airborneMin: 16_740), 4)
        XCTAssertEqual(lostSharePercent(lostMin: 10, airborneMin: 16_740), 0)
        XCTAssertGreaterThan(lostShare(lostMin: 10, airborneMin: 16_740), 0, "the text says less than 1%")
        XCTAssertEqual(lostSharePercent(lostMin: 100, airborneMin: 0), 0)
        XCTAssertEqual(lostShare(lostMin: 100, airborneMin: 0), 0)
        XCTAssertEqual(lostSharePercent(lostMin: 500, airborneMin: 400), 100)
        XCTAssertEqual(lostShare(lostMin: 500, airborneMin: 400), 1)
    }

    // F9
    func testEarthLapsText() {
        XCTAssertEqual(earthLapsText(4.9), "4.9")
        XCTAssertEqual(earthLapsText(12), "12.0")
        XCTAssertTrue(showsEarthLaps(4.9))
        XCTAssertFalse(showsEarthLaps(0.04))
        XCTAssertTrue(showsEarthLaps(0.1))
    }

    // F10
    func testBarFraction() {
        XCTAssertEqual(barFraction(310, max: 310), 1.0, accuracy: 0.0001)
        XCTAssertEqual(barFraction(185, max: 310), 0.5968, accuracy: 0.0001)
        XCTAssertEqual(barFraction(5, max: 0), 0.0, accuracy: 0.0001)
    }

    // F11
    func testFlagEmoji() {
        XCTAssertEqual(flagEmoji("IN"), "\u{1F1EE}\u{1F1F3}")
        XCTAssertEqual(flagEmoji("us"), "\u{1F1FA}\u{1F1F8}")
        XCTAssertNil(flagEmoji("U1"))
        XCTAssertNil(flagEmoji("IND"))
        XCTAssertNil(flagEmoji(""))
    }
}

// MARK: - chips, sort, sections, arcs

final class AirTimeChipTests: XCTestCase {
    // C1
    func testC1ProChips() {
        let chips = airTimeChips(years: [2026, 2025, 2024, 2023], lockedYears: [], isPro: true)
        XCTAssertEqual(chips.map(\.kind), [.all, .year(2026), .year(2025), .year(2024), .year(2023)])
        XCTAssertFalse(chips.contains { $0.locked })
        XCTAssertEqual(chips.map(\.selection), [.overview, .year(2026), .year(2025), .year(2024), .year(2023)])
    }

    // C2
    func testC2FreeChipsLockOlderYears() {
        let chips = airTimeChips(years: [2026, 2025, 2024], lockedYears: [2025, 2024], isPro: false)
        XCTAssertEqual(chips.map(\.kind), [.last12, .year(2026), .year(2025), .year(2024)])
        XCTAssertEqual(chips.map(\.locked), [false, false, true, true])
    }

    // C3
    func testC3NoYearsAndDuplicates() {
        XCTAssertEqual(airTimeChips(years: [], lockedYears: [], isPro: false).map(\.kind), [.last12])
        XCTAssertEqual(airTimeChips(years: [2026, 2026], lockedYears: [], isPro: true).map(\.kind), [.all, .year(2026)])
    }

    // C4
    func testC4NextSort() {
        XCTAssertEqual(nextSort(.dateDesc, tapped: .date), .dateAsc)
        XCTAssertEqual(nextSort(.dateAsc, tapped: .date), .dateDesc)
        XCTAssertEqual(nextSort(.from, tapped: .date), .dateDesc)
        XCTAssertEqual(nextSort(.dateDesc, tapped: .airline), .airline)
        XCTAssertEqual(nextSort(.airline, tapped: .airline), .airline)
        for sort in FlightLogSort.allCases { XCTAssertEqual(nextSort(.dateDesc, tapped: sort.chip).chip, sort.chip) }
        XCTAssertEqual(FlightLogSort.allCases.map(\.rawValue), ["date_desc", "date_asc", "from", "to", "airline", "plane", "reg"])
    }

    private func row(_ id: String, group: String) -> PastFlight {
        PastFlight(id: id, src: .tracked, flightId: id, dep: "BLR", arr: "DEL", group: group)
    }

    // C5
    func testC5SectionsFollowTheRows() {
        let sections = flightLogSections(
            rows: [row("a", group: "2026"), row("b", group: "2026"), row("c", group: "2025")],
            groups: [FlightLogGroup(key: "2026", count: 8), FlightLogGroup(key: "2025", count: 18)]
        )
        XCTAssertEqual(sections.map(\.key), ["2026", "2025"])
        XCTAssertEqual(sections.map(\.rows.count), [2, 1])
        XCTAssertEqual(sections.map(\.count), [8, 18])
        XCTAssertEqual(Set(sections.map(\.id)).count, 2)
    }

    // C6
    func testC6MissingGroupAndUnknownKey() {
        let sections = flightLogSections(
            rows: [row("a", group: "A321neo"), row("b", group: "A321neo"), row("c", group: "")],
            groups: [FlightLogGroup(key: "", count: 4)]
        )
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections[0].count, 2, "no server count: the rows seen")
        XCTAssertFalse(sections[0].isUnknown)
        XCTAssertEqual(sections[1].key, "")
        XCTAssertTrue(sections[1].isUnknown)
        XCTAssertEqual(sections[1].count, 4)
        XCTAssertEqual(flightLogSections(rows: [], groups: []), [])
    }

    // C8
    func testC8AShortRouteIsOneLine() {
        let blr = GeoPoint(lat: 13.1979, lon: 77.7063)
        let del = GeoPoint(lat: 28.5665, lon: 77.1031)
        let arcs = routeArcs([AirTimeRoute(dep: "BLR", arr: "DEL", depPoint: blr, arrPoint: del, n: 11)])
        XCTAssertEqual(arcs.count, 1)
        XCTAssertEqual(arcs[0].count, 49)
        XCTAssertEqual(arcs[0].first, blr)
        XCTAssertEqual(arcs[0].last, del)
    }

    // C9
    func testC9APacificRouteIsSplitAtTheAntimeridian() {
        let nrt = GeoPoint(lat: 35.7647, lon: 140.3864)
        let lax = GeoPoint(lat: 33.9425, lon: -118.4081)
        let arcs = routeArcs([AirTimeRoute(dep: "LAX", arr: "NRT", depPoint: nrt, arrPoint: lax, n: 1)])
        XCTAssertEqual(arcs.count, 2)
        XCTAssertEqual(arcs.map(\.count).reduce(0, +), 49)
        for line in arcs {
            for index in line.indices.dropFirst() {
                XCTAssertLessThanOrEqual(abs(line[index].lon - line[index - 1].lon), 180)
            }
        }
        XCTAssertEqual(routeArcs([]).count, 0)
    }

    func testCleanFlightLogQuery() {
        XCTAssertNil(cleanFlightLogQuery(""))
        XCTAssertNil(cleanFlightLogQuery("   "))
        XCTAssertEqual(cleanFlightLogQuery("  6E 1248 "), "6E 1248")
        XCTAssertEqual(cleanFlightLogQuery(String(repeating: "a", count: 60))?.count, 40)
        XCTAssertEqual(PastFlightsQuery(selection: .overview, sort: .dateDesc, q: nil, limit: 50, offset: 0).scopeArgument, "all")
        XCTAssertEqual(PastFlightsQuery(selection: .year(2025), sort: .dateDesc, q: nil, limit: 50, offset: 0).scopeArgument, "year")
        XCTAssertEqual(AirTimeSelection.year(2025).yearArgument, 2025)
        XCTAssertNil(AirTimeSelection.overview.yearArgument)
    }
}

// MARK: - monogram

final class AirlineMonogramTests: XCTestCase {
    // M1, M2
    func testCuratedColours() {
        XCTAssertEqual(monogramColor("6E"), 0x1F2F86)
        XCTAssertEqual(monogramColor("AI"), 0xB01E2C)
        XCTAssertEqual(monogramColor("EK"), 0xB01226)
        XCTAssertEqual(monogramColor("B6"), 0x003876)
        XCTAssertEqual(monogramColor("6e"), 0x1F2F86) // M2
        XCTAssertEqual(monogramAirlines.count, 43)
        XCTAssertEqual(Set(monogramAirlines.map(\.code)).count, 43)
    }

    // M3 to M7
    func testHashedColours() {
        XCTAssertEqual(fnv1a32("ZZ"), 924_325_685) // M3
        XCTAssertEqual(monogramColor("ZZ"), 0x375A5A)
        XCTAssertEqual(fnv1a32("9W"), 1_795_108_441) // M4
        XCTAssertEqual(monogramColor("9W"), 0x3F5E8C)
        XCTAssertEqual(fnv1a32("G8"), 382_763_450) // M5
        XCTAssertEqual(monogramColor("G8"), 0x2E6474)
        XCTAssertEqual(fnv1a32("XY"), 2_014_576_730) // M6
        XCTAssertEqual(monogramColor("XY"), 0x2E6474)
        XCTAssertEqual(fnv1a32("A1"), 2_614_480_967) // M7
        XCTAssertEqual(monogramColor("A1"), 0x4A5563)
    }

    // M8
    func testAnythingElseIsTheGenericTile() {
        XCTAssertNil(monogramColor(""))
        XCTAssertNil(monogramColor("6"))
        XCTAssertNil(monogramColor("ABC"))
        XCTAssertNil(monogramColor("é1"))
        XCTAssertNil(monogramColor(nil))
    }

    // M9
    func testWhiteTextIsReadableOnEveryColour() {
        XCTAssertEqual(monogramFallbackPalette.count, 12)
        for color in monogramFallbackPalette + monogramAirlines.map(\.color) {
            XCTAssertGreaterThanOrEqual(contrastWithWhite(color), 4.5, String(color, radix: 16))
        }
    }

    // 3.7: server name, then the table's name, then the code.
    func testAirlineDisplayName() {
        XCTAssertEqual(airlineDisplayName(name: "IndiGo Airlines", carrier: "6E"), "IndiGo Airlines")
        XCTAssertEqual(airlineDisplayName(name: nil, carrier: "6e"), "IndiGo")
        XCTAssertEqual(airlineDisplayName(name: " ", carrier: "ZZ"), "ZZ")
        XCTAssertNil(airlineDisplayName(name: nil, carrier: nil))
    }
}

// MARK: - profile

final class InitialsTests: XCTestCase {
    func testCleanNameAndInitials() {
        // I1
        XCTAssertEqual(cleanDisplayName("Panshul Bharadwaj"), "Panshul Bharadwaj")
        XCTAssertEqual(initials("Panshul Bharadwaj"), "PB")
        // I2
        XCTAssertEqual(cleanDisplayName("  asha  "), "asha")
        XCTAssertEqual(initials("  asha  "), "A")
        // I3
        XCTAssertEqual(cleanDisplayName("Mary Jane Watson"), "Mary Jane Watson")
        XCTAssertEqual(initials("Mary Jane Watson"), "MW")
        // I4
        XCTAssertEqual(cleanDisplayName(""), "")
        XCTAssertEqual(cleanDisplayName("   "), "")
        XCTAssertNil(initials(""))
        XCTAssertNil(initials("   "))
        XCTAssertNil(initials(nil))
        // I5: the accent stays with its letter.
        let decomposed = "e\u{301}mile zola"
        XCTAssertEqual(Array(cleanDisplayName(decomposed).unicodeScalars), Array(decomposed.unicodeScalars))
        XCTAssertEqual(initials(decomposed).map { Array($0.unicodeScalars) }, Array("E\u{301}Z".unicodeScalars))
        // I6
        XCTAssertEqual(cleanDisplayName("A\u{202E}B  C"), "AB C")
        XCTAssertEqual(initials("A\u{202E}B  C"), "AC")
        // I7
        XCTAssertEqual(cleanDisplayName("émile zola"), "émile zola")
        XCTAssertEqual(initials("émile zola"), "ÉZ")
    }

    // I8
    func testTheNameLimit() {
        let forty = String(repeating: "a", count: 40)
        XCTAssertTrue(isDisplayNameValid(forty))
        XCTAssertFalse(isDisplayNameValid(forty + "b"))
        XCTAssertTrue(isDisplayNameValid("  " + forty + "  "), "the limit counts the cleaned name")
        XCTAssertEqual(initials(forty + "b"), "A")
        XCTAssertFalse(isDisplayNameValid(""))
    }

    @MainActor
    func testProfilePrefillIsPrivateUntilSave() async {
        let saver = FakeNameSaver()
        let name = suggestedProfileName([nil, " ", "me@example.com", String(repeating: "x", count: 41), " Ana  Ray "])
        XCTAssertEqual(name, "Ana Ray")
        XCTAssertNil(suggestedProfileName([nil, " ", "me@example.com"]))
        let existing = EditProfileModel(stored: "Alias", suggestion: name, saver: saver)
        XCTAssertEqual(existing.state.text, "Alias")
        XCTAssertFalse(existing.state.canSave)
        let fresh = EditProfileModel(stored: nil, suggestion: name, saver: saver)
        XCTAssertEqual(fresh.state.text, "Ana Ray")
        XCTAssertTrue(fresh.state.canSave)
        XCTAssertTrue(saver.names.isEmpty)
        _ = await fresh.save()
        XCTAssertEqual(saver.names, ["Ana Ray"])
    }

    // W5: Save is off when nothing changed; a failure keeps the text.
    @MainActor
    func testEditProfileModel() async {
        let saver = FakeNameSaver()
        let model = EditProfileModel(stored: "Asha Rao", saver: saver)
        XCTAssertFalse(model.state.canSave)
        XCTAssertEqual(model.state.initialsText, "AR")
        model.setText("  Asha   Rao ")
        XCTAssertFalse(model.state.canSave, "the cleaned name is the stored one")
        model.setText(String(repeating: "x", count: 41))
        XCTAssertTrue(model.state.isTooLong)
        XCTAssertFalse(model.state.canSave)
        model.setText("Asha R")
        XCTAssertTrue(model.state.canSave)
        saver.succeeds = false
        let failed = await model.save()
        XCTAssertFalse(failed)
        XCTAssertTrue(model.state.failed)
        XCTAssertFalse(model.state.saved)
        XCTAssertEqual(model.state.text, "Asha R")
        XCTAssertEqual(model.state.stored, "Asha Rao")
        saver.succeeds = true
        let saved = await model.save()
        XCTAssertTrue(saved)
        XCTAssertTrue(model.state.saved)
        XCTAssertEqual(model.state.stored, "Asha R")
        XCTAssertFalse(model.state.canSave)
        XCTAssertEqual(saver.names, ["Asha R", "Asha R"])
        for invalid in ["", "   ", "\u{200B}"] {
            model.setText(invalid)
            XCTAssertFalse(model.state.canSave)
            _ = await model.save()
        }
        XCTAssertEqual(saver.names.count, 2)
        XCTAssertEqual(model.state.stored, "Asha R")
    }
}

@MainActor
final class FakeNameSaver: DisplayNameSaving {
    var succeeds = true
    var names: [String?] = []
    func saveDisplayName(_ name: String?) async -> Bool {
        names.append(name)
        return succeeds
    }
}

// MARK: - W5 models

@MainActor
final class FakeAirTimeSource: AirTimeSource {
    var answer: (Int?) -> AirTimeResult = { _ in .failed }
    var years: [Int?] = []
    func airTime(year: Int?) async -> AirTimeResult {
        years.append(year)
        return answer(year)
    }
}

@MainActor
final class FakePastFlights: PastFlightsSource {
    var answer: (PastFlightsQuery) -> PastFlightsResult = { _ in .failed }
    var queries: [PastFlightsQuery] = []
    func pastFlights(_ query: PastFlightsQuery) async -> PastFlightsResult {
        queries.append(query)
        return answer(query)
    }
}

/// `count` rows starting at `offset` of a list that has `total` in all.
private func logPage(total: Int, query: PastFlightsQuery, proLimited: Bool = false, hidden: Int = 0) -> PastFlightsPage {
    let upper = min(total, query.offset + query.limit)
    let rows: [PastFlight] = query.offset < upper
        ? (query.offset..<upper).map { PastFlight(id: "t:\($0)", src: .tracked, flightId: "\($0)", dep: "BLR", arr: "DEL", group: "2026") }
        : []
    return PastFlightsPage(
        scope: proLimited ? .last12 : .all, sort: query.sort, q: query.q, proLimited: proLimited, hidden: hidden, total: total,
        limit: query.limit, offset: query.offset, hasMore: query.offset + rows.count < total,
        groups: [FlightLogGroup(key: "2026", count: total)], rows: rows
    )
}

final class AirTimeModelTests: XCTestCase {
    private func answers() throws -> (overview: AirTime, y2025: AirTime) {
        let overview = try airTimeFixture()
        var y2025 = overview
        y2025.base.scope = .year
        y2025.base.year = 2025
        y2025.base.flights = 18
        return (overview, y2025)
    }

    // W5: a chip change shows the kept answer at once, then refreshes it.
    @MainActor
    func testAChipChangeUsesTheKeptAnswerThenRefreshes() async throws {
        let (overview, y2025) = try answers()
        let source = FakeAirTimeSource()
        source.answer = { year in .airTime(year == nil ? overview : y2025) }
        let past = FakePastFlights()
        past.answer = { query in .page(logPage(total: 53, query: query)) }
        let clock = ManualClock(parseInstant("2026-12-02T10:00:00Z")!)
        let model = AirTimeModel(source: source, pastFlights: past, clock: clock)
        XCTAssertTrue(model.state.isLoading)
        XCTAssertNil(model.state.airTime)

        await model.load()
        XCTAssertEqual(source.years, [nil])
        XCTAssertEqual(model.state.airTime?.base.flights, 53)
        XCTAssertFalse(model.state.isLoading)
        XCTAssertEqual(model.state.years, [2026, 2025, 2024, 2023])
        XCTAssertEqual(model.state.chips(isPro: false).first?.kind, .all, "the overview answer says all time")
        XCTAssertEqual(model.state.preview.count, AirTimeModel.previewRows)
        XCTAssertEqual(past.queries.last, PastFlightsQuery(selection: .overview, sort: .dateDesc, q: nil, limit: 5, offset: 0))

        // Shown again within a minute: nothing is asked.
        await model.load()
        XCTAssertEqual(source.years, [nil])
        // Later: refreshed.
        clock.advance(seconds: 61)
        await model.load()
        XCTAssertEqual(source.years, [nil, nil])

        // A chip without a kept answer loads.
        var seen: [AirTimeState] = []
        model.onChange = { seen.append($0) }
        await model.select(.year(2025))
        XCTAssertEqual(source.years, [nil, nil, 2025])
        XCTAssertNil(seen.first?.airTime, "nothing kept for 2025: the screen shows its loading state")
        XCTAssertEqual(seen.first?.isLoading, true)
        XCTAssertEqual(model.state.airTime?.base.flights, 18)
        XCTAssertEqual(past.queries.last?.selection, .year(2025))

        // Back to the overview: the kept answer is on screen before the request returns.
        seen = []
        await model.select(.overview)
        XCTAssertEqual(seen.first?.airTime?.base.flights, 53)
        XCTAssertEqual(seen.first?.isLoading, true)
        XCTAssertEqual(seen.first?.preview.count, 5)
        XCTAssertEqual(source.years, [nil, nil, 2025, nil])
        XCTAssertFalse(model.state.isLoading)

        // Selecting the selected chip does nothing.
        await model.select(.overview)
        XCTAssertEqual(source.years.count, 4)
    }

    // W5: an error keeps the kept answer; without one the screen has only the problem.
    @MainActor
    func testErrorsWithAndWithoutAKeptAnswer() async throws {
        let (overview, _) = try answers()
        let source = FakeAirTimeSource()
        source.answer = { _ in .airTime(overview) }
        let model = AirTimeModel(source: source, clock: ManualClock(parseInstant("2026-12-02T10:00:00Z")!))
        await model.load()
        source.answer = { _ in .offline }
        await model.refresh()
        XCTAssertEqual(model.state.problem, .offline)
        XCTAssertEqual(model.state.airTime?.base.flights, 53, "a failed refresh keeps the last answer")
        XCTAssertFalse(model.state.isLoading)

        await model.select(.year(2024))
        XCTAssertEqual(model.state.problem, .offline)
        XCTAssertNil(model.state.airTime)
        XCTAssertEqual(model.state.selection, .year(2024))

        source.answer = { _ in .failed }
        await model.refresh()
        XCTAssertEqual(model.state.problem, .failed)
        source.answer = { _ in .notConfigured }
        await model.refresh()
        XCTAssertEqual(model.state.problem, .notConfigured)
    }

    // W5: removing a calendar flight drops every kept answer.
    @MainActor
    func testInvalidateDropsTheKeptAnswers() async throws {
        let (overview, _) = try answers()
        let source = FakeAirTimeSource()
        source.answer = { _ in .airTime(overview) }
        let model = AirTimeModel(source: source, clock: ManualClock(parseInstant("2026-12-02T10:00:00Z")!))
        await model.load()
        XCTAssertEqual(source.years.count, 1)
        model.invalidate()
        await model.load()
        XCTAssertEqual(source.years.count, 2, "nothing is kept, so the tab asks again")
        model.reset()
        XCTAssertNil(model.state.airTime)
        XCTAssertEqual(model.state.years, [])
        XCTAssertEqual(model.state.selection, .overview)
    }

    // A flight is added while a request is running: the request still ends the loading state and shows its answer.
    @MainActor
    func testInvalidateWhileLoadingStillShowsTheAnswer() async throws {
        let (overview, _) = try answers()
        let source = FakeAirTimeSource()
        let model = AirTimeModel(source: source, clock: ManualClock(parseInstant("2026-12-02T10:00:00Z")!))
        var invalidated = 0
        // The kept answers are dropped in the middle of the request.
        source.answer = { _ in
            model.invalidate()
            invalidated += 1
            return .airTime(overview)
        }
        var published: [AirTimeState] = []
        model.onChange = { published.append($0) }
        await model.load()
        XCTAssertEqual(invalidated, 1)
        XCTAssertEqual(published.first?.isLoading, true)
        XCTAssertEqual(published.last?.isLoading, false, "the screen must not stay on its skeleton")
        XCTAssertEqual(published.last?.airTime?.base.flights, 53)
        XCTAssertNil(published.last?.problem)
        XCTAssertEqual(model.state.airTime?.base.flights, 53)
    }

    // Signing out while a request is running drops its answer: it belongs to the previous account.
    @MainActor
    func testResetWhileLoadingDropsTheAnswer() async throws {
        let (overview, _) = try answers()
        let source = FakeAirTimeSource()
        let model = AirTimeModel(source: source, clock: ManualClock(parseInstant("2026-12-02T10:00:00Z")!))
        source.answer = { _ in
            model.reset()
            return .airTime(overview)
        }
        await model.load()
        XCTAssertNil(model.state.airTime)
        XCTAssertEqual(model.state.years, [])
        XCTAssertFalse(model.state.isLoading)
        // The next visit asks again, for the new account.
        source.answer = { _ in .airTime(overview) }
        await model.load()
        XCTAssertEqual(source.years.count, 2)
        XCTAssertEqual(model.state.airTime?.base.flights, 53)
    }

    // C7
    @MainActor
    func testC7AYearWithoutFlightsFallsBackToTheOverview() async throws {
        let (overview, _) = try answers()
        var y2023 = overview
        y2023.base.scope = .year
        y2023.base.year = 2023
        let source = FakeAirTimeSource()
        source.answer = { year in .airTime(year == nil ? overview : y2023) }
        let model = AirTimeModel(source: source, clock: ManualClock(parseInstant("2026-12-02T10:00:00Z")!))
        await model.load()
        await model.select(.year(2023))
        XCTAssertEqual(model.state.selection, .year(2023))

        var shrunk = y2023
        shrunk.years = [2026, 2025]
        shrunk.base.flights = 0
        var overviewNow = overview
        overviewNow.years = [2026, 2025]
        source.answer = { year in .airTime(year == nil ? overviewNow : shrunk) }
        await model.refresh()
        XCTAssertEqual(model.state.selection, .overview)
        XCTAssertEqual(model.state.years, [2026, 2025])
        XCTAssertEqual(model.state.airTime?.base.flights, 53)
        XCTAssertEqual(source.years.count, 4)
        XCTAssertNil(source.years[3], "the overview was asked for after the fallback")
        XCTAssertFalse(model.state.isLoading)
    }
}

final class FlightLogModelTests: XCTestCase {
    @MainActor
    private func makeModel(total: Int, proLimited: Bool = false, hidden: Int = 0) -> (FlightLogModel, FakePastFlights) {
        let source = FakePastFlights()
        source.answer = { query in .page(logPage(total: total, query: query, proLimited: proLimited, hidden: hidden)) }
        return (FlightLogModel(source: source, sleep: { _ in }), source)
    }

    // W5: the next page appends; a new search starts again from the first page.
    @MainActor
    func testPagingAndSearch() async {
        let (model, source) = makeModel(total: 120)
        await model.load()
        XCTAssertEqual(model.state.rows.count, 50)
        XCTAssertTrue(model.state.hasMore)
        XCTAssertTrue(model.state.loaded)
        XCTAssertEqual(model.state.sections.first?.count, 120)

        // A row near the top asks for nothing; one of the last ten asks for the next page.
        await model.rowAppeared("t:3")
        XCTAssertEqual(source.queries.count, 1)
        await model.rowAppeared("t:45")
        XCTAssertEqual(source.queries.count, 2)
        XCTAssertEqual(source.queries[1].offset, 50)
        XCTAssertEqual(model.state.rows.count, 100)
        await model.loadMore()
        XCTAssertEqual(model.state.rows.count, 120)
        XCTAssertFalse(model.state.hasMore)
        await model.loadMore()
        XCTAssertEqual(source.queries.count, 3, "nothing more to load")
        XCTAssertEqual(Set(model.state.rows.map(\.id)).count, 120)

        // Coming back to the screen keeps the list.
        await model.load()
        XCTAssertEqual(source.queries.count, 3)

        await model.setQuery("  indigo ")
        XCTAssertEqual(source.queries.count, 4)
        XCTAssertEqual(source.queries[3].q, "indigo")
        XCTAssertEqual(source.queries[3].offset, 0)
        XCTAssertEqual(model.state.rows.count, 50)
        XCTAssertEqual(model.state.query, "  indigo ")

        // The same cleaned query is not sent twice.
        await model.setQuery("indigo")
        XCTAssertEqual(source.queries.count, 4)
        await model.setQuery("")
        XCTAssertEqual(source.queries.count, 5)
        XCTAssertNil(source.queries[4].q)
    }

    // W5: a sort change keeps the search and the chip, and starts again from the first page.
    @MainActor
    func testSortAndChipChangesResetPaging() async {
        let (model, source) = makeModel(total: 120)
        await model.load()
        await model.loadMore()
        await model.setQuery("del")
        await model.tap(.airline)
        XCTAssertEqual(model.state.sort, .airline)
        XCTAssertEqual(source.queries.last, PastFlightsQuery(selection: .overview, sort: .airline, q: "del", limit: 50, offset: 0))
        XCTAssertEqual(model.state.rows.count, 50)
        await model.tap(.airline)
        XCTAssertEqual(source.queries.count, 4, "tapping the selected chip changes nothing")
        await model.tap(.date)
        XCTAssertEqual(model.state.sort, .dateDesc)
        await model.tap(.date)
        XCTAssertEqual(model.state.sort, .dateAsc)
        await model.select(.year(2025))
        XCTAssertEqual(source.queries.last, PastFlightsQuery(selection: .year(2025), sort: .dateAsc, q: "del", limit: 50, offset: 0))
        await model.select(.year(2025))
        XCTAssertEqual(source.queries.count, 7)
    }

    // W5: the "older flights are in Pro" row shows only when the free plan hid something.
    @MainActor
    func testTheHiddenRowShowsOnlyWhenLimited() async {
        let (limited, _) = makeModel(total: 8, proLimited: true, hidden: 12)
        await limited.load()
        XCTAssertTrue(limited.state.showsHiddenRow)
        XCTAssertEqual(limited.state.hidden, 12)
        let (nothingHidden, _) = makeModel(total: 8, proLimited: true, hidden: 0)
        await nothingHidden.load()
        XCTAssertFalse(nothingHidden.state.showsHiddenRow)
        let (pro, _) = makeModel(total: 8)
        await pro.load()
        XCTAssertFalse(pro.state.showsHiddenRow)
        XCTAssertFalse(pro.state.hasMore)
    }

    @MainActor
    func testErrorsAndEmptyStates() async {
        let source = FakePastFlights()
        source.answer = { _ in .offline }
        let model = FlightLogModel(source: source, sleep: { _ in })
        await model.load()
        XCTAssertEqual(model.state.problem, .offline)
        XCTAssertFalse(model.state.loaded)
        XCTAssertFalse(model.state.isEmpty)

        source.answer = { query in .page(logPage(total: 0, query: query)) }
        await model.refresh()
        XCTAssertNil(model.state.problem)
        XCTAssertTrue(model.state.isEmpty)
        XCTAssertFalse(model.state.isNoMatch)
        await model.setQuery("zzz")
        XCTAssertTrue(model.state.isNoMatch)
        XCTAssertFalse(model.state.isEmpty)

        // A later page that fails keeps the rows and offers "Try again".
        source.answer = { query in query.offset == 0 ? .page(logPage(total: 80, query: query)) : .failed }
        await model.setQuery("")
        XCTAssertEqual(model.state.rows.count, 50)
        await model.loadMore()
        XCTAssertTrue(model.state.moreFailed)
        XCTAssertEqual(model.state.rows.count, 50)
        let before = source.queries.count
        await model.rowAppeared("t:49")
        XCTAssertEqual(source.queries.count, before, "the footer's button asks again, not scrolling")
        source.answer = { query in .page(logPage(total: 80, query: query)) }
        await model.loadMore()
        XCTAssertEqual(source.queries.count, before + 1)
        XCTAssertFalse(model.state.moreFailed)
        XCTAssertEqual(model.state.rows.count, 80)
    }
}

// MARK: - W1, W3 wording guards

/// The iOS folder, found from this file: `ios/FlyTrackCore/Tests/FlyTrackCoreTests/AirTimeTests.swift`.
private let airTimeIosRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // FlyTrackCoreTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // FlyTrackCore
    .deletingLastPathComponent() // ios

private let airTimeCatalogs = [
    "FlyTrack", "FlightActivity", "FlyTrackWidget", "FlyTrackWatch", "FlyTrackWatchComplication",
].map { airTimeIosRoot.appendingPathComponent("\($0)/Localizable.xcstrings") }

/// Every string value anywhere under a catalog entry.
private func allStrings(_ node: Any?) -> [String] {
    if let text = node as? String { return [text] }
    if let object = node as? [String: Any] { return object.values.flatMap { allStrings($0) } }
    if let list = node as? [Any] { return list.flatMap { allStrings($0) } }
    return []
}

private func mentionsTheOldName(_ text: String) -> Bool {
    text.range(of: "passport", options: .caseInsensitive) != nil
}

/// Collects the text of the string literals of a Swift file, without their `\(...)` interpolations, so a variable
/// named in an interpolation is not taken for wording. Good enough for one-line literals, which is all the app uses
/// for text.
private struct SwiftLiteralScanner {
    let chars: [Character]
    var index = 0
    var found: [String] = []

    init(_ source: String) { chars = Array(source) }

    private func peek(_ offset: Int) -> Character? {
        index + offset < chars.count ? chars[index + offset] : nil
    }

    mutating func run() -> [String] {
        while index < chars.count {
            let c = chars[index]
            if c == "/" && peek(1) == "/" {
                while index < chars.count && !chars[index].isNewline { index += 1 }
            } else if c == "\"" {
                readLiteral()
            } else {
                index += 1
            }
        }
        return found
    }

    /// `index` is at the opening quote.
    private mutating func readLiteral() {
        index += 1
        var text = ""
        while index < chars.count {
            let c = chars[index]
            if c == "\\" {
                if peek(1) == "(" {
                    index += 2
                    skipInterpolation()
                } else {
                    index += 2
                }
            } else if c == "\"" {
                index += 1
                break
            } else if c.isNewline {
                break
            } else {
                text.append(c)
                index += 1
            }
        }
        found.append(text)
    }

    /// `index` is just after `\(`: moves past the matching `)`. Literals inside are collected too.
    private mutating func skipInterpolation() {
        var depth = 1
        while index < chars.count && depth > 0 {
            let c = chars[index]
            if c == "\"" {
                readLiteral()
            } else if c.isNewline {
                return
            } else {
                if c == "(" { depth += 1 }
                if c == ")" { depth -= 1 }
                index += 1
            }
        }
    }
}

final class AirTimeWordingTests: XCTestCase {
    private func requireSources() throws {
        // The guards read the app's files next to the package; skip where only the package is checked out.
        try XCTSkipUnless(FileManager.default.fileExists(atPath: airTimeCatalogs[0].path), "App sources are not next to the package")
    }

    private func catalogStrings(_ url: URL) throws -> [String: Any] {
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(root["strings"] as? [String: Any])
    }

    // W1 (section 9.3): the feature is called Air Time in every catalog, and the catalogs are English only.
    func testNoPassportWording() throws {
        try requireSources()
        var found: [String] = []
        for url in airTimeCatalogs {
            let file = url.deletingLastPathComponent().lastPathComponent
            for (key, value) in try catalogStrings(url) {
                if mentionsTheOldName(key) { found.append("\(file): key \"\(key)\"") }
                for text in allStrings(value) where mentionsTheOldName(text) { found.append("\(file): \"\(key)\" has the value \"\(text)\"") }
                let localizations = (value as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
                for language in localizations.keys where language != "en" { found.append("\(file): \"\(key)\" has a \(language) value") }
            }
        }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    // W1 (section 9.3): no string literal of the app says it either. Identifiers such as "my_passport" pass.
    func testNoPassportInSwiftStrings() throws {
        try requireSources()
        var found: [String] = []
        let dir = airTimeIosRoot.appendingPathComponent("FlyTrack")
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        var files = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            files += 1
            var scanner = SwiftLiteralScanner(try String(contentsOf: url, encoding: .utf8))
            for literal in scanner.run() where mentionsTheOldName(literal) {
                let isWording = literal.contains(" ") || literal.contains { $0.isUppercase }
                if isWording { found.append("\(url.lastPathComponent): \"\(literal)\"") }
            }
        }
        XCTAssertGreaterThan(files, 20)
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    func testTheLiteralScanner() {
        var scanner = SwiftLiteralScanner(#"""
        let a = String(localized: "Nothing flown in \(String(passport.year)) yet") // "Passport in a comment"
        let b = client.rpc("my_passport", params: p)
        let c = "Share my \(kind == .all ? "Passport card" : "year") now"
        """#)
        let literals = scanner.run()
        XCTAssertEqual(literals, ["Nothing flown in  yet", "my_passport", "Passport card", "year", "Share my  now"])
    }

    // W3: every plural of section 9.1 has its one and other forms.
    func testPluralsHaveOneAndOther() throws {
        try requireSources()
        let strings = try catalogStrings(airTimeCatalogs[0])
        let plurals = [
            "%lld long-haul": "%lld long-haul",
            "%lld flights": "%lld flight",
            "%lld older flights are in Pro": "%lld older flight is in Pro",
            "%lld flights have no arrival time and are left out.": "%lld flight has no arrival time and is left out.",
            "Add %lld past flights to Air Time": "Add %lld past flight to Air Time",
            "%lld flights added to your Air Time": "%lld flight added to your Air Time",
        ]
        for (key, one) in plurals {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], key)
            let english = (entry["localizations"] as? [String: Any])?["en"] as? [String: Any]
            let plural = (english?["variations"] as? [String: Any])?["plural"] as? [String: Any]
            let oneValue = ((plural?["one"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            let otherValue = ((plural?["other"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            XCTAssertEqual(oneValue, one, key)
            XCTAssertEqual(otherValue, key, key)
        }
    }

    // Section 9: the strings of the built steps are in the catalog under their English text, and the renamed keys are gone.
    func testTheAirTimeWordsAreInTheCatalog() throws {
        try requireSources()
        let strings = try catalogStrings(airTimeCatalogs[0])
        for key in [
            "Air Time", "Flight log", "Route map", "Delay report", "Year in the air",
            "Profile and settings", "Add your name", "Edit profile", "Manage flight sharing", "Share my Air Time", "No tracked flights yet",
            "Re-fetch your bookings above or use Search to add a flight.",
            "Your name", "People you connect with see this name.", "Use 40 characters or fewer", "Save", "Saved",
            "Couldn't save your name. Try again.", "Follow your family’s flights",
            "Connect with the person flying to see when they take off and land.", "Time in the air", "Route map and all stats",
            "Late flights arrived %@ late on average", "Every flight arrived on time",
            "No arrival times yet. Delays show up after flights you track have landed.", "Most-flown plane",
            "See your full Air Time",
            "The free plan covers your last 12 months. FlightNudge Pro adds every older flight to your map and numbers.",
            "See all", "Couldn't load your Air Time", "My Air Time on FlightNudge: %@ flights, %@ km.", "in the air",
            "Search flights, cities, airlines", "Date, newest first", "Date, oldest first", "Not known", "Plane registration",
            "No flights match", "Try a flight number, a city or an airline.", "Couldn't load more flights.",
            "added from your calendar", "Countries: %@", "Flying with FlightNudge since %@",
            "Map of your routes: %lld routes between %lld airports", "Showing your %lld most-flown routes",
            "Routes show up here after your first flight.", "of your flights arrived late",
            "%lld of %lld flights arrived 15 minutes or more after the planned time", "That is %lld%% of your time in the air",
            "That is less than %lld%% of your time in the air", "Airlines by time lost", "%lld of %lld flights late",
            "No delays to report", "Delays show up after flights you track have landed.", "No flights yet",
        ] {
            XCTAssertNotNil(strings[key], key)
        }
        for key in ["Passport", "Passport view", "Your passport", "Your Passport", "Share my passport", "Compare Passports"] {
            XCTAssertNil(strings[key], key)
        }
    }
}

final class AnnualReviewTests: XCTestCase {
    private let today = LocalDate(year: 2026, month: 12, day: 28)

    func testReviewRequiresMatchingNonemptyCompletedYear() throws {
        var data = try airTimeFixtureObject("air_time")
        data["scope"] = "year"
        data["year"] = 2025
        let legacy = parseAirTime(data, fallbackYear: 2026)
        XCTAssertNil(legacy.reviewYear(selection: .year(2025), today: today))
        data["completed_only"] = true
        var result = parseAirTime(data, fallbackYear: 2026)
        XCTAssertEqual(result.reviewYear(selection: .year(2025), today: today), 2025)
        XCTAssertNil(result.reviewYear(selection: .year(2026), today: today))
        result.base.proLimited = true
        XCTAssertNil(result.reviewYear(selection: .year(2025), today: today))
        result.base.proLimited = false
        result.base.scope = .all
        XCTAssertNil(result.reviewYear(selection: .year(2025), today: today))
        result.years = [2027, 2026, 2025]
        result.lockedYears = [2026]
        XCTAssertEqual(result.reviewYear(selection: .overview, today: today), 2025)
        result.base.flights = 0
        XCTAssertNil(result.reviewYear(selection: .overview, today: today))
    }

    func testReviewDimensionsAndAvailableHighlights() throws {
        var result = try airTimeFixture()
        XCTAssertEqual(ReviewFormat.story.pixelWidth, 1080)
        XCTAssertEqual(ReviewFormat.feed.pixelWidth, 1080)
        XCTAssertEqual(ReviewFormat.story.pixelHeight, 1920)
        XCTAssertEqual(ReviewFormat.feed.pixelHeight, 1350)
        XCTAssertEqual(result.reviewRoute, "BLR → DEL")
        XCTAssertEqual(result.reviewAirline, "IndiGo")
        XCTAssertEqual(result.reviewDelay, "29 / 49")
        result.delayed.known = 0
        result.base.topRoute = nil
        result.base.airlines = []
        XCTAssertNil(result.reviewDelay)
        XCTAssertNil(result.reviewRoute)
        XCTAssertNil(result.reviewAirline)
    }
}

final class TravelSequenceTests: XCTestCase {
    private let a = PastFlight(id: "a", src: .tracked, dep: "BLR", arr: "SIN", distanceKm: 3100)
    private let b = PastFlight(id: "b", src: .calendar, dep: "SIN", arr: "BLR", distanceKm: 3100)

    func testOrderedStoryAndMilestones() throws {
        let story = try XCTUnwrap(TravelSequence(flights: [b, a], routes: []))
        XCTAssertEqual(story.legs.map(\.dep), ["SIN", "BLR"])
        XCTAssertEqual(story.airports, 2)
        XCTAssertEqual(story.distance, 6200)
        XCTAssertTrue(story.hasCalendar)
        XCTAssertEqual(story.milestones.count, 2)
        XCTAssertEqual(story.frames, 168)
        XCTAssertEqual(story.scene(0)?.index, 0)
        XCTAssertEqual(story.scene(0.4)?.index, 1)
        XCTAssertNil(story.scene(1))
    }

    func testRejectInvalidSelectionsAndOmitPartialDistance() throws {
        XCTAssertNil(TravelSequence(flights: [], routes: []))
        XCTAssertNil(TravelSequence(flights: [a, a], routes: []))
        let rows = (0...6).map { n in var row = a; row.id = String(n); return row }
        XCTAssertNil(TravelSequence(flights: rows, routes: []))
        var missing = b
        missing.distanceKm = nil
        let story = try XCTUnwrap(TravelSequence(flights: [a, missing], routes: []))
        XCTAssertNil(story.distance)
        XCTAssertEqual(story.milestones, ["2 flights reached"])
        XCTAssertEqual(TravelSequence(flights: [a], routes: [])?.frames, 120)
    }

    func testAnnualUsesServerTotalsAndRejectsPartialYears() throws {
        var data = try airTimeFixtureObject("air_time")
        data["scope"] = "year"
        data["year"] = 2025
        data["completed_only"] = true
        var result = parseAirTime(data, fallbackYear: 2026)
        let today = LocalDate(year: 2025, month: 9, day: 1)
        result.base.flights = 56
        let story = try XCTUnwrap(TravelSequence(annual: result, selection: .year(2025), today: today))
        XCTAssertTrue(story.yearToDate)
        XCTAssertEqual(story.flights, 56)
        XCTAssertEqual(story.airports, 0, "Fixture only includes a partial list of airports")
        XCTAssertTrue(story.milestones.contains("50 flights reached"))
        XCTAssertNil(TravelSequence(annual: result, selection: .overview, today: today))
        result.base.proLimited = true
        XCTAssertNil(TravelSequence(annual: result, selection: .year(2025), today: today))
    }
}
