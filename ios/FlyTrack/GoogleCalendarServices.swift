import FlyTrackCore
import Foundation

/// Google Calendar's token from the shared Google sign-in, only while it is the account the user connected.
@MainActor
final class GoogleCalendarAuth: GmailTokenProviding {
    private let store: CalendarPickupStoring
    init(store: CalendarPickupStoring) { self.store = store }

    /// Google's sign-in with the calendar permission. The address on success; nil with `cancelled` when the user
    /// closed it or left the permission unticked.
    func connect() async -> (email: String?, cancelled: Bool) {
        switch await GoogleSession.shared.signIn(adding: googleCalendarScope).answer {
        case .user(_, _, let email?, let scopes) where scopes.contains(googleCalendarScope): return (email, false)
        case .user, .cancelled: return (nil, true)
        case .refused: return (nil, false)
        }
    }

    func silentToken() async -> GmailTokenResult {
        switch await GoogleSession.shared.restore() {
        case .refused(let result): return result
        case .cancelled: return .needsUser
        case .user(let token, _, let email, let scopes):
            guard scopes.contains(googleCalendarScope) else { return .needsUser }
            return GmailAccount.silentResult(.granted(token), restoredEmail: email, storedEmail: store.load().googleEmail)
        }
    }

    /// ponytail: GoogleSignIn refreshes only a token near its end, so a rejected one can come back and the retry
    /// fails too. That reads as "Reconnect", as for Gmail.
    func refresh() async -> GmailTokenResult { await silentToken() }
}

extension GoogleCalendarReader {
    /// The live reader. The reader can reuse a snapshot in memory. No reply is logged or written to disk.
    static func live(store: CalendarPickupStoring, auth: GoogleCalendarAuth, clock: FlyClock) -> GoogleCalendarReader {
        let session = URLSession(configuration: .ephemeral)
        return GoogleCalendarReader(store: store, tokens: auth, clock: clock, isEnabled: AppConfig.isGoogleCalendarEnabled) { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }
}
