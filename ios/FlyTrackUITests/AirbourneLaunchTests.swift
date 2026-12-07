import XCTest

@MainActor
final class AirbourneLaunchTests: XCTestCase {
    func testColdLaunchBackgroundReturnAndSecondColdLaunch() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        assertFlightsTabIsReachable(in: app)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        assertFlightsTabIsReachable(in: app)

        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launch()
        assertFlightsTabIsReachable(in: app)
    }

    private func assertFlightsTabIsReachable(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), file: file, line: line)
        let skip = app.buttons["Skip"]
        if skip.exists && skip.isHittable { skip.tap() }
        let flights = app.buttons["My flights"].firstMatch
        XCTAssertTrue(flights.waitForExistence(timeout: 20), "The flights tab never appeared", file: file, line: line)
        XCTAssertTrue(flights.isHittable, "The flight screen is visible but cannot be used", file: file, line: line)
    }
}
