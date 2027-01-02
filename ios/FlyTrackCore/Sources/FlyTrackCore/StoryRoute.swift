import Foundation

/// Airport-to-airport illustration, never a recorded aircraft track.
public struct StoryRoute: Sendable {
    public let start: GeoPoint
    public let end: GeoPoint
    public let center: GeoPoint

    public init?(flight: PastFlight, routes: [AirTimeRoute]) {
        self.init(dep: flight.dep, arr: flight.arr, routes: routes)
    }

    public init?(dep: String, arr: String, routes: [AirTimeRoute]) {
        func point(_ code: String) -> GeoPoint? {
            for route in routes {
                let p: GeoPoint
                if route.dep == code { p = route.depPoint }
                else if route.arr == code { p = route.arrPoint }
                else { continue }
                if (-90...90).contains(p.lat), (-180...180).contains(p.lon) { return p }
            }
            return nil
        }
        guard !dep.isEmpty, !arr.isEmpty, dep != arr,
              let a = point(dep), let b = point(arr),
              (0.00001...(.pi - 0.00001)).contains(GreatCircle.angle(a, b)) else { return nil }
        start = a
        end = b
        center = GreatCircle.interpolate(a, b, fraction: 0.5)
    }

    public func position(_ fraction: Double) -> GeoPoint {
        GreatCircle.interpolate(start, end, fraction: fraction)
    }

    public static func timing(_ time: Double) -> (turn: Double, progress: Double) {
        func ease(_ t: Double) -> Double {
            let x = max(0, min(1, t))
            return x * x * (3 - 2 * x)
        }
        return (1 - ease(time / 0.6), ease((time - 0.14) / 0.72))
    }
}

/// Orthographic camera. Negative depth is on the hidden hemisphere.
public struct StoryCamera: Sendable {
    private let longitude, north, equator: Double

    public init(center: GeoPoint, turn: Double) {
        longitude = (center.lon - 45 * turn) * .pi / 180
        north = sin(center.lat * .pi / 180)
        equator = cos(center.lat * .pi / 180)
    }

    public func project(_ p: GeoPoint) -> (x: Double, y: Double, depth: Double) {
        let latitude = p.lat * .pi / 180
        let delta = p.lon * .pi / 180 - longitude
        let front = cos(latitude) * cos(delta)
        return (cos(latitude) * sin(delta), north * front - equator * sin(latitude),
                equator * front + north * sin(latitude))
    }
}
