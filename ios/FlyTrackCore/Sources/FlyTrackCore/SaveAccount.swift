import Foundation

// "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.2 and A.3.3): link Sign in with Apple or Google to the guest
// this phone is using, or, when that identity already belongs to another FlightNudge account, sign in to it and offer
// to bring the guest's flights over. The server does the moving (`merge-guest`); the guest proves it owns its data by
// minting a single-use merge ticket with its own session before the phone switches users.

/// The identity providers an account can be saved with.
public enum LinkProvider: String, Sendable, Equatable, CaseIterable {
    case apple, google
}

/// What the provider's sign-in sheet handed back.
public struct ProviderCredential: Sendable, Equatable {
    public var provider: LinkProvider
    public var idToken: String
    /// Apple: the raw nonce whose SHA-256 went into the request. Google: nil.
    public var nonce: String?
    /// Apple only: sent to `apple-token` after a successful link or sign-in so the server can revoke it on deletion.
    public var authorizationCode: String?
    /// Google only, optional: passed to Supabase with the ID token.
    public var accessToken: String?

    public init(provider: LinkProvider, idToken: String, nonce: String?, authorizationCode: String?, accessToken: String? = nil) {
        self.provider = provider
        self.idToken = idToken
        self.nonce = nonce
        self.authorizationCode = authorizationCode
        self.accessToken = accessToken
    }
}

/// A merge ticket minted by the guest (`begin_guest_merge`). Kept on the phone in a store the user-data wipe does not
/// clear, so a crash between the switch and the merge loses nothing.
public struct PendingMerge: Codable, Sendable, Equatable {
    public var ticket: String
    public var expiresAt: Date
    /// The guest's tracked flights (archived included), for "Flights from this phone: 3".
    public var flights: Int
    /// False: the guest has nothing worth asking about, so the merge runs silently.
    public var hasData: Bool

    public init(ticket: String, expiresAt: Date, flights: Int, hasData: Bool) {
        self.ticket = ticket
        self.expiresAt = expiresAt
        self.flights = flights
        self.hasData = hasData
    }
}

public enum BeginMergeAnswer: Sendable, Equatable {
    /// Ticket minted.
    case ticket(PendingMerge)
    case offline
    /// The server says the caller is not a guest.
    case notGuest
    case failed
}

public struct MergeSummary: Sendable, Equatable {
    public var flightsMoved: Int
    public var planUpgraded: Bool
    /// The guest had store purchases: refresh the account after the server merges purchases.
    public var restorePurchases: Bool
    public var forwardingAddressChanged: Bool
    public var calendarLinkChanged: Bool

    public init(
        flightsMoved: Int = 0, planUpgraded: Bool = false, restorePurchases: Bool = false,
        forwardingAddressChanged: Bool = false, calendarLinkChanged: Bool = false
    ) {
        self.flightsMoved = flightsMoved
        self.planUpgraded = planUpgraded
        self.restorePurchases = restorePurchases
        self.forwardingAddressChanged = forwardingAddressChanged
        self.calendarLinkChanged = calendarLinkChanged
    }

    /// The forwarding address or the calendar link the user may have shared stopped working.
    public var addressChanged: Bool { forwardingAddressChanged || calendarLinkChanged }
}

public enum MergeAnswer: Sendable, Equatable {
    /// 200, also a replay of a finished merge.
    case merged(MergeSummary)
    /// The ticket can never work again (unknown, expired, used, same account, guest no longer a guest).
    case ticketGone
    /// Network trouble: the ticket stays.
    case offline
    /// Server trouble: the ticket stays and a retry is allowed.
    case failed
}

/// The server side of the merge. Implementations never throw.
@MainActor
public protocol AccountMergeGateway: AnyObject {
    /// RPC `begin_guest_merge`, as the CURRENT (guest) user.
    func beginGuestMerge() async -> BeginMergeAnswer
    /// Edge Function `merge-guest`, as the CURRENT (signed-in) user.
    func merge(ticket: String) async -> MergeAnswer
    /// Edge Function `apple-token`; errors swallowed.
    func storeAppleCode(_ code: String) async
}

/// Where the ticket waits. NOT cleared by the user-data wipe; sign-out and account deletion clear it explicitly.
@MainActor
public protocol PendingMergeStore: AnyObject {
    func load() -> PendingMerge?
    func save(_ merge: PendingMerge)
    func clear()
}

// MARK: - pure rules

/// A.2: an account is saved when it is signed in with Apple or Google.
public func isLinked(_ account: AccountKind) -> Bool {
    switch account {
    case .apple, .google: return true
    case .loading, .notConfigured, .signedOut, .anonymous: return false
    }
}

/// Guests cannot sign out: their flights stay only on this account (A.8).
public func signOutAllowed(_ account: AccountKind) -> Bool { isLinked(account) }

/// How long "Not now" on the save card lasts.
public let saveCardSnooze: TimeInterval = 14 * 24 * 3600

/// The "Save your account" card on My flights: a guest who tracked at least one flight and did not dismiss the card in
/// the last 14 days.
public func showsSaveCard(account: AccountKind, trackedCount: Int, dismissedAt: Date?, now: Date) -> Bool {
    guard case .anonymous = account, trackedCount >= 1 else { return false }
    guard let dismissedAt else { return true }
    return now.timeIntervalSince(dismissedAt) > saveCardSnooze
}

/// The Settings row "Bring over flights from this phone".
public func pendingMergeVisible(store merge: PendingMerge?, now: Date) -> Bool {
    guard let merge else { return false }
    return merge.expiresAt > now
}

/// The session decides "linked", not only `is_anonymous` (A.2): a session with an Apple or Google identity is linked
/// even if the server left `is_anonymous` true.
public func accountKind(_ session: SessionState, providers: Set<LinkProvider>) -> AccountKind {
    switch session {
    case .loading: return .loading
    case .notConfigured: return .notConfigured
    case .signedOut: return .signedOut
    case .signedIn(let userId, let isAnonymous, let email):
        if providers.contains(.apple) { return .apple(email: email) }
        if providers.contains(.google) { return .google(email: email) }
        // A non-anonymous user without a known provider (an email account made by support): treated as saved.
        return isAnonymous ? .anonymous(userId: userId) : .google(email: email)
    }
}

/// Provider names from `user.identities[].provider`; unknown ones are ignored.
public func linkProviders(_ names: [String]) -> Set<LinkProvider> {
    Set(names.compactMap { LinkProvider(rawValue: $0.lowercased()) })
}

/// Apple's private relay addresses mean nothing to the user: the account line says "Signed in with Apple" instead.
public func appleDisplayEmail(_ email: String?) -> String? {
    guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else { return nil }
    if email.lowercased().hasSuffix("@privaterelay.appleid.com") { return nil }
    return email
}

// MARK: - wire

/// `begin_guest_merge()` answers `{"ticket", "expires_at", "flights", "has_data", ...}`. Nil when it does not parse.
public func parseBeginMerge(_ data: Data) -> PendingMerge? {
    guard let object = JSON.object(from: data) else { return nil }
    guard let ticket = JSON.string(object["ticket"]), isMergeTicket(ticket) else { return nil }
    guard let expiresAt = parseMergeInstant(JSON.string(object["expires_at"])) else { return nil }
    let flights = JSON.int(object["flights"]) ?? 0
    let hasData = JSON.bool(object["has_data"]) ?? (flights > 0)
    return PendingMerge(ticket: ticket, expiresAt: expiresAt, flights: max(0, flights), hasData: hasData)
}

/// Postgres writes `timestamptz` in jsonb with microseconds ("2026-12-10T21:08:48.123456+00:00"). Not every
/// ISO-8601 parser takes more than three fraction digits, so the fraction is cut to milliseconds when needed.
func parseMergeInstant(_ text: String?) -> Date? {
    if let date = parseInstant(text) { return date }
    guard let text else { return nil }
    let shortened = text.replacingOccurrences(
        of: #"(\.[0-9]{3})[0-9]+"#, with: "$1", options: .regularExpression
    )
    if let date = parseInstant(shortened) { return date }
    let whole = text.replacingOccurrences(of: #"\.[0-9]+"#, with: "", options: .regularExpression)
    return parseInstant(whole)
}

/// 43 base64url characters (A.6).
public func isMergeTicket(_ text: String) -> Bool {
    guard text.count == 43 else { return false }
    return text.unicodeScalars.allSatisfy { scalar in
        switch scalar {
        case "A"..."Z", "a"..."z", "0"..."9", "-", "_": return true
        default: return false
        }
    }
}

/// The `merge-guest` answer. `status` nil = no HTTP answer (offline). `data` is the body.
public func mergeAnswer(status: Int?, data: Data?) -> MergeAnswer {
    guard let status else { return .offline }
    let object = data.flatMap { JSON.object(from: $0) }
    if (200...299).contains(status) {
        let result = object?["result"] as? [String: Any] ?? [:]
        return .merged(MergeSummary(
            flightsMoved: JSON.int(result["flights_moved"]) ?? 0,
            planUpgraded: JSON.bool(result["plan_upgraded"]) ?? false,
            restorePurchases: JSON.bool(result["restore_purchases"]) ?? false,
            forwardingAddressChanged: JSON.bool(result["forwarding_address_changed"]) ?? false,
            calendarLinkChanged: JSON.bool(result["calendar_link_changed"]) ?? false
        ))
    }
    let code = JSON.string(object?["error"])
    switch (status, code) {
    // Only the function's own codes: a bare 404 from the gateway (function not deployed yet) must keep the ticket.
    case (404, .some("ticket_not_found")), (409, .some("same_account")), (409, .some("guest_not_anonymous")):
        return .ticketGone
    // A ticket the server cannot even read will never work: forget it instead of retrying forever.
    case (400, .some("bad_input")): return .ticketGone
    default: return .failed
    }
}

// MARK: - the state machine

public enum SaveAccountPhase: Sendable, Equatable {
    case idle
    /// The provider's sheet is open.
    case authorizing(LinkProvider)
    /// Linking the identity to this guest.
    case linking(LinkProvider)
    /// The identity belongs to another account: minting the merge ticket as the guest.
    case preparingSwitch
    /// Signing in to that account.
    case switching
    /// Signed in to the saved account; the guest has flights to bring over.
    case offerMerge(PendingMerge)
    case merging(silent: Bool)
}

public enum SaveAccountMessage: Sendable, Equatable {
    case saved, noCredential, notConfigured, offline, failed, identityInUse, mergeLater
    case merged(MergeSummary)
    case mergeGone, mergeFailed
}

public struct SaveAccountState: Sendable, Equatable {
    public var phase: SaveAccountPhase
    public var message: SaveAccountMessage?
    /// The ticket waiting in the store (for the Settings row; check `pendingMergeVisible`).
    public var pendingMerge: PendingMerge?

    public init(phase: SaveAccountPhase = .idle, message: SaveAccountMessage? = nil, pendingMerge: PendingMerge? = nil) {
        self.phase = phase
        self.message = message
        self.pendingMerge = pendingMerge
    }

    /// Buttons are disabled and a progress line shows.
    public var isBusy: Bool {
        switch phase {
        case .idle, .offerMerge: return false
        case .authorizing, .linking, .preparingSwitch, .switching, .merging: return true
        }
    }

    /// The merge is running and the user asked for it ("Bringing your flights over…").
    public var isMergingVisibly: Bool { phase == .merging(silent: false) }

    /// The merge offer replaces the sheet's content.
    public var offer: PendingMerge? {
        if case .offerMerge(let merge) = phase { return merge }
        return nil
    }
}

/// The save / switch / merge flow of A.3.3. Every event not in the table is ignored (a second tap while busy does
/// nothing).
@MainActor
public final class SaveAccountModel {
    public private(set) var state: SaveAccountState
    public var onChange: ((SaveAccountState) -> Void)?
    /// After a merge (silent or not): refresh the account's data and, when `restorePurchases`, sync the store.
    public var afterMerge: (@MainActor (MergeSummary) async -> Void)?
    /// After the phone switched to the saved account (before any merge): refresh what the new user sees.
    public var afterSwitch: (@MainActor () async -> Void)?

    private let auth: AuthRepository
    private let merges: AccountMergeGateway
    private let store: PendingMergeStore
    private let clock: FlyClock

    public init(auth: AuthRepository, merges: AccountMergeGateway, store: PendingMergeStore, clock: FlyClock) {
        self.auth = auth
        self.merges = merges
        self.store = store
        self.clock = clock
        state = SaveAccountState(pendingMerge: store.load())
    }

    /// "Continue with Apple / Google". False when busy: the caller must not open the provider's sheet.
    @discardableResult
    public func begin(_ provider: LinkProvider) -> Bool {
        guard state.phase == .idle else { return false }
        state.message = nil
        state.phase = .authorizing(provider)
        publish()
        return true
    }

    /// The user closed the provider's sheet.
    public func cancelled() {
        guard case .authorizing = state.phase else { return }
        state.phase = .idle
        publish()
    }

    /// The provider's sheet failed. `missing`: no account or no token came back.
    public func credentialFailed(missing: Bool) {
        guard case .authorizing = state.phase else { return }
        state.phase = .idle
        state.message = missing ? .noCredential : .failed
        publish()
    }

    /// The login screen with no guest session underneath (a fresh install, or after sign-out: the app no longer
    /// starts anonymous users): signs in as the identity's owner. Nothing local belongs to anyone, so nothing is
    /// merged; an Apple sign-in's authorization code is still stored for revocation on deletion. The caller has
    /// refreshed the stored session first, so an expired guest never gets here. `.failed(nil)` while another flow
    /// is running.
    @discardableResult
    public func signInWithoutGuest(_ credential: ProviderCredential) async -> AuthResult {
        guard state.phase == .idle else { return .failed(nil) }
        state.message = nil
        state.phase = .switching
        publish()
        let result = await auth.signIn(credential)
        if result == .success { await storeAppleCode(credential) }
        finish(nil)
        return result
    }

    /// The provider handed back a credential: link it to this guest, or switch to its account and offer the merge.
    public func credential(_ credential: ProviderCredential) async {
        guard case .authorizing(let provider) = state.phase, provider == credential.provider else { return }
        state.phase = .linking(provider)
        publish()
        let linked = await auth.link(credential)
        switch linked {
        case .success:
            finish(.saved)
            await storeAppleCode(credential)
        case .identityInUse:
            await prepareSwitch(credential)
        case .offline:
            finish(.offline)
        case .notConfigured:
            finish(.notConfigured)
        case .failed:
            finish(.failed)
        }
    }

    /// Sign-in to an EXISTING account through a step the caller runs itself (phone: verifying the SMS code), with the
    /// same merge as `credential(_:)` after `.identityInUse`: while this phone is still the guest the merge ticket is
    /// minted, then `signIn` runs (it switches users and wipes the local user data), then the guest's flights are
    /// offered (or merged silently when it had none).
    ///
    /// Without a guest to merge (no session, a non-anonymous session, or `begin_guest_merge` answering `notGuest`)
    /// `signIn` simply runs. When the ticket cannot be minted (offline, server trouble) `signIn` does NOT run, exactly
    /// like the Apple / Google switch: the user stays the guest, nothing is lost, `state.message` says why and the
    /// answer is false. False with no message: another flow is running (the phase is not idle).
    ///
    /// An error thrown by `signIn` (wrong code, cancelled, offline) is rethrown after the minted ticket was dropped and
    /// the phase went back to idle with no message of its own, so the caller shows the step's own error.
    ///
    /// A guest whose access token has expired reads as signed out, so the session is refreshed first (as
    /// `AccountLogin.submit` does before the Apple / Google flow): otherwise `signIn` would wipe the guest with no
    /// ticket. When that refresh is offline `signIn` does not run either (`.offline`, false).
    @discardableResult
    public func switchToExistingAccount(signIn: @MainActor () async throws -> Void) async throws -> Bool {
        guard state.phase == .idle else { return false }
        state.message = nil
        // Busy from here: a second flow cannot start while the session is read.
        state.phase = .preparingSwitch
        publish()
        var session = await auth.session()
        switch session {
        case .signedOut, .loading:
            let refreshed = await auth.ensureSignedIn()
            session = await auth.session()
            if refreshed == .offline, session == .signedOut || session == .loading {
                // A stored session that could not be refreshed may still be the guest: never sign in over it.
                finish(.offline)
                return false
            }
        case .notConfigured, .signedIn:
            break
        }
        guard case .signedIn(_, true, _) = session else {
            try await plainSignIn(signIn)
            return true
        }
        // Minted while this phone is still the guest: the guest's own session is the ownership proof.
        let pending: PendingMerge
        switch await merges.beginGuestMerge() {
        case .ticket(let minted):
            pending = minted
        case .notGuest:
            try await plainSignIn(signIn)
            return true
        case .offline:
            finish(.offline)
            return false
        case .failed:
            finish(.failed)
            return false
        }
        store.save(pending)
        state.pendingMerge = pending
        state.phase = .switching
        publish()
        do {
            try await signIn()
        } catch {
            dropMintedTicket()
            finish(nil)
            throw error
        }
        await switched(to: pending, credential: nil)
        return true
    }

    /// "Bring them over".
    public func acceptMerge() async {
        guard case .offerMerge(let pending) = state.phase else { return }
        await merge(pending, silent: false)
    }

    /// "Not now" on the offer: the ticket waits for the Settings row.
    public func notNow() {
        guard case .offerMerge = state.phase else { return }
        finish(.mergeLater)
    }

    /// Settings → Account & plan → "Bring over flights from this phone".
    public func resumePendingMerge() async {
        guard state.phase == .idle else { return }
        guard let pending = store.load() else {
            state.pendingMerge = nil
            publish()
            return
        }
        guard pendingMergeVisible(store: pending, now: clock.now()) else {
            store.clear()
            state.message = .mergeGone
            state.pendingMerge = nil
            publish()
            return
        }
        state.message = nil
        await merge(pending, silent: false)
    }

    /// Sign-out and account deletion: a ticket for this phone's old guest means nothing to the next user.
    public func forgetPendingMerge() {
        store.clear()
        state.pendingMerge = nil
        publish()
    }

    /// Re-reads the store (Settings appears).
    public func reload() {
        state.pendingMerge = store.load()
        publish()
    }

    public func clearMessage() {
        guard state.message != nil else { return }
        state.message = nil
        publish()
    }

    // MARK: steps

    private func prepareSwitch(_ credential: ProviderCredential) async {
        state.phase = .preparingSwitch
        publish()
        // Minted while this phone is still the guest: the guest's own session is the ownership proof.
        switch await merges.beginGuestMerge() {
        case .ticket(let pending):
            store.save(pending)
            state.pendingMerge = pending
            await switchAccount(credential, pending: pending)
        case .notGuest:
            finish(.identityInUse)
        case .offline:
            finish(.offline)
        case .failed:
            finish(.failed)
        }
    }

    private func switchAccount(_ credential: ProviderCredential, pending: PendingMerge) async {
        state.phase = .switching
        publish()
        let result = await auth.signIn(credential)
        guard result == .success else {
            dropMintedTicket()
            switch result {
            case .offline: finish(.offline)
            case .notConfigured: finish(.notConfigured)
            default: finish(.failed)
            }
            return
        }
        await switched(to: pending, credential: credential)
    }

    /// Signed in to the saved account: refresh, then offer the guest's flights or merge them silently. `credential`:
    /// the Apple or Google sign-in whose code is stored for revocation (nil for a phone sign-in).
    private func switched(to pending: PendingMerge, credential: ProviderCredential?) async {
        await afterSwitch?()
        if pending.hasData {
            state.phase = .offerMerge(pending)
            publish()
            if let credential { await storeAppleCode(credential) }
        } else {
            if let credential { await storeAppleCode(credential) }
            await merge(pending, silent: true)
        }
    }

    /// The sign-in failed: still the guest. The minted ticket is harmless (it expires) but must not suggest a merge
    /// later.
    private func dropMintedTicket() {
        store.clear()
        state.pendingMerge = nil
    }

    /// `switchToExistingAccount` without a guest to merge: only the caller's sign-in step runs.
    private func plainSignIn(_ signIn: @MainActor () async throws -> Void) async throws {
        state.phase = .switching
        publish()
        do {
            try await signIn()
        } catch {
            finish(nil)
            throw error
        }
        finish(nil)
    }

    private func merge(_ pending: PendingMerge, silent: Bool) async {
        state.phase = .merging(silent: silent)
        publish()
        let answer = await merges.merge(ticket: pending.ticket)
        switch answer {
        case .merged(let summary):
            store.clear()
            state.pendingMerge = nil
            finish(silent ? nil : .merged(summary))
            await afterMerge?(summary)
        case .ticketGone:
            store.clear()
            state.pendingMerge = nil
            finish(silent ? nil : .mergeGone)
        case .offline, .failed:
            state.pendingMerge = store.load()
            finish(silent ? nil : .mergeFailed)
        }
    }

    private func storeAppleCode(_ credential: ProviderCredential) async {
        guard credential.provider == .apple, let code = credential.authorizationCode, !code.isEmpty else { return }
        await merges.storeAppleCode(code)
    }

    private func finish(_ message: SaveAccountMessage?) {
        state.phase = .idle
        if let message { state.message = message }
        publish()
    }

    private func publish() { onChange?(state) }
}
