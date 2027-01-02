import Foundation

/// A manual sequence uses tap order. A year samples popular routes, never the paginated log.
public struct TravelSequence: Identifiable, Sendable {
    public static let limit = 6
    public let id = UUID()
    public struct Leg: Sendable {
        public let dep: String
        public let arr: String
        public let route: StoryRoute?
        public let km: Int?
        public let date: LocalDate?
        public let frequency: Int?
        public var label: String { "\(dep) → \(arr)" }
    }
    public let legs: [Leg]
    public let year: Int?
    public let yearToDate: Bool
    public let flights: Int
    public let airports: Int
    public let distance: Int?
    public let hasCalendar: Bool
    public var recap: Bool { year != nil || legs.count > 1 }
    public var seconds: Int { recap ? 2 * legs.count + 3 : 5 }
    public var frames: Int { seconds * 24 }
    public var milestones: [String] {
        var results = [String]()
        if let n = [2, 5, 10, 25, 50, 100, 250, 500, 1000].last(where: { flights >= $0 }) {
            results.append("\(n) flights reached")
        }
        if let n = [3, 5, 10, 20, 50, 100].last(where: { airports >= $0 }) {
            results.append("\(n) airports reached")
        }
        if let km = distance, let n = [1000, 5000, 10000, 25000, 40075, 100000].last(where: { km >= $0 }) {
            results.append(n == 40075 ? "Earth’s circumference in distance" : "\(n.formatted()) km reached")
        }
        return results
    }

    public init?(flights rows: [PastFlight], routes: [AirTimeRoute]) {
        guard (1...Self.limit).contains(rows.count), Set(rows.map(\.id)).count == rows.count else { return nil }
        year = nil
        yearToDate = false
        flights = rows.count
        hasCalendar = rows.contains { $0.src == .calendar }
        legs = rows.map { row in
            Leg(dep: row.dep, arr: row.arr, route: StoryRoute(flight: row, routes: routes),
                km: row.distanceKm.flatMap { $0 > 0 ? $0 : nil }, date: rows.count == 1 ? row.date : nil, frequency: nil)
        }
        airports = Set(rows.flatMap { [$0.dep, $0.arr] }.filter { !$0.isEmpty }).count
        let known = legs.compactMap(\.km)
        distance = known.count == rows.count ? known.reduce(0, +) : nil
    }

    public init?(annual data: AirTime, selection: AirTimeSelection, today: LocalDate) {
        guard case .year = selection, let y = data.reviewYear(selection: selection, today: today) else { return nil }
        year = y
        yearToDate = y == today.year
        flights = data.base.flights
        // Each completed flight contributes two airport visits. Omit a truncated breakdown.
        let codes = Set(data.base.airports.map(\.iata).filter { !$0.isEmpty })
        let visits = data.base.airports.reduce(0) { $0 + $1.count }
        let coversRoutes = data.routes.allSatisfy { codes.contains($0.dep) && codes.contains($0.arr) }
        airports = visits == data.base.flights * 2 && coversRoutes ? codes.count : 0
        distance = data.base.distanceKm > 0 ? data.base.distanceKm : nil
        hasCalendar = (data.base.sources?.calendar ?? 0) > 0
        legs = data.routes.filter { $0.n > 0 }.sorted {
            if $0.n != $1.n { return $0.n > $1.n }
            return ($0.dep, $0.arr) < ($1.dep, $1.arr)
        }.prefix(Self.limit).map {
            Leg(dep: $0.dep, arr: $0.arr, route: StoryRoute(dep: $0.dep, arr: $0.arr, routes: [$0]),
                km: nil, date: nil, frequency: $0.n)
        }
    }

    /// The last three seconds and the exported still use the full summary.
    public func scene(_ time: Double) -> (index: Int, progress: Double)? {
        let t = min(1, max(0, time))
        if !recap { return (0, t) }
        let cursor = t * Double(seconds) / 2
        let index = Int(cursor)
        return index < legs.count ? (index, cursor - Double(index)) : nil
    }
}
