import XCTest

@MainActor
final class FlightNudgeLaunchTests: XCTestCase {
    func testColdLaunchBackgroundReturnAndSecondColdLaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        checkAccountOrFlights(in: app)

        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 20))
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let state = app.state
            return state == .runningBackground || state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 15), .completed, "App did not enter background")
        app.activate()
        checkAccountOrFlights(in: app)

        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launch()
        checkAccountOrFlights(in: app)
    }

    // Direct delivery exercises the router and the sheet without a live backend or a real token.
    // The OS association itself must also be checked with signed builds on a device.
    func testInvalidSharedFlightOnColdAndWarmLaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.terminate()
        for path in ["f", "share"] {
            let url = try XCTUnwrap(URL(string: "https://flightnudge.com/\(path)/#invalid"))
            app.open(url)
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
            let screen = app.navigationBars["Shared flight"].firstMatch
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Flight unavailable"].firstMatch.waitForExistence(timeout: 5))
            screen.buttons["Done"].firstMatch.tap()
            XCTAssertTrue(screen.waitForNonExistence(timeout: 5))
        }
    }

    private func checkAccountOrFlights(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), file: file, line: line)
        // The login screen's mark is the Apple button: the phone button shows only while phone sign-in is on.
        let apple = app.buttons["Continue with Apple"]
        let phone = app.buttons["Continue with phone number"]
        let family = app.buttons["Family flights"].firstMatch
        let skip = app.buttons["Skip the introduction"]
        if skip.waitForExistence(timeout: 3), skip.isHittable { skip.tap() }
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 2), allow.isHittable { allow.tap() }
        if apple.waitForExistence(timeout: 5) {
            XCTAssertTrue(app.buttons["Continue with Google"].exists, file: file, line: line)
            if app.staticTexts["Account sign-in is unavailable in this build."].exists {
                XCTAssertFalse(apple.isEnabled, file: file, line: line)
                XCTAssertFalse(phone.exists, file: file, line: line)
                return
            }
            XCTAssertTrue(apple.isHittable && apple.isEnabled, file: file, line: line)
            // Offered only when the project's auth settings report phone sign-in on (it is off on live).
            if phone.waitForExistence(timeout: 6) {
                phone.tap()
                XCTAssertTrue(app.navigationBars["Phone sign-in"].waitForExistence(timeout: 8), file: file, line: line)
                app.buttons["Close"].tap()
                XCTAssertTrue(apple.waitForExistence(timeout: 8), file: file, line: line)
            }
            return
        }
        XCTAssertTrue(family.waitForExistence(timeout: 10), file: file, line: line)
        family.tap()
        XCTAssertTrue(app.navigationBars["Family flights"].waitForExistence(timeout: 8), file: file, line: line)
        let flights = app.buttons["My flights"].firstMatch
        flights.tap()
        XCTAssertTrue(flights.isSelected, file: file, line: line)
    }
}
