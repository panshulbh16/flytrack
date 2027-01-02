import Foundation

// The Air Time steps after the MVP line (docs/AIR_TIME_SPEC.md 3.4, 4.5, 5.4 and 6; docs/LAUNCH_CORE_SPEC.md D):
// the Flight log's row density, the geometry and content of the Route map and Delay report share images, and the
// globe's centre. Pure; the drawing is in the app.

// MARK: - Flight log density (3.4)

/// How tall the Flight log's rows are.
public enum FlightLogDensity: String, Sendable, Equatable, CaseIterable {
    case comfortable
    case compact

    /// What the toggle switches to.
    public var toggled: FlightLogDensity { self == .comfortable ? .compact : .comfortable }
}

/// The key of the stored density (`@AppStorage`); values are the raw values of `FlightLogDensity`.
public let flightLogDensityKey = "flightLogDensity"

/// The density to draw. Comfortable for no stored value or an unknown one, and always at accessibility text sizes
/// (the compact layout is not offered there and the toggle is hidden).
public func effectiveDensity(stored: String?, largeText: Bool) -> FlightLogDensity {
    if largeText { return .comfortable }
    guard let stored, let density = FlightLogDensity(rawValue: stored) else { return .comfortable }
    return density
}

// MARK: - share images: the map (4.5)

/// Equirectangular projection onto a `width` × `height` rectangle that covers the whole world:
/// `x = (lon + 180) / 360 × width`, `y = (90 − lat) / 180 × height`.
public func projectEquirect(lat: Double, lon: Double, width: Double, height: Double) -> (x: Double, y: Double) {
    (x: (lon + 180) / 360 * width, y: (90 - lat) / 180 * height)
}

/// The frame of the route map share image: the full 360° of longitude, cropped to latitudes +75 … −58 (the
/// inhabited world without the polar caps).
public enum ShareMap {
    public static let north = 75.0
    public static let south = -58.0

    /// The frame's height for its width: 133° of latitude at the scale of 360° of longitude per width.
    public static func height(width: Double) -> Double {
        width * (north - south) / 360
    }

    /// A position inside the frame (origin top left). Points north of 75° or south of −58° fall outside it and are
    /// clipped by the drawing.
    public static func point(_ p: GeoPoint, width: Double) -> (x: Double, y: Double) {
        let worldHeight = width / 2
        let projected = projectEquirect(lat: p.lat, lon: p.lon, width: width, height: worldHeight)
        let top = projectEquirect(lat: north, lon: 0, width: width, height: worldHeight).y
        return (x: projected.x, y: projected.y - top)
    }
}

/// The stroke opacity of a route: 0.45 for a route flown once, up to 1 for five times or more (4.2).
public func routeOpacity(_ n: Int) -> Double {
    0.45 + 0.55 * Double(min(max(n, 1), 5)) / 5
}

/// Land outlines for the route map image: the rings (outer rings and holes alike) of every Polygon and MultiPolygon
/// in a GeoJSON file (a FeatureCollection, a GeometryCollection or one geometry). Rings with fewer than three
/// readable positions are left out; an unreadable file gives no rings, which only leaves the map without land.
public func parseLandRings(_ data: Data) -> [[GeoPoint]] {
    guard let root = JSON.object(from: data) else { return [] }

    func ring(_ value: Any?) -> [GeoPoint]? {
        guard let positions = value as? [Any] else { return nil }
        var points: [GeoPoint] = []
        for position in positions {
            guard let pair = position as? [Any], pair.count >= 2,
                  let lon = JSON.double(pair[0]), let lat = JSON.double(pair[1]) else { continue }
            points.append(GeoPoint(lat: lat, lon: lon))
        }
        return points.count >= 3 ? points : nil
    }

    var geometries: [[String: Any]] = []
    switch JSON.string(root["type"]) {
    case "FeatureCollection":
        for feature in root["features"] as? [Any] ?? [] {
            if let geometry = (feature as? [String: Any])?["geometry"] as? [String: Any] { geometries.append(geometry) }
        }
    case "GeometryCollection":
        for geometry in root["geometries"] as? [Any] ?? [] {
            if let geometry = geometry as? [String: Any] { geometries.append(geometry) }
        }
    default:
        geometries.append(root)
    }

    var rings: [[GeoPoint]] = []
    for geometry in geometries {
        guard let coordinates = geometry["coordinates"] as? [Any] else { continue }
        switch JSON.string(geometry["type"]) {
        case "Polygon":
            for item in coordinates {
                if let points = ring(item) { rings.append(points) }
            }
        case "MultiPolygon":
            for polygon in coordinates {
                for item in polygon as? [Any] ?? [] {
                    if let points = ring(item) { rings.append(points) }
                }
            }
        default:
            break
        }
    }
    return rings
}

// MARK: - share images: content (4.5, 5.4)

/// Up to this many flags on the route map image.
public let shareMaxFlags = 10
/// Up to this many airline rows on the delay report image.
public let shareMaxAirlines = 3

/// One airport dot of the route map image.
public struct ShareAirport: Hashable, Sendable {
    public var iata: String
    public var point: GeoPoint

    public init(iata: String, point: GeoPoint) {
        self.iata = iata
        self.point = point
    }
}

/// What the route map image draws besides its texts: the routes, one dot per airport and the flags.
public struct RouteMapShareContent: Hashable, Sendable {
    public var routes: [AirTimeRoute]
    /// Every airport of `routes`, once, in code order.
    public var airports: [ShareAirport]
    /// Flag emoji in the server's country order, each country once, at most `shareMaxFlags`.
    public var flags: [String]
    public var flights: Int
    public var distanceKm: Int
    public var airborneMinutes: Int
    public var airportCount: Int
    public var airlineCount: Int
    public var countryCount: Int
    /// For the optional "Flying with FlightNudge since March 2025" line.
    public var memberSince: LocalDate?
}

public func routeMapShareContent(_ airTime: AirTime) -> RouteMapShareContent {
    let points = airTime.routeAirports
    var seen: Set<String> = []
    var flags: [String] = []
    for code in airTime.base.countries {
        let upper = code.uppercased()
        guard flags.count < shareMaxFlags, !seen.contains(upper), let flag = flagEmoji(upper) else { continue }
        seen.insert(upper)
        flags.append(flag)
    }
    return RouteMapShareContent(
        routes: airTime.routes,
        airports: points.keys.sorted().compactMap { code in points[code].map { ShareAirport(iata: code, point: $0) } },
        flags: flags,
        flights: airTime.base.flights,
        distanceKm: airTime.base.distanceKm,
        airborneMinutes: airTime.base.airborneMinutes,
        airportCount: airTime.base.airports.count,
        airlineCount: airTime.base.airlines.count,
        countryCount: airTime.base.countries.count,
        memberSince: airTime.memberSince
    )
}

/// One airline row of the delay report image.
public struct DelayShareAirline: Hashable, Sendable {
    public var carrier: String
    /// The airline's name, or its code when the name is not known.
    public var name: String
    public var totalMin: Int
    /// The bar's share of the longest bar, 0...1.
    public var fraction: Double
}

/// What the delay report image shows, as numbers; the app formats them.
public struct DelayShareContent: Hashable, Sendable {
    /// Whole percent of flights that arrived late (0 when none is known).
    public var percent: Int
    /// Time lost, whole minutes.
    public var lostMin: Int
    /// Up to `shareMaxAirlines` rows in the server's order.
    public var airlines: [DelayShareAirline]
    /// The longest delay in minutes; nil when the server named none.
    public var worstMin: Int?
    /// "AI 174", or "SFO → DEL" when the flight has no number.
    public var worstFlight: String?
}

public func delayShareContent(_ airTime: AirTime) -> DelayShareContent {
    let delayed = airTime.delayed
    let longest = Double(airTime.airlineDelay.map(\.totalMin).max() ?? 0)
    let airlines = airTime.airlineDelay.prefix(shareMaxAirlines).map { airline in
        DelayShareAirline(
            carrier: airline.carrier,
            name: airlineDisplayName(name: airline.name, carrier: airline.carrier) ?? airline.carrier,
            totalMin: airline.totalMin,
            fraction: barFraction(Double(airline.totalMin), max: longest)
        )
    }
    var worstFlight: String?
    if let worst = delayed.worst {
        let flight = [worst.carrier, worst.number]
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: " ")
        worstFlight = flight.isEmpty ? "\(worst.dep) → \(worst.arr)" : flight
    }
    return DelayShareContent(
        percent: delayed.pct ?? 0,
        lostMin: delayed.totalMin,
        airlines: Array(airlines),
        worstMin: delayed.worst?.arrDelayMin,
        worstFlight: worstFlight
    )
}

// MARK: - globe (6.1)

/// Where the globe looks when nothing is known: latitude 20, longitude 0.
public let globeDefaultCentre = GeoPoint(lat: 20, lon: 0)

/// The globe's centre: the most visited airport (`airports[0]`, with the coordinates of the first route that has
/// it), else the default.
public func globeCentre(_ airTime: AirTime?) -> GeoPoint {
    guard let airTime, let top = airTime.base.airports.first else { return globeDefaultCentre }
    for route in airTime.routes {
        if route.dep == top.iata { return route.depPoint }
        if route.arr == top.iata { return route.arrPoint }
    }
    return globeDefaultCentre
}

/// Where the globe has to move when its answer changes: nil = leave the camera (and the person's own pan and zoom)
/// alone. It stays while a chip loads (no answer), for an answer without airports and when it is centred there already.
public func globeRecentre(_ airTime: AirTime?, shown: GeoPoint?) -> GeoPoint? {
    guard let airTime, !airTime.base.airports.isEmpty else { return nil }
    let centre = globeCentre(airTime)
    return centre == shown ? nil : centre
}

// MARK: - Air Time annual review

public enum ReviewFormat: Int, CaseIterable, Sendable {
    case story = 1920
    case feed = 1350
    public var pixelWidth: Int { 1080 }
    public var pixelHeight: Int { rawValue }
}

public extension AirTime {
    /// Do not label an overview, a partial answer or a previous chip's cached figures as a full year.
    func reviewYear(selection: AirTimeSelection, today: LocalDate) -> Int? {
        guard completedOnly, !isEmpty else { return nil }
        let available = years.filter { $0 >= 1950 && $0 <= today.year && !lockedYears.contains($0) }
        switch selection {
        case .overview: return available.max()
        case .year(let year):
            guard base.scope == .year, !base.proLimited, year == base.year, available.contains(year) else { return nil }
            return year
        }
    }

    /// The only highlights printed besides the route map and totals. No raw flight details, dates or IDs.
    var reviewAirline: String? {
        guard let airline = base.airlines.first, airline.count > 0 else { return nil }
        return airlineDisplayName(name: airline.name, carrier: airline.carrier)
    }

    var reviewRoute: String? {
        guard let route = base.topRoute, route.count > 0, route.dep.count == 3, route.arr.count == 3 else { return nil }
        return "\(route.dep) → \(route.arr)"
    }

    var reviewDelay: String? {
        guard delayed.known > 0, delayed.known <= base.flights, (0...delayed.known).contains(delayed.count) else { return nil }
        return "\(delayed.count) / \(delayed.known)"
    }
}

extension AirTime {
    /// Use only the selected passport. Missing collections don't imply a measured zero.
    public enum PreviewMetric: Sendable { case airports, countries, airlines }

    public var previewCounts: [(metric: PreviewMetric, count: Int)] {
        guard !isEmpty else { return [] }
        let counts: [(PreviewMetric, Int)] = [
            (.airports, base.airports.count), (.countries, base.countries.count), (.airlines, base.airlines.count)
        ]
        return counts.filter { $0.1 > 0 }
    }

    public var repeatedRoute: TopRoute? {
        guard !isEmpty, let route = base.topRoute, route.count > 1,
              route.dep.count == 3, route.arr.count == 3, route.dep != route.arr else { return nil }
        return route
    }
}

/// Frame a regional cluster on the inline map. Keep the hub for global and antimeridian routes.
public func inlineGlobeCentre(_ airTime: AirTime?) -> GeoPoint {
    let points = airTime?.routes.flatMap { [$0.depPoint, $0.arrPoint] } ?? []
    let lat = points.map(\.lat), lon = points.map(\.lon)
    guard let south = lat.min(), let north = lat.max(), let west = lon.min(), let east = lon.max(),
          north - south <= 45, east - west <= 60 else { return globeCentre(airTime) }
    return GeoPoint(lat: (south + north) / 2, lon: (west + east) / 2)
}
