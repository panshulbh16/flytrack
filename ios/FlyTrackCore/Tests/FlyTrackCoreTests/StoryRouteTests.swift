import XCTest
@testable import FlyTrackCore

final class StoryRouteTests: XCTestCase {
    let flight = PastFlight(id: "t:1", src: .tracked, dep: "NAN", arr: "APW")
    let reverse = AirTimeRoute(dep: "APW", arr: "NAN", depPoint: GeoPoint(lat: -13.83, lon: -172),
                               arrPoint: GeoPoint(lat: -17.75, lon: 177.44), n: 1)

    func testDatelineAndDirection() throws {
        let route = try XCTUnwrap(StoryRoute(flight: flight, routes: [reverse]))
        XCTAssertEqual(route.position(0), reverse.arrPoint)
        XCTAssertEqual(route.position(1), reverse.depPoint)
        XCTAssertGreaterThan(abs(route.center.lon), 175)
        let camera = StoryCamera(center: route.center, turn: 0)
        XCTAssertEqual(camera.project(route.center).depth, 1, accuracy: 1e-8)
        XCTAssertLessThan(camera.project(route.start).x, camera.project(route.end).x)
        XCTAssertLessThan(camera.project(GeoPoint(lat: 15, lon: 0)).depth, 0)
    }

    func testMissingOrInvalidGeometry() {
        XCTAssertNil(StoryRoute(flight: flight, routes: []))
        var bad = reverse
        bad.depPoint.lat = .nan
        XCTAssertNil(StoryRoute(flight: flight, routes: [bad]))
        bad.depPoint = bad.arrPoint
        XCTAssertNil(StoryRoute(flight: flight, routes: [bad]))
    }

    func testReplayHoldsFinalFrame() {
        XCTAssertEqual(StoryRoute.timing(0).turn, 1)
        XCTAssertEqual(StoryRoute.timing(0).progress, 0)
        XCTAssertEqual(StoryRoute.timing(0.9).turn, 0)
        XCTAssertEqual(StoryRoute.timing(0.9).progress, 1)
    }
}
