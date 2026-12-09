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

    private func checkAccountOrFlights(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), file: file, line: line)
        let phone = app.buttons["Continue with phone number"]
        let family = app.buttons["Family flights"].firstMatch
        let skip = app.buttons["Skip the introduction"]
        if skip.waitForExistence(timeout: 3), skip.isHittable { skip.tap() }
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 2), allow.isHittable { allow.tap() }
        if phone.waitForExistence(timeout: 5) {
            XCTAssertTrue(app.buttons["Continue with Apple"].exists, file: file, line: line)
            XCTAssertTrue(app.buttons["Continue with Google"].exists, file: file, line: line)
            if app.staticTexts["Account sign-in is unavailable in this build."].exists {
                XCTAssertFalse(phone.isEnabled, file: file, line: line)
                return
            }
            XCTAssertTrue(phone.isHittable && phone.isEnabled, file: file, line: line)
            phone.tap()
            XCTAssertTrue(app.navigationBars["Phone sign-in"].waitForExistence(timeout: 8), file: file, line: line)
            app.buttons["Close"].tap()
            XCTAssertTrue(phone.waitForExistence(timeout: 8), file: file, line: line)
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
