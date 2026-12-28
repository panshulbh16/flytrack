import Foundation

/// A bearer link is only handled on our two public HTTPS paths. Never turn a token
/// into a route argument, cache key, tracker ID or analytics label.
public struct SharedFlightLink: Identifiable, Sendable {
    public let id = UUID()
    public let token: String?

    public init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "flightnudge.com",
              parts.user == nil, parts.password == nil, parts.port == nil,
              ["/f/", "/share/"].contains(parts.percentEncodedPath) else { return nil }
        let value = parts.percentEncodedFragment ?? ""
        token = parts.query == nil && (22...128).contains(value.utf8.count)
            && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || $0 == 45 || $0 == 95 } ? value : nil
    }
}

/// Measure from the start of the request, so a slow response or a phone with the
/// wrong wall clock cannot buy extra time. ContinuousClock advances through sleep.
public struct SharedFlightAccess: Hashable, Sendable {
    public let deadline: ContinuousClock.Instant
    public var remaining: TimeInterval {
        let parts = ContinuousClock.now.duration(to: deadline).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    init?(row: [String: Any], requestedAt: ContinuousClock.Instant) {
        guard let server = parseInstant(JSON.string(row["server_time"])),
              let end = parseInstant(JSON.string(row["expires_at"])) else { return nil }
        let seconds = end.timeIntervalSince(server)
        guard seconds > 0, seconds <= 86400 else { return nil }
        deadline = requestedAt.advanced(by: .milliseconds(Int64((seconds * 1000).rounded(.down))))
        guard deadline > .now else { return nil }
    }
}

public struct LinkedFlight: Sendable {
    public let flight: Flight
    public let access: SharedFlightAccess

    public init?(data: Data, requestedAt: ContinuousClock.Instant) {
        guard let row = JSON.object(from: data),
              let access = SharedFlightAccess(row: row, requestedAt: requestedAt),
              let object = JSON.object(row["flight"]),
              let flight = publicFlight(object, id: "shared") else { return nil }
        self.flight = flight
        self.access = access
    }
}
