import Foundation
import XCTest
@testable import FlyTrackCore

final class SharedFlightTests: XCTestCase {
    func testOnlyOurFragmentLinks() throws {
        let token = String(repeating: "a", count: 41) + "_-"
        for path in ["f", "share"] {
            let link = try XCTUnwrap(URL(string: "https://flightnudge.com/\(path)/#\(token)"))
            XCTAssertEqual(SharedFlightLink(link)?.token, token)
        }
        for raw in ["http://flightnudge.com/f/#", "https://flightnudge.com.invalid/f/#",
                    "https://flightnudge.com/invite/#", "https://evil@flightnudge.com/f/#",
                    "https://flightnudge.com/f/?t=", "https://flightnudge.com/f/#bad%20"] {
            let link = try XCTUnwrap(URL(string: raw + token))
            XCTAssertNil(SharedFlightLink(link)?.token)
        }
    }

    func testExpiryCalculatedFromServerAndIncludesNetworkDelay() throws {
        func envelope(_ end: String) -> Data {
            Data("""
            {"server_time":"2026-12-28T12:00:00Z","expires_at":"\(end)",
             "flight":{"carrier":"QA","number":"123","date":"2026-12-28","dep":{"iata":"DEL"},"arr":{"iata":"BLR"}}}
            """.utf8)
        }
        let data = envelope("2026-12-28T12:00:30Z")
        let flight = try XCTUnwrap(LinkedFlight(data: data, requestedAt: .now))
        XCTAssertEqual(flight.flight.arrIata, "BLR")
        XCTAssertNil(LinkedFlight(data: data, requestedAt: .now.advanced(by: .seconds(-31))))
        for end in ["", "2026-12-28T12:00:00Z", "2026-12-29T12:00:01Z"] {
            XCTAssertNil(LinkedFlight(data: envelope(end), requestedAt: .now))
        }
        let fixture = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "friends_flights", withExtension: "json", subdirectory: "Fixtures")))
        XCTAssertEqual(parseFriendsFlights(fixture, requestedAt: .now.advanced(by: .seconds(-86401))), [])
    }
}
