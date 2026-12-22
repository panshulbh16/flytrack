import Foundation

/// Local routing metadata only. Channel secrets are never persisted.
public struct CalendarWatch: Codable, Sendable, Hashable {
    public let id: String
    public let resourceId: String
    public let expiration: String
    public let deviceHash: String

    public init?(response: Data, expected: String, deviceHash: String, now: Date) {
        struct Reply: Decodable { let id, resourceId, expiration: String }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response),
              reply.id == expected, !reply.resourceId.isEmpty, reply.resourceId.count <= 512,
              let milliseconds = Int64(reply.expiration),
              milliseconds > Int64(now.timeIntervalSince1970 * 1000),
              milliseconds <= Int64(now.addingTimeInterval(8 * 86400).timeIntervalSince1970 * 1000) else { return nil }
        id = expected
        resourceId = reply.resourceId
        expiration = reply.expiration
        self.deviceHash = deviceHash
    }

    public func valid(at now: Date, margin: TimeInterval = 0) -> Bool {
        guard let ms = Int64(expiration) else { return false }
        return Double(ms) / 1000 > now.timeIntervalSince1970 + margin
    }
}

extension CalendarPickupState {
    public func acceptsWatch(_ id: String, user: String?, now: Date) -> Bool {
        guard let user, automaticOwner == user, autoPickup, automaticTracking == true,
              googleEmail != nil, googleNeedsReconnect != true, let watch = googleWatch else { return false }
        return watch.id == id && watch.valid(at: now)
    }
}
