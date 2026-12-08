import XCTest
import FlyTrackCore

final class FlightJourneyTests: XCTestCase {
    private func leg(_ id: String, _ from: String, _ to: String, _ start: Double, _ end: Double) -> TrackedFlightDetails {
        let flight = Flight(id: id, carrierIata: "AI", flightNumber: id,
                            flightDate: LocalDate(year: 2026, month: 12, day: 12),
                            depIata: from, arrIata: to, schedDep: Date(timeIntervalSince1970: start),
                            schedArr: Date(timeIntervalSince1970: end))
        return TrackedFlightDetails(tracking: TrackedFlight(id: id, userId: "owner", flightId: id), flight: flight)
    }

    func testJourneyFromMiddleLegSurvivesInboundDelay() {
        var a = leg("1", "BLR", "DEL", 100, 200)
        a.flight.estArr = Date(timeIntervalSince1970: 400)
        let b = leg("2", "DEL", "DOH", 300, 500)
        let c = leg("3", "DOH", "LHR", 600, 800)
        XCTAssertEqual(flightJourney(containing: "2", tracked: [c, a, b]).map(\.id), ["1", "2", "3"])
    }

    func testAmbiguousReturnAndLongStopAreExcluded() {
        let a = leg("1", "BLR", "DEL", 100, 200)
        let b = leg("2", "DEL", "DOH", 300, 400)
        let c = leg("3", "DEL", "BOM", 350, 450)
        XCTAssertTrue(flightJourney(containing: "2", tracked: [a,b,c]).isEmpty)
        XCTAssertTrue(flightJourney(containing: "1", tracked: [a,leg("4","DEL","BLR",300,400)]).isEmpty)
        XCTAssertTrue(flightJourney(containing: "1", tracked: [a,leg("5","DEL","DOH",90_000,95_000)]).isEmpty)
    }
}
