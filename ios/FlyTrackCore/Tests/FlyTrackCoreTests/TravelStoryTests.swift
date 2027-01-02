import XCTest
@testable import FlyTrackCore

final class TravelStoryTests: XCTestCase {
    func testDateRequiresOptInAndIdentifiersDoNotAffectCard() {
        let date = LocalDate(year: 2026, month: 12, day: 24)
        var row = PastFlight(id: "t:1", src: .tracked, date: date, dep: "BLR", arr: "SIN", distanceKm: 3170)
        let fields = TravelStoryFields(flight: row, caption: "  My\n trip ")
        XCTAssertNil(fields.date)
        XCTAssertEqual(fields.caption, "My trip")
        XCTAssertEqual(fields.distanceKm, 3170)
        XCTAssertEqual(TravelStoryFields(flight: row, caption: "", showDate: true).date, date)
        row.aircraftReg = "private"
        row.flightId = "another"
        row.date = nil
        XCTAssertEqual(fields, TravelStoryFields(flight: row, caption: "My trip"))
    }

    func testCalendarRowDoesNotInventMissingFacts() {
        let row = PastFlight(id: "l:2", src: .calendar, dep: "SFO", arr: "LHR", distanceKm: -1)
        let fields = TravelStoryFields(flight: row, caption: String(repeating: "🌍", count: 81), showDate: true)
        XCTAssertNil(fields.date)
        XCTAssertNil(fields.distanceKm)
        XCTAssertEqual(fields.caption.count, 80)
        XCTAssertEqual(fields.dep, "SFO")
        XCTAssertEqual(fields.arr, "LHR")
    }
}
