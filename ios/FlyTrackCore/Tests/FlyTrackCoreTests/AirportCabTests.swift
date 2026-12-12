import XCTest
import FlyTrackCore

final class AirportCabTests: XCTestCase {
    // 10:00Z = 15:30 IST, off-peak; 02:00Z = 07:30 IST, peak.
    private let offPeak = ISO8601DateFormatter().date(from: "2030-12-12T10:00:00Z")!
    private let peak = ISO8601DateFormatter().date(from: "2030-12-12T02:00:00Z")!

    func testLeaveTimeIsBufferPlusDriveBeforeDeparture() {
        // Domestic 120 min at the airport + 30 min drive.
        XCTAssertEqual(airportCabLeaveTime(departure: offPeak, driveSeconds: 30 * 60, international: false, depTz: "Asia/Kolkata"),
                       offPeak.addingTimeInterval(-150 * 60))
        // A part minute of driving counts as a whole one.
        XCTAssertEqual(airportCabLeaveTime(departure: offPeak, driveSeconds: 30 * 60 + 1, international: false, depTz: "Asia/Kolkata"),
                       offPeak.addingTimeInterval(-151 * 60))
    }

    func testInternationalAndPeakNeedMoreTime() {
        XCTAssertEqual(airportCabLeaveTime(departure: offPeak, driveSeconds: 30 * 60, international: true, depTz: "Asia/Kolkata"),
                       offPeak.addingTimeInterval(-210 * 60))
        XCTAssertEqual(airportCabLeaveTime(departure: peak, driveSeconds: 30 * 60, international: false, depTz: "Asia/Kolkata"),
                       peak.addingTimeInterval(-170 * 60))
    }

    func testDelayMovesTheLeaveTimeByTheSameAmount() {
        let before = airportCabLeaveTime(departure: offPeak, driveSeconds: 40 * 60, international: false, depTz: "Asia/Kolkata")
        let after = airportCabLeaveTime(departure: offPeak.addingTimeInterval(45 * 60), driveSeconds: 40 * 60, international: false, depTz: "Asia/Kolkata")
        XCTAssertEqual(after.timeIntervalSince(before), 45 * 60)
    }

    private let blr = Airport(iata: "BLR", name: "Bengaluru Airport", city: "Bengaluru", tz: "Asia/Kolkata", lat: 13.2, lon: 77.7)
    private let curb = GeoPoint(lat: 13.201, lon: 77.704)

    func testDropoffRequiresMatchingDepartureTerminal() {
        for name in ["BLR Terminal 2 Departures", "Bengaluru Airport - Departures T2"] {
            XCTAssertTrue(matchesCabDropoff(name: name, point: curb, airport: blr, terminal: " Terminal 2 "))
        }
        for name in ["T1 Departures", "T20 Departures", "T2 Arrivals", "T2 Departures Cafe", "T2", "DEL T2 Departures"] {
            XCTAssertFalse(matchesCabDropoff(name: name, point: curb, airport: blr, terminal: "T2"))
        }
        XCTAssertFalse(matchesCabDropoff(name: "T2 Departures", point: GeoPoint(lat: 28, lon: 77), airport: blr, terminal: "2"))
    }

    func testMissingOrAmbiguousTerminalRequiresManualSelection() {
        for value in [nil, "", "TBD", "T1/T2", "Terminal 2 or 3"] as [String?] {
            XCTAssertNil(cabTerminalCode(value))
        }
    }

    func testUberUsesTerminalCoordinatesAndLabel() throws {
        let url = try XCTUnwrap(terminalUberURL(airport: blr, terminal: "T2", point: curb))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "dropoff[latitude]" }?.value, String(curb.lat))
        XCTAssertEqual(items.first { $0.name == "dropoff[longitude]" }?.value, String(curb.lon))
        XCTAssertEqual(items.first { $0.name == "dropoff[nickname]" }?.value, "BLR Terminal 2 Departures")
    }

    func testUberDestination() throws {
        let airport = Airport(iata: "BLR", name: "Bengaluru Airport", city: nil, tz: "Asia/Kolkata", lat: 13.2, lon: 77.7)
        let url = try XCTUnwrap(airportUberURL(airport))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(url.host, "m.uber.com")
        XCTAssertEqual(items?.first { $0.name == "pickup" }?.value, "my_location")
        XCTAssertEqual(items?.first { $0.name == "dropoff[latitude]" }?.value, "13.2")
        XCTAssertEqual(items?.first { $0.name == "dropoff[longitude]" }?.value, "77.7")
    }
}
