import Foundation
import XCTest
@testable import FlyTrackCore

final class FamilyPickupTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var flight: Flight {
        Flight(id: "flight", carrierIata: "XX", flightNumber: "42", flightDate: LocalDate.parse("2027-01-15")!,
               depIata: "DEL", arrIata: "BLR", depTerminal: "1", schedArr: now.addingTimeInterval(5400),
               arrTerminal: "2", arrAirport: Airport(iata: "BLR", name: "Test Airport", city: nil, tz: "Asia/Kolkata", lat: 13.2, lon: 77.7))
    }

    func testLeaveTimeIncludesBaggageAndDrive() throws {
        let plan = try XCTUnwrap(FamilyPickupPlan(flight: flight, drive: 2700, now: now))
        XCTAssertEqual(plan.pickupAt, now.addingTimeInterval(7200))
        XCTAssertEqual(plan.leaveAt, now.addingTimeInterval(4500))
    }

    func testDelayedAndActualArrivalsMoveSamePlan() throws {
        var updated = flight
        let plan = try XCTUnwrap(FamilyPickupPlan(flight: flight, drive: 2700, now: now))
        updated.estArr = now.addingTimeInterval(9000)
        XCTAssertEqual(plan.refreshed(with: updated, now: now)?.leaveAt, now.addingTimeInterval(8100))
        updated.status = .landed
        updated.actArr = now.addingTimeInterval(-60)
        XCTAssertEqual(plan.refreshed(with: updated, now: now)?.leaveAt, now.addingTimeInterval(-960))
    }

    func testCancelledDivertedExpiredOrUnsharedCancels() throws {
        let plan = try XCTUnwrap(FamilyPickupPlan(flight: flight, drive: 1800, now: now))
        var updated = flight
        for status in [FlightStatus.cancelled, .diverted] {
            updated.status = status
            XCTAssertNil(plan.refreshed(with: updated, now: now))
        }
        XCTAssertNil(plan.refreshed(with: nil, now: now))
        XCTAssertNil(plan.refreshed(with: flight, now: plan.pickupAt))
        updated = flight
        updated.arrIata = "HYD"
        XCTAssertNil(plan.refreshed(with: updated, now: now))
    }

    func testChangesAfterLeaveAlertNeverArmASecondReminder() throws {
        var delayed = flight
        let initial = try XCTUnwrap(FamilyPickupPlan(flight: flight, drive: 5400, now: now))
        let afterAlert = initial.reminderAt.addingTimeInterval(5)
        delayed.estArr = now.addingTimeInterval(12_000)
        let revised = try XCTUnwrap(initial.refreshed(with: delayed, now: afterAlert))
        XCTAssertGreaterThan(revised.leaveAt, afterAlert)
        delayed.estArr = now.addingTimeInterval(14_000)
        XCTAssertEqual(revised.refreshed(with: delayed, now: afterAlert)?.reminderAt, initial.reminderAt)
    }

    func testRequiresArrivalAndUsableDrive() {
        for drive in [Double.nan, .infinity, 0, -90] {
            XCTAssertNil(FamilyPickupPlan(flight: flight, drive: drive, now: now))
        }
        var missing = flight
        missing.schedArr = nil
        XCTAssertNil(FamilyPickupPlan(flight: missing, drive: 600, now: now))
    }

    func testMapsOffersOnlyArrivalsAndNeverGuessesTerminal() throws {
        func query(_ f: Flight) throws -> String {
            let url = try XCTUnwrap(familyPickupMapsURL(flight: f))
            return try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value)
        }
        XCTAssertEqual(try query(flight), "Test Airport BLR Terminal 2 Arrivals passenger pickup")
        var updated = flight
        updated.arrTerminal = nil
        XCTAssertEqual(try query(updated), "Test Airport BLR Arrivals passenger pickup")
        updated.status = .diverted
        XCTAssertNil(familyPickupMapsURL(flight: updated))
    }

    func testOnlyMatchingNearbyArrivalsPinQualifiesForDirections() throws {
        let airport = try XCTUnwrap(flight.arrAirport)
        let nearby = GeoPoint(lat: airport.lat, lon: airport.lon)
        for label in ["BLR Terminal 2 Arrivals", "T2 Passenger Pick-up", "Arrivals T2"] {
            XCTAssertTrue(matchesFamilyPickup(name: label, point: nearby, airport: airport, terminal: "2"), label)
        }
        for label in ["T2", "T2 Departures", "T12 Arrivals", "Terminal 2 Drop Off", "T2 Arrivals Hotel"] {
            XCTAssertFalse(matchesFamilyPickup(name: label, point: nearby, airport: airport, terminal: "2"), label)
        }
        XCTAssertFalse(matchesFamilyPickup(name: "T2 Arrivals", point: GeoPoint(lat: 10, lon: 78), airport: airport, terminal: "2"))
    }

    func testReminderIdentitySurvivesRefreshAndSeparatesFamiliesAndAccounts() {
        let key = FamilyPickupKey(owner: "A", friend: "B", flight: "X")
        XCTAssertEqual(key.identifier, FamilyPickupKey(owner: "a", friend: "b", flight: "x").identifier)
        XCTAssertNotEqual(key.identifier, FamilyPickupKey(owner: "a", friend: "c", flight: "x").identifier)
        XCTAssertNotEqual(key.identifier, FamilyPickupKey(owner: "b", friend: "a", flight: "x").identifier)
    }
}
