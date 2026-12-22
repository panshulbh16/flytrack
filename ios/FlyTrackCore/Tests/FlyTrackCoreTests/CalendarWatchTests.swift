import FlyTrackCore
import XCTest

final class CalendarWatchTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func lease(_ seconds: Int, expected: String = "abc") -> CalendarWatch? {
        let response = #"{"id":"abc","resourceId":"xyz","expiration":"\#((1800000000 + seconds) * 1000)"}"#
        return CalendarWatch(response: Data(response.utf8), expected: expected, deviceHash: "dev", now: now)
    }

    func testRejectsExpiredMismatchedAndExcessiveLifetime() {
        XCTAssertNil(lease(-1))
        XCTAssertNil(lease(900000))
        XCTAssertNil(lease(60, expected: "another"))
        XCTAssertEqual(lease(86400)?.valid(at: now, margin: 86400), false)
        XCTAssertEqual(lease(86401)?.valid(at: now, margin: 86400), true)
    }

    func testWakeRequiresMatchingActiveConsent() {
        var state = CalendarPickupState()
        state.automaticTracking = true
        state.automaticOwner = "user"
        state.googleEmail = "synthetic@example.com"
        state.googleWatch = lease(60)
        XCTAssertTrue(state.acceptsWatch("abc", user: "user", now: now))
        XCTAssertFalse(state.acceptsWatch("abc", user: "other", now: now))
        XCTAssertFalse(state.acceptsWatch("abc", user: nil, now: now))
        XCTAssertFalse(state.acceptsWatch("stale", user: "user", now: now))
        XCTAssertFalse(state.acceptsWatch("abc", user: "user", now: now.addingTimeInterval(60)))
        XCTAssertNil(state.withoutGoogle().googleWatch)
        state.googleNeedsReconnect = true
        XCTAssertFalse(state.acceptsWatch("abc", user: "user", now: now))
        state.googleNeedsReconnect = false
        state.automaticTracking = false
        XCTAssertFalse(state.acceptsWatch("abc", user: "user", now: now))
    }
}

final class ImportRefreshPlanTests: XCTestCase {
    func testEachSourceCanBeDisabledIndependently() {
        XCTAssertNil(ImportRefreshPlan.delay(calendar: false, gmail: false))
        XCTAssertEqual(ImportRefreshPlan.delay(calendar: true, gmail: false), 1800)
        XCTAssertEqual(ImportRefreshPlan.delay(calendar: false, gmail: true), 3600)
        XCTAssertEqual(ImportRefreshPlan.delay(calendar: true, gmail: true), 1800)
    }

    func testLegacySettingsAndMissingOwnerCannotEnableBackgroundImport() {
        var state = CalendarPickupState()
        state.autoPickup = true
        XCTAssertFalse(ImportRefreshPlan.calendarEnabled(state))
        state.automaticTracking = true
        XCTAssertFalse(ImportRefreshPlan.calendarEnabled(state))
        state.automaticOwner = "test"
        XCTAssertTrue(ImportRefreshPlan.calendarEnabled(state))
        state.autoPickup = false
        XCTAssertFalse(ImportRefreshPlan.calendarEnabled(state))
        state.autoPickup = true
        state.automaticTracking = false
        XCTAssertFalse(ImportRefreshPlan.calendarEnabled(state))
    }
}
