import XCTest

@MainActor
final class AirbourneLaunchTests: XCTestCase {
    func testColdLaunchBackgroundReturnAndSecondColdLaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // On a clean install the tour covers the tab bar, then iOS requests notification access.
        let skip = app.buttons["Skip the introduction"]
        if skip.waitForExistence(timeout: 15), skip.isHittable {
            skip.tap()
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 10), allow.isHittable { allow.tap() }
        openFlightFinderAndGoBack(in: app)

        // Opening a second app guarantees the system switches foreground apps.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 20))
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let state = app.state
            return state == .runningBackground || state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 15), .completed, "App did not enter background")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        openFlightFinderAndGoBack(in: app)

        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launch()
        openFlightFinderAndGoBack(in: app)
    }

    private func openFlightFinderAndGoBack(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), file: file, line: line)
        let findFlights = app.buttons["Find my flights"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: findFlights)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, "Cannot reach Find my flights. \(app.debugDescription)", file: file, line: line)
        findFlights.tap()
        let finder = app.navigationBars["From your calendar"]
        XCTAssertTrue(finder.waitForExistence(timeout: 10), "The flight finder did not open", file: file, line: line)
        let toolbarBack = app.buttons["BackButton"].firstMatch
        let back = toolbarBack.exists ? toolbarBack : finder.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 10), "The flight finder did not open. \(app.debugDescription)", file: file, line: line)
        back.tap()
        XCTAssertTrue(app.navigationBars["My flights"].waitForExistence(timeout: 10), "Could not return to flights", file: file, line: line)
    }
}
