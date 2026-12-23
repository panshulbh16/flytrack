import CryptoKit
import FlyTrackCore
import Foundation
import Supabase

/// Google authorization stays on the phone. The relay receives a verifier, never the Google grant.
@MainActor
final class CalendarWatchService {
    private let store: CalendarPickupStoring
    private let client: SupabaseClient?
    private let push: LivePush
    private let auth: GoogleCalendarAuth
    private let session = URLSession(configuration: .ephemeral)
    private var generation = 0
    private var retryAt = Date.distantPast

    init(store: CalendarPickupStoring, client: SupabaseClient?, push: LivePush, auth: GoogleCalendarAuth) {
        self.store = store
        self.client = client
        self.push = push
        self.auth = auth
    }

    private struct Registration: Encodable {
        let p_token, p_channel, p_resource, p_hash: String
        let p_expiry: Int64
    }

    private func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func post(_ path: String, bearer: String, fields: [String: String]) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/calendar/v3/" + path)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(fields)
        let (data, reply) = try await session.data(for: request)
        guard let http = reply as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func maintain() async {
        let state = store.load()
        guard AppConfig.isGoogleCalendarEnabled, let client, let base = AppConfig.supabaseURL,
              let owner = state.automaticOwner, let email = state.googleEmail,
              state.automaticTracking == true, state.autoPickup, state.googleNeedsReconnect != true,
              Date() >= retryAt else { return }
        let version = generation
        func active() -> Bool {
            let current = store.load()
            return generation == version && current.automaticTracking == true && current.googleEmail == email
                && current.automaticOwner == owner && owner == client.auth.currentSession?.user.id.uuidString.lowercased()
                && !Task.isCancelled
        }
        guard active(), let device = await push.currentToken(), active() else { return }
        let fingerprint = hash(device)
        if let old = state.googleWatch, old.deviceHash == fingerprint, old.valid(at: Date(), margin: 86400) { return }
        retryAt = Date().addingTimeInterval(900)
        guard case .granted(let bearer) = await auth.silentToken(), active() else { return }
        let channel = UUID().uuidString.lowercased()
        let secret = hash(UUID().uuidString + UUID().uuidString)
        let address = base.appendingPathComponent("functions/v1/calendar-change").absoluteString
        let fields = ["id": channel, "type": "web_hook", "address": address, "token": secret,
                      "expiration": String(Int64(Date().addingTimeInterval(7 * 86400).timeIntervalSince1970 * 1000))]
        guard let data = try? await post("calendars/primary/events/watch", bearer: bearer, fields: fields),
              let lease = CalendarWatch(response: data, expected: channel, deviceHash: fingerprint, now: Date()),
              let expiry = Int64(lease.expiration) else { return }
        let params = Registration(p_token: device, p_channel: channel, p_resource: lease.resourceId,
                                  p_hash: hash(secret), p_expiry: expiry)
        do {
            guard active() else { throw CancellationError() }
            let accepted: Bool = try await client.rpc("calendar_watch_register", params: params).execute().value
            guard accepted, active() else { throw CancellationError() }
            var updated = store.load()
            updated.googleWatch = lease
            store.save(updated)
            if let old = state.googleWatch { await stop(old, bearer: bearer) }
        } catch {
            await stop(lease, bearer: bearer)
        }
    }

    func invalidate() {
        generation += 1
        retryAt = .distantPast
        var state = store.load()
        guard let lease = state.googleWatch else { return }
        state.googleWatch = nil
        store.save(state)
        Task {
            let token = await auth.silentToken()
            if case .granted(let bearer) = token { await stop(lease, bearer: bearer) }
            else { await remove(lease) }
        }
    }

    private func remove(_ lease: CalendarWatch) async {
        _ = try? await client?.rpc("calendar_watch_stop", params: ["p_channel": lease.id]).execute()
    }

    private func stop(_ lease: CalendarWatch, bearer: String) async {
        await remove(lease)
        _ = try? await post("channels/stop", bearer: bearer, fields: ["id": lease.id, "resourceId": lease.resourceId])
    }
}
