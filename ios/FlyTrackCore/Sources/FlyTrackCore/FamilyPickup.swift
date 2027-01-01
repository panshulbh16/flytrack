import Foundation

/// One local opt-in belongs to the account doing the driving and the specific shared flight.
public struct FamilyPickupKey: Codable, Hashable, Sendable {
    public let owner: String
    public let friend: String
    public let flight: String

    public init(owner: String, friend: String, flight: String) {
        self.owner = owner.lowercased()
        self.friend = friend.lowercased()
        self.flight = flight.lowercased()
    }

    public var identifier: String { "family-pickup.\(owner).\(friend).\(flight)" }
}

public struct FamilyPickupPlan: Codable, Equatable, Sendable {
    public static let baggageTime: TimeInterval = 30 * 60
    public let airport: String
    public let drive: TimeInterval
    public private(set) var reminderAt: Date
    public let pickupAt: Date
    public var accessUntil: Date?
    public var leaveAt: Date { pickupAt.addingTimeInterval(-drive) }

    public init?(flight: Flight, drive: TimeInterval, now: Date) {
        guard flight.status != .cancelled, flight.status != .diverted,
              !flight.arrIata.isEmpty, let arrival = flight.bestArrival,
              drive.isFinite, drive > 0 else { return nil }
        let pickup = arrival.addingTimeInterval(Self.baggageTime)
        guard pickup > now else { return nil }
        self.airport = flight.arrIata
        self.drive = drive
        self.pickupAt = pickup
        self.reminderAt = pickup.addingTimeInterval(-drive)
    }

    /// A drive estimate for one airport must never be reused for a different airport.
    public func refreshed(with flight: Flight?, now: Date) -> Self? {
        guard let flight, flight.arrIata == airport, var updated = Self(flight: flight, drive: drive, now: now) else { return nil }
        if reminderAt <= now { updated.reminderAt = reminderAt }
        return updated
    }
}

/// A search lets the driver confirm the public pickup point, including at airports with several arrivals levels.
public func familyPickupMapsURL(flight: Flight) -> URL? {
    guard flight.status != .cancelled, flight.status != .diverted, !flight.arrIata.isEmpty else { return nil }
    let airport = flight.arrAirport
    let terminal = cabTerminalCode(flight.arrTerminal).map { "Terminal \($0)" }
    let query = [airport?.name, flight.arrIata, terminal, "Arrivals passenger pickup"].compactMap { $0 }.joined(separator: " ")
    var url = URLComponents(string: "https://maps.apple.com/")
    var items = [URLQueryItem(name: "q", value: query)]
    if let airport, (-90...90).contains(airport.lat), (-180...180).contains(airport.lon),
       airport.lat != 0 || airport.lon != 0 {
        items.append(URLQueryItem(name: "sll", value: "\(airport.lat),\(airport.lon)"))
    }
    url?.queryItems = items
    return url?.url
}
