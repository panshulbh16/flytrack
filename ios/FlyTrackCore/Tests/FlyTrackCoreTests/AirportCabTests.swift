import XCTest
import FlyTrackCore

final class AirportCabTests: XCTestCase {
    func testShortAndLongDrives() {
        let departure = Date()
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 20 * 60), departure.addingTimeInterval(-4 * 3600))
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 105 * 60), departure.addingTimeInterval(-5 * 3600))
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
