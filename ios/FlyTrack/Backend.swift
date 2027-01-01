import FlyTrackCore
import Foundation
import Supabase
import SwiftData

/// supabase-swift 2.55.7. The client is nil when the xcconfig keys are blank, and every command
/// then returns `.notConfigured` instead of touching the network.
@MainActor
final class SupabaseStack {
    let client: SupabaseClient?
    let context: ModelContext

    init(context: ModelContext) {
        self.context = context
        if let url = AppConfig.supabaseURL, let key = AppConfig.anonKey {
            client = SupabaseClient(supabaseURL: url, supabaseKey: key)
        } else {
            client = nil
        }
    }
}

@MainActor
final class LiveAuthRepository: AuthRepository {
    private let stack: SupabaseStack
    /// Set by AppShell: Gmail revoke and state for the old FlightNudge user. Runs before the cache wipe, so the
    /// Gmail account is forgotten before its rows go and a running scan writes nothing back.
    var onUserDataWiped: (@MainActor () async -> Void)?
    init(stack: SupabaseStack) { self.stack = stack }

    private func wipeUserData() async {
        await onUserDataWiped?()
        LocalCache.wipeUserData(in: stack.context)
    }

    func session() async -> SessionState {
        guard let client = stack.client else { return .notConfigured }
        guard let session = client.auth.currentSession, !session.isExpired else { return .signedOut }
        return .signedIn(
            userId: session.user.id.uuidString.lowercased(),
            isAnonymous: session.user.isAnonymous,
            email: session.user.email
        )
    }

    func ensureSignedIn() async -> AuthResult {
        guard let client = stack.client else { return .notConfigured }
        guard client.auth.currentSession != nil else { return .failed("Sign in to continue.") }
        do {
            let session = try await client.auth.session
            return session.user.isAnonymous ? .failed("Sign in to continue.") : .success
        } catch is URLError {
            return .offline
        } catch {
            // supabase-swift clears a dead session (revoked, refresh token used up). A refresh that failed for any
            // other reason (5xx, 429) keeps the stored session, which may still be the guest: report it as offline so
            // the sign-in callers refuse to sign in over it (that would wipe the guest's flights with no merge).
            return client.auth.currentSession == nil ? .failed(error.localizedDescription) : .offline
        }
    }

    /// docs/ACCOUNTS_RELEASE_SPEC.md A.3.1: links the identity to the current user (same user id). Never wipes.
    func link(_ credential: ProviderCredential) async -> AuthResult {
        await idToken(credential, link: true)
    }

    /// Signs in as the owner of the identity: another user's data follows, so the local user data is wiped.
    func signIn(_ credential: ProviderCredential) async -> AuthResult {
        let result = await idToken(credential, link: false)
        if result.isSuccess { await wipeUserData() }
        return result
    }

    func linkedProviders() async -> Set<LinkProvider> {
        guard let client = stack.client else { return [] }
        return linkProviders(client.auth.currentSession?.user.identities?.map(\.provider) ?? [])
    }

    struct PhoneChallenge {
        let number: String
        let guestID: UUID?
    }

    enum PhoneError: LocalizedError {
        case unavailable, numberInUse, invalidCode, rateLimited, offline, sendFailed, verificationFailed

        var errorDescription: String? {
            switch self {
            case .unavailable: "Phone sign-in is unavailable. Continue with Apple or Google."
            case .numberInUse: "This number belongs to an existing FlightNudge account."
            case .invalidCode: "That code is incorrect or expired. Try again or request a new one."
            case .rateLimited: "Too many attempts. Wait a minute before trying again."
            case .offline: "Check your internet connection and try again."
            case .sendFailed: "We couldn’t send a code. Check your number and try again."
            case .verificationFailed: "We couldn’t verify your number. Please try again."
            }
        }

        init(_ error: Error, verifying: Bool) {
            if error is URLError { self = .offline; return }
            guard let authError = error as? AuthError, case .api(_, let code, _, let response) = authError else {
                self = verifying ? .verificationFailed : .sendFailed
                return
            }
            switch code {
            case .phoneProviderDisabled, .providerDisabled: self = .unavailable
            case .phoneExists, .userAlreadyExists, .identityAlreadyExists: self = .numberInUse
            case .otpExpired: self = .invalidCode
            default:
                if response.statusCode == 429 { self = .rateLimited }
                else if verifying && response.statusCode == 403 { self = .invalidCode }
                else { self = verifying ? .verificationFailed : .sendFailed }
            }
        }
    }

    // This is the project's public settings endpoint. A network failure leaves availability
    // unknown so a subsequent user-initiated send can still succeed.
    func phoneProviderEnabled() async -> Bool? {
        guard let url = AppConfig.supabaseURL, let key = AppConfig.anonKey else { return false }
        var request = URLRequest(url: url.appendingPathComponent("auth/v1/settings"))
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.timeoutInterval = 5
        struct Settings: Decodable {
            struct External: Decodable { let phone: Bool }
            let external: External
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: data).external.phone
    }

    func sendPhoneCode(to number: String, useExistingAccount: Bool) async throws -> PhoneChallenge {
        guard let client = stack.client else { throw PhoneError.unavailable }
        let user = client.auth.currentSession?.user
        let guestID = user?.isAnonymous == true && !useExistingAccount ? user?.id : nil
        do {
            if guestID != nil {
                _ = try await client.auth.update(user: UserAttributes(phone: number))
            } else {
                try await client.auth.signInWithOTP(phone: number, shouldCreateUser: !useExistingAccount)
            }
            return PhoneChallenge(number: number, guestID: guestID)
        } catch { throw PhoneError(error, verifying: false) }
    }

    func verifyPhoneCode(_ code: String, for challenge: PhoneChallenge) async throws {
        guard let client = stack.client else { throw PhoneError.unavailable }
        if let guestID = challenge.guestID, guestID != client.auth.currentSession?.user.id {
            throw PhoneError.verificationFailed
        }
        let result: AuthResponse
        do {
            result = try await client.auth.verifyOTP(phone: challenge.number, token: code,
                                                     type: challenge.guestID == nil ? .sms : .phoneChange)
        } catch { throw PhoneError(error, verifying: true) }
        guard let session = result.session, !session.user.isAnonymous else { throw PhoneError.verificationFailed }
        if session.user.id != challenge.guestID { await wipeUserData() }
    }

    func signOut() async -> AuthResult {
        guard let client = stack.client else { return .notConfigured }
        var failure: AuthResult?
        do {
            try await client.auth.signOut()
            await wipeUserData()
            return .success
        } catch is URLError {
            failure = .offline
        } catch {
            failure = .failed(error.localizedDescription)
        }
        // supabase-swift 2.55.7 removes the local session BEFORE it calls the server, so an offline or failed server
        // call still takes the phone off the account. Then the old account's cached flights must go too, or the next
        // guest would show (and sync) them.
        if let failure, client.auth.currentSession != nil { return failure }
        await wipeUserData()
        return await ensureSignedIn()
    }

    /// Account deletion (docs/LAUNCH_CORE_SPEC.md B.5): asks the server whether the stored session can still be
    /// renewed. True = the account still exists; false = the server refuses the session (the user is gone); nil =
    /// cannot tell right now (offline, server trouble). Never creates a user.
    func sessionStillValid() async -> Bool? {
        guard let client = stack.client else { return nil }
        // No session on this phone at all: there is nothing left that could be an account.
        guard client.auth.currentSession != nil else { return false }
        do {
            _ = try await client.auth.refreshSession()
            return true
        } catch is URLError {
            return nil
        } catch let error as AuthError {
            // A deleted user's refresh token is gone, so the server answers `refresh_token_not_found`. supabase-swift
            // 2.55.7 then drops the stored session itself and throws `.sessionMissing` (not `.api`): that is the
            // clearest "gone" there is.
            if case .sessionMissing = error { return false }
            // Only a clear refusal of the session counts as "gone". A busy or broken server does not.
            if case .api(_, _, _, let response) = error {
                let status = response.statusCode
                return (400...499).contains(status) && status != 408 && status != 429 ? false : nil
            }
            return nil
        } catch {
            return nil
        }
    }

    /// The server has deleted this account. Drops the stored session, wipes all locally cached user data exactly as
    /// `signOut()` does, and starts a fresh guest session. The wipe always happens; the result only says whether the
    /// new guest session could be started (`ensureSignedIn()` starts it later otherwise).
    func resetAfterAccountDeletion() async -> AuthResult {
        guard let client = stack.client else { return .notConfigured }
        // The local session is removed before the SDK tells the server, and the server's refusal of a deleted
        // user's token is not an error for it; any other failure here must not stop the wipe.
        try? await client.auth.signOut(scope: .local)
        await wipeUserData()
        return .success
    }

    private func idToken(_ credential: ProviderCredential, link: Bool) async -> AuthResult {
        guard let client = stack.client else { return .notConfigured }
        let credentials: OpenIDConnectCredentials
        switch credential.provider {
        case .apple: credentials = OpenIDConnectCredentials(provider: .apple, idToken: credential.idToken, nonce: credential.nonce)
        case .google: credentials = OpenIDConnectCredentials(provider: .google, idToken: credential.idToken,
                                                             accessToken: credential.accessToken, nonce: credential.nonce)
        }
        do {
            let owner: UUID?
            if link {
                owner = client.auth.currentSession?.user.id
                _ = try await client.auth.linkIdentityWithIdToken(credentials: credentials)
            } else {
                owner = try await client.auth.signInWithIdToken(credentials: credentials).user.id
            }
            // Only interactive Google grants initialize a public name. A failed
            // profile request must never undo a successful authentication.
            if credential.provider == .google, let owner, client.auth.currentSession?.user.id == owner {
                _ = try? await client.rpc("initialize_google_display_name",
                    params: ["p_expected_user": owner.uuidString]).execute()
            }
            return .success
        } catch let error as AuthError {
            if case .api(_, let code, _, _) = error {
                if code == .identityAlreadyExists { return .identityInUse }
                // Manual linking is switched off in the Supabase dashboard: saving is not set up on the server.
                if code == .manualLinkingDisabled { return .notConfigured }
            }
            return .failed(error.localizedDescription)
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

@MainActor
final class LiveFlightRepository: FlightRepository, TrackedKeysProviding {
    /// Internal (not private) for the P3 route / past search in P3Services.swift.
    let stack: SupabaseStack
    init(stack: SupabaseStack) { self.stack = stack }

    /// Runs after the cached flights changed (refresh, sync push, track, untrack, archive). P3: the widget snapshot
    /// in the App Group is rewritten here (docs/P3_CONTRACTS.md A4).
    var calendarUser: String? { stack.client?.auth.currentSession?.user.id.uuidString.lowercased() }
    var onCacheChanged: (@MainActor () async -> Void)?

    @TaskLocal static var firstManualToken: UUID?
    let firstAlerts = FirstSaveAlerts()
    var reconciliation = FlightReconciliation()
    var onProofChange: (() -> Void)?
    func invalidateProof() {
        reconciliation.reset()
        onProofChange?()
    }

    func trackedFlights() async -> [TrackedFlightDetails] {
        LocalCache.trackingRows(in: stack.context).compactMap { tracking in
            guard !tracking.isArchived, let flight = LocalCache.flight(id: tracking.flightId, in: stack.context) else { return nil }
            return TrackedFlightDetails(tracking: tracking, flight: flight)
        }.sorted { ($0.flight.bestDeparture ?? .distantFuture) < ($1.flight.bestDeparture ?? .distantFuture) }
    }

    func trackedFlight(flightId: String) async -> TrackedFlightDetails? {
        guard let tracking = LocalCache.trackingRows(in: stack.context).first(where: { $0.flightId == flightId }),
              let flight = LocalCache.flight(id: flightId, in: stack.context) else { return nil }
        return TrackedFlightDetails(tracking: tracking, flight: flight)
    }

    func flight(id: String) async -> Flight? { LocalCache.flight(id: id, in: stack.context) }

    func trackedKeys() async -> Set<TrackedKey> { LocalCache.trackedKeys(in: stack.context) }

    func search(flightText: String, date: LocalDate) async -> SearchResult {
        guard let number = parseFlightNumber(flightText) else { return .badInput(.flightNumber) }
        guard SearchWindow.contains(date, now: Date()) else { return .badInput(.date) }
        guard let client = stack.client else { return .notConfigured }
        do {
            let body = SearchRequest(flight: number.display, date: date.iso)
            let response: SearchResponse = try await client.functions.invoke(
                "search-flight",
                options: FunctionInvokeOptions(body: body)
            )
            let legs = response.flights.compactMap { $0.flight() }
            for leg in legs { LocalCache.save(flight: leg, in: stack.context) }
            return legs.isEmpty ? .notFound : .found(legs.sorted { ($0.bestDeparture ?? .distantFuture) < ($1.bestDeparture ?? .distantFuture) })
        } catch let error as FunctionsError {
            return searchFailure(error)
        } catch is URLError {
            return .offline
        } catch {
            return .providerError
        }
    }

    func track(flightId: String, extras: TrackExtras) async -> TrackResult {
        guard stack.client != nil else { return .notConfigured }
        guard let userId = stack.client?.auth.currentSession?.user.id.uuidString.lowercased() else { return .notConfigured }
        switch validate(extras) {
        case .invalid(let field): return .invalidInput(field)
        case .valid(let pnr, let seat, let note):
            let insert = UserFlightWrite(
                flight_id: flightId, pnr: pnr, seat: seat, cabin: extras.cabin?.wire,
                source: extras.source.wire, note: note, user_id: userId
            )
            do {
                let rows: [WireTracking] = try await stack.client!.from("user_flights")
                    .insert(insert, returning: .representation)
                    .execute()
                    .value
                guard let row = rows.first, let tracking = row.tracking() else { return .failed("empty insert") }
                guard calendarUser == userId else { return .notConfigured }
                // Only a successful INSERT representation reaches this point. A unique conflict
                // can return .tracked after restoration and must never produce this receipt.
                firstAlerts.inserted(token: Self.firstManualToken, proof: reconciliation.proof,
                    row: tracking, flight: LocalCache.flight(id: flightId, in: stack.context), now: Date())
                invalidateProof()
                LocalCache.save(tracking: tracking, in: stack.context)
                await onCacheChanged?()
                return .tracked(tracking)
            } catch let error as PostgrestError {
                if error.code == "23505" { return await alreadyTracked(flightId: flightId, pnr: pnr, seat: seat, restore: extras.restoreArchived) }
                if error.code == "23503" { return .flightNotFound }
                if error.message.contains("tracking_limit") { return .trackingLimitReached(error.hint) }
                return .failed(error.message)
            } catch is URLError {
                return .offline
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    /// `tracking_quota()` (migration 40). Nil offline, signed out or on an old server without the RPC.
    func trackingQuota() async -> TrackingQuota? {
        guard let client = stack.client, client.auth.currentSession != nil else { return nil }
        guard let data = try? await client.rpc("tracking_quota").execute().data else { return nil }
        return parseTrackingQuota(data)
    }

    func untrack(flightId: String) async -> ActionResult {
        guard let details = await trackedFlight(flightId: flightId) else { return .notFound }
        let tracking = details.tracking
        let owner = calendarUser
        let result = await command {
            try await self.stack.client?.from("user_flights").delete().eq("id", value: tracking.id).execute()
            if owner != nil, owner == self.calendarUser {
                let flight = details.flight
                let key = calendarNKey(carrier: flight.carrierIata, number: flight.flightNumber, date: flight.flightDate)
                let store = UserDefaultsCalendarPickupStore()
                var state = store.load()
                if state.resolvedCalendarKeys == nil { state.resolvedCalendarKeys = [:] }
                state.resolvedCalendarKeys?[key] = flight.flightDate.iso
                state.pending.removeAll { $0.key == key }
                store.save(state)
            }
            self.invalidateProof()
            LocalCache.deleteTracking(id: tracking.id, in: self.stack.context)
        }
        await onCacheChanged?()
        return result
    }

    func archive(flightId: String, archived: Bool) async -> ActionResult {
        guard let tracking = LocalCache.trackingRows(in: stack.context).first(where: { $0.flightId == flightId }) else { return .notFound }
        let stamp = archived ? ISO8601DateFormatter().string(from: Date()) : nil
        let result = await command {
            let rows: [WireTracking] = try await self.stack.client!.from("user_flights")
                .update(ArchivePatch(archived_at: stamp))
                .eq("id", value: tracking.id)
                .execute()
                .value
            self.invalidateProof()
            if let updated = rows.first?.tracking() { LocalCache.save(tracking: updated, in: self.stack.context) }
        }
        await onCacheChanged?()
        return result
    }

    func updateNotifyPrefs(flightId: String, prefs: [AlertType: Bool]) async -> ActionResult {
        guard let tracking = LocalCache.trackingRows(in: stack.context).first(where: { $0.flightId == flightId }) else { return .notFound }
        var raw: [String: Bool] = [:]
        for (type, enabled) in tracking.notifyPrefs { raw[type.wire] = enabled }
        let merged = mergeNotifyPrefs(raw, changes: prefs)
        return await command {
            let rows: [WireTracking] = try await self.stack.client!.from("user_flights")
                .update(PrefsPatch(notify_prefs: merged))
                .eq("id", value: tracking.id)
                .execute()
                .value
            if let updated = rows.first?.tracking() { LocalCache.save(tracking: updated, in: self.stack.context) }
        }
    }

    func updateTrackingDetails(flightId: String, extras: TrackExtras) async -> ActionResult {
        switch validate(extras) {
        case .invalid(let field): return .invalidInput(field)
        case .valid(let pnr, let seat, let note):
            guard let tracking = LocalCache.trackingRows(in: stack.context).first(where: { $0.flightId == flightId }) else { return .notFound }
            return await command {
                let rows: [WireTracking] = try await self.stack.client!.from("user_flights")
                    .update(DetailsPatch(pnr: pnr, seat: seat, cabin: extras.cabin?.wire, note: note))
                    .eq("id", value: tracking.id)
                    .execute()
                    .value
                if let updated = rows.first?.tracking() { LocalCache.save(tracking: updated, in: self.stack.context) }
            }
        }
    }

    func refresh() async -> ActionResult {
        guard let client = stack.client, let owner = calendarUser else {
            invalidateProof()
            return .notConfigured
        }
        let ticket = reconciliation.begin(owner: owner)
        onProofChange?()
        do {
            // PostgREST may cap a page below the requested size. Advance by verified rows only.
            func current() -> Bool {
                !Task.isCancelled && calendarUser == owner && reconciliation.isCurrent(ticket)
            }
            // Reserve a bounded number of page reads per attempt, including verification.
            // Never treat the prefix as a complete response when a server caps pages aggressively.
            let trackingPageSize = 400
            let detailBatchSize = 50
            let pageLimit = 256
            var remaining = pageLimit
            func reservePage() -> Bool {
                guard current(), remaining > 0 else { return false }
                remaining -= 1
                return true
            }
            func possible(_ total: Int) -> Bool {
                guard total >= 0, total <= pageLimit * detailBatchSize else { return false }
                if total <= detailBatchSize { return true }
                let trackingPages = (total + trackingPageSize - 1) / trackingPageSize
                let detailPages = (total + detailBatchSize - 1) / detailBatchSize
                return 2 * trackingPages + detailPages <= pageLimit
            }
            func validRange(_ header: String?, offset: Int, size: Int, total: Int) -> Bool {
                if total == 0 { return offset == 0 && size == 0 && header == "*/0" }
                guard size > 0, offset <= total, size <= total - offset else { return false }
                return header == "\(offset)-\(offset + size - 1)/\(total)"
            }
            func loadTracking() async throws -> ([TrackedFlight], Bool)? {
                var total: Int?
                var list: [TrackedFlight] = []
                var pages = 0
                repeat {
                    guard reservePage() else { return nil }
                    let offset = list.count
                    let response: PostgrestResponse<[WireTracking]> = try await client.from("user_flights")
                        .select(count: .exact).order("id").range(from: offset, to: offset + trackingPageSize - 1).execute()
                    pages += 1
                    guard current(), let count = response.count, possible(count), total == nil || total == count,
                          response.value.count <= trackingPageSize,
                          validRange(response.response.value(forHTTPHeaderField: "Content-Range"),
                                     offset: offset, size: response.value.count, total: count) else { return nil }
                    total = count
                    for wire in response.value {
                        guard let row = wire.tracking(), row.userId.lowercased() == owner,
                              !row.id.isEmpty, !row.flightId.isEmpty,
                              list.last.map({ $0.id < row.id }) ?? true else { return nil }
                        list.append(row)
                    }
                } while list.count != total
                guard Set(list.map(\.flightId)).count == list.count else { return nil }
                return (list, pages > 1)
            }
            guard let (rows, paged) = try await loadTracking() else { return .failed("Incomplete tracking data") }
            let ordered = rows.map(\.flightId).sorted()
            let ids = Set(ordered)
            var details: [Flight] = []
            var split = paged
            // Bound the IN filter independently of the server page limit.
            for start in stride(from: 0, to: ordered.count, by: detailBatchSize) {
                let batch = Array(ordered[start..<min(start + detailBatchSize, ordered.count)])
                var offset = 0
                repeat {
                    guard reservePage() else { return .failed("Refresh interrupted or too many pages") }
                    let response: PostgrestResponse<[WireFlight]> = try await client.from("flight_view")
                        .select(count: .exact).in("id", values: batch.map { $0 as any PostgrestFilterValue })
                        .order("id").range(from: offset, to: batch.count - 1).execute()
                    guard current(), response.count == batch.count,
                          validRange(response.response.value(forHTTPHeaderField: "Content-Range"),
                                     offset: offset, size: response.value.count, total: batch.count) else {
                        return .failed("Incomplete flight details")
                    }
                    for wire in response.value {
                        guard let flight = wire.flight(), flight.id == batch[offset] else {
                            return .failed("Mismatched flight details")
                        }
                        details.append(flight)
                        offset += 1
                    }
                    if offset < batch.count || start > 0 { split = true }
                } while offset < batch.count
            }
            // Equal counts can still conceal a delete plus an insert between pages.
            if split {
                guard let (verified, _) = try await loadTracking(), verified == rows else {
                    return .failed("Tracking changed during refresh")
                }
            }
            // Publish only after durable commit. No suspension between identity check and save.
            var candidate = reconciliation
            guard current(), details.allSatisfy({ ids.contains($0.id) }),
                  candidate.accept(ticket, owner: calendarUser, rows: rows, total: rows.count,
                                   details: Set(details.map(\.id))) else { return .failed("Incomplete or obsolete refresh") }
            try LocalCache.replaceSnapshot(owner: owner, rows: rows, details: details, in: stack.context)
            reconciliation = candidate
            onProofChange?()
            await onCacheChanged?()
            return .success
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func applyServerSync(flightId: String, compactFlightJSON: String?) async -> ActionResult {
        var changed = false
        if let compactFlightJSON, let merged = mergeCompactFlight(json: compactFlightJSON, into: LocalCache.flight(id: flightId, in: stack.context)) {
            LocalCache.save(flight: merged, in: stack.context)
            changed = true
        }
        let refreshed = await refreshOne(flightId)
        if refreshed.isSuccess || changed {
            await onCacheChanged?()
            return .success
        }
        return refreshed
    }

    private func refreshOne(_ flightId: String) async -> ActionResult {
        guard let client = stack.client else { return .notConfigured }
        do {
            let rows: [WireFlight] = try await client.from("flight_view").select().eq("id", value: flightId).execute().value
            if let flight = rows.first?.flight() { LocalCache.save(flight: flight, in: stack.context) }
            return .success
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func confirmedOnlyRow(_ item: FirstSaveAlerts.Receipt) async -> Bool {
        guard let client = stack.client, calendarUser == item.owner else { return false }
        do {
            let response: PostgrestResponse<[WireTracking]> = try await client.from("user_flights")
                .select(count: .exact).limit(1).execute()
            guard calendarUser == item.owner, response.count == 1,
                  let row = response.value.first?.tracking() else { return false }
            return row.id == item.tracking && row.userId.lowercased() == item.owner &&
                row.flightId == item.flight && !row.isArchived
        } catch { return false }
    }

    private func alreadyTracked(flightId: String, pnr: String?, seat: String?, restore: Bool) async -> TrackResult {
        guard let client = stack.client else { return .notConfigured }
        do {
            let rows: [WireTracking] = try await client.from("user_flights").select().eq("flight_id", value: flightId).execute().value
            guard var tracking = rows.first?.tracking() else { return .failed("missing row") }
            if tracking.isArchived && restore {
                let revived: [WireTracking] = try await client.from("user_flights")
                    .update(ArchivePatch(archived_at: nil))
                    .eq("id", value: tracking.id)
                    .execute()
                    .value
                firstAlerts.invalidate()
                invalidateProof()
                tracking = revived.first?.tracking() ?? tracking
                LocalCache.save(tracking: tracking, in: stack.context)
                return .tracked(tracking)
            }
            LocalCache.save(tracking: tracking, in: stack.context)
            return .alreadyTracked(tracking)
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func command(_ work: () async throws -> Void) async -> ActionResult {
        guard stack.client != nil else { return .notConfigured }
        do {
            try await work()
            return .success
        } catch let error as PostgrestError {
            if error.message.contains("tracking_limit") { return .trackingLimitReached }
            return .failed(error.message)
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// The error answer of `search-flight` / `search-route`; the mapping is `searchFailureResult` in FlyTrackCore.
    func searchFailure(_ error: FunctionsError) -> SearchResult {
        guard case .httpError(let status, let data) = error else { return .providerError }
        let body = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))
        return searchFailureResult(status: status, code: body?.error, message: body?.message)
    }
}

@MainActor
final class LiveProfileRepository: ProfileRepository {
    private(set) var generatedNameOwner: String?
    private let stack: SupabaseStack
    init(stack: SupabaseStack) { self.stack = stack }

    func profile() async -> UserProfile? { LocalCache.profile(in: stack.context) }

    func refresh() async -> ActionResult {
        guard let client = stack.client, let id = client.auth.currentSession?.user.id.uuidString.lowercased() else {
            return stack.client == nil ? .notConfigured : .success
        }
        do {
            let rows: [WireProfile] = try await client.from("profiles").select().eq("id", value: id).execute().value
            guard client.auth.currentSession?.user.id.uuidString.lowercased() == id else { return .failed("account changed") }
            guard let row = rows.first, row.id == id else { return .notFound }
            generatedNameOwner = row.display_name_generated == true ? id : nil
            LocalCache.save(profile: row.profile(), in: stack.context)
            return .success
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

@MainActor
final class LiveCloudParser: CloudTicketParsing {
    private let stack: SupabaseStack
    private let auth: AuthRepository
    init(stack: SupabaseStack, auth: AuthRepository) {
        self.stack = stack
        self.auth = auth
    }

    func parse(text: String) async -> CloudParseResult {
        let clipped = String(text.prefix(maxTicketCharacters))
        if clipped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .failed }
        switch await auth.ensureSignedIn() {
        case .notConfigured: return .notConfigured
        case .offline: return .offline
        case .success: break
        default: return .failed
        }
        guard let client = stack.client else { return .notConfigured }
        do {
            let response: CloudWire = try await client.functions.invoke(
                "parse-ticket",
                options: FunctionInvokeOptions(body: ParseRequest(text: clipped))
            )
            return .parsed(CloudTicketResponse(pnr: response.pnr, flights: response.flights.map {
                CloudTicketFlight(flight: $0.flight, date: $0.date, from: $0.from, to: $0.to)
            }).validated())
        } catch let error as FunctionsError {
            guard case .httpError(let status, let data) = error else { return .failed }
            let body = try? JSONDecoder().decode(FunctionErrorBody.self, from: data)
            if body?.error == "rate_limited" || status == 429 { return .rateLimited }
            if body?.error == "not_configured" { return .notConfigured }
            return .failed
        } catch is URLError {
            return .offline
        } catch {
            return .failed
        }
    }
}

/// `create_flight_share(p_flight_id)` (P1 contract section 2).
@MainActor
final class LiveFlightSharing: FlightSharing {
    private let stack: SupabaseStack
    private let auth: AuthRepository
    init(stack: SupabaseStack, auth: AuthRepository) {
        self.stack = stack
        self.auth = auth
    }

    func createShare(flightId: String) async -> ShareTokenResult {
        switch await auth.ensureSignedIn() {
        case .success: break
        case .offline: return .offline
        case .notConfigured: return .notConfigured
        case .identityInUse, .failed: return .failed("sign-in")
        }
        guard let client = stack.client else { return .notConfigured }
        do {
            let token: String = try await client.rpc(ShareContract.rpcCreate, params: CreateShareParams(p_flight_id: flightId))
                .execute()
                .value
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .failed("empty share token") : .token(trimmed)
        } catch let error as PostgrestError {
            // The RPC refuses a flight the caller does not track (insufficient_privilege / no row).
            if error.code == "42501" || error.code == "P0002" || error.message.localizedCaseInsensitiveContains("track") {
                return .notTracked
            }
            return .failed(error.message)
        } catch is URLError {
            return .offline
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

private struct CreateShareParams: Encodable { var p_flight_id: String }

/// `checkin_rules`, a handful of rows. Fetched at most every 12 hours and kept in UserDefaults for offline use.
@MainActor
final class LiveCheckinRules: CheckinRuleSource {
    private static let storageKey = "checkin_rules_json"
    private static let fetchedKey = "checkin_rules_fetched_at"
    private static let maxAge: TimeInterval = 12 * 3600

    private let stack: SupabaseStack
    private let defaults: UserDefaults
    private var rules: [String: CheckinRule]?
    private var loading: Task<Void, Never>?
    private var lastAttempt: Date?

    init(stack: SupabaseStack, defaults: UserDefaults = .standard) {
        self.stack = stack
        self.defaults = defaults
    }

    func rule(carrier: String) async -> CheckinRule? {
        if rules == nil, let data = defaults.data(forKey: Self.storageKey) { store(checkinRules(fromJSON: data)) }
        let fetchedAt = defaults.object(forKey: Self.fetchedKey) as? Date
        let stale = fetchedAt.map { Date().timeIntervalSince($0) > Self.maxAge } ?? true
        // A failed fetch (offline, table not migrated yet) is retried at most once a minute.
        let recentlyTried = lastAttempt.map { Date().timeIntervalSince($0) < 60 } ?? false
        if (stale || rules == nil) && !recentlyTried {
            await fetch()
        }
        return rules?[carrier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()]
    }

    private func fetch() async {
        if let loading { return await loading.value }
        guard let client = stack.client, client.auth.currentSession != nil else { return }
        lastAttempt = Date()
        let task = Task { @MainActor in
            do {
                let data = try await client.from("checkin_rules").select().execute().data
                let parsed = checkinRules(fromJSON: data)
                self.store(parsed)
                self.defaults.set(data, forKey: Self.storageKey)
                self.defaults.set(Date(), forKey: Self.fetchedKey)
            } catch {
                // Offline or the table is not there yet: keep what is cached, try again next time.
            }
        }
        loading = task
        await task.value
        loading = nil
    }

    private func store(_ list: [CheckinRule]) {
        rules = Dictionary(list.map { ($0.carrierIata, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// `POST sync-entitlement` with the user's JWT (P1 contract section 1).
@MainActor
final class LiveEntitlementSync: EntitlementSyncing {
    private let stack: SupabaseStack
    init(stack: SupabaseStack) { self.stack = stack }

    func syncEntitlement() async -> ActionResult {
        guard let client = stack.client else { return .notConfigured }
        do {
            let _: SyncEntitlementResponse = try await client.functions.invoke(
                BillingContract.functionSyncEntitlement,
                options: FunctionInvokeOptions(body: EmptyBody())
            )
            return .success
        } catch is URLError {
            return .offline
        } catch let error as FunctionsError {
            if case .httpError(let status, _) = error { return .failed("sync-entitlement HTTP \(status)") }
            return .failed("sync-entitlement")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

private struct EmptyBody: Encodable {}
private struct SyncEntitlementResponse: Decodable {
    var plan: String?
    var pro_until: String?
    var trial_flight_id: String?
}

private enum Checked {
    case valid(String?, String?, String?)
    case invalid(TrackField)
}

private func validate(_ extras: TrackExtras) -> Checked {
    let pnr = extras.pnr.flatMap { $0.isEmpty ? nil : $0 }
    if let pnr, normalizePnr(pnr) == nil { return .invalid(.pnr) }
    if let seat = extras.seat, seat.count > TrackExtras.maxSeatLength { return .invalid(.seat) }
    if let note = extras.note, note.count > TrackExtras.maxNoteLength { return .invalid(.note) }
    return .valid(pnr.flatMap(normalizePnr), extras.seat.flatMap { $0.isEmpty ? nil : $0 }, extras.note.flatMap { $0.isEmpty ? nil : $0 })
}

private struct SearchRequest: Encodable { var flight: String; var date: String }
private struct ParseRequest: Encodable { var text: String }
struct FunctionErrorBody: Decodable { var error: String?; var message: String? }

struct SearchResponse: Decodable {
    var flights: [WireFlight]
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        flights = try container.decodeIfPresent([WireFlight].self, forKey: .flights) ?? []
    }
    private enum CodingKeys: String, CodingKey { case flights }
}

private struct CloudWire: Decodable {
    var pnr: String?
    var flights: [CloudFlightWire]
    struct CloudFlightWire: Decodable { var flight: String?; var date: String?; var from: String?; var to: String? }
}

private struct UserFlightWrite: Encodable {
    var flight_id: String
    var pnr: String?
    var seat: String?
    var cabin: String?
    var source: String
    var note: String?
    var user_id: String
}

private struct ArchivePatch: Encodable { var archived_at: String? }
private struct PrefsPatch: Encodable { var notify_prefs: [String: Bool] }
/// PNR, seat and cabin are always written, nil as JSON null, so clearing a field in the editor clears the column.
/// The note is only written when given.
private struct DetailsPatch: Encodable {
    var pnr: String?
    var seat: String?
    var cabin: String?
    var note: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(pnr, forKey: .pnr)
        try container.encode(seat, forKey: .seat)
        try container.encode(cabin, forKey: .cabin)
        try container.encodeIfPresent(note, forKey: .note)
    }

    private enum CodingKeys: String, CodingKey { case pnr, seat, cabin, note }
}

private struct WireProfile: Decodable {
    var id: String
    var display_name: String?
    var display_name_generated: Bool?
    var plan: String?
    var pro_until: String?
    var trial_flight_id: String?
    func profile() -> UserProfile {
        UserProfile(
            id: id, displayName: display_name_generated == true ? nil : display_name, plan: Plan.fromWire(plan), proUntil: parseInstant(pro_until),
            trialFlightId: trial_flight_id
        )
    }
}

struct WireTracking: Decodable {
    var id: String
    var user_id: String
    var flight_id: String
    var pnr: String?
    var seat: String?
    var cabin: String?
    var source: String?
    var note: String?
    var notify_prefs: [String: Bool]?
    var archived_at: String?
    var created_at: String?
    func tracking() -> TrackedFlight? {
        var prefs: [AlertType: Bool] = [:]
        for (key, value) in notify_prefs ?? [:] {
            if let type = AlertType.fromWire(key) { prefs[type] = value }
        }
        return TrackedFlight(
            id: id, userId: user_id, flightId: flight_id, pnr: pnr, seat: seat,
            cabin: Cabin.fromWire(cabin), source: TrackSource.fromWire(source), notifyPrefs: prefs,
            note: note, archivedAt: parseInstant(archived_at), createdAt: parseInstant(created_at)
        )
    }
}

struct WireFlight: Decodable {
    var id: String
    var carrier_iata: String
    var flight_number: String
    var flight_date: String
    var dep_iata: String
    var arr_iata: String
    var airline_name: String?
    var status: String?
    var sched_dep: String?
    var est_dep: String?
    var act_dep: String?
    var dep_terminal: String?
    var dep_gate: String?
    var dep_checkin: String?
    var sched_arr: String?
    var est_arr: String?
    var act_arr: String?
    var arr_terminal: String?
    var arr_gate: String?
    var baggage_belt: String?
    var aircraft_model: String?
    var aircraft_reg: String?
    var delay_reason: String?
    var live_lat: Double?
    var live_lon: Double?
    var live_alt_ft: Int?
    var live_heading: Double?
    var live_speed_kts: Double?
    var live_updated_at: String?
    var last_polled_at: String?
    var updated_at: String?
    var dep_name: String?
    var dep_city: String?
    var dep_tz: String?
    var dep_lat: Double?
    var dep_lon: Double?
    var arr_name: String?
    var arr_city: String?
    var arr_tz: String?
    var arr_lat: Double?
    var arr_lon: Double?
    var inbound_flight_id: String?
    var has_pro_insight: Bool?
    var prediction: WirePrediction?
    // P3 (flight_view tail columns, migration 23)
    var dep_offblock_at: String?
    var dep_runway_at: String?
    var arr_runway_at: String?
    var arr_onblock_at: String?
    var aircraft_icao_type: String?
    var aircraft_age_years: Double?

    func flight() -> Flight? {
        guard let date = LocalDate.parse(flight_date) else { return nil }
        let live: LivePosition? = if let live_lat, let live_lon {
            LivePosition(lat: live_lat, lon: live_lon, altFt: live_alt_ft, headingDeg: live_heading, speedKts: live_speed_kts, at: parseInstant(live_updated_at))
        } else { nil }
        return Flight(
            id: id, carrierIata: carrier_iata, flightNumber: flight_number, flightDate: date,
            depIata: dep_iata, arrIata: arr_iata, airlineName: airline_name,
            status: FlightStatus.fromWire(status),
            schedDep: parseInstant(sched_dep), estDep: parseInstant(est_dep), actDep: parseInstant(act_dep),
            depTerminal: dep_terminal, depGate: dep_gate, depCheckin: dep_checkin,
            schedArr: parseInstant(sched_arr), estArr: parseInstant(est_arr), actArr: parseInstant(act_arr),
            arrTerminal: arr_terminal, arrGate: arr_gate, baggageBelt: baggage_belt,
            aircraftModel: aircraft_model, aircraftReg: aircraft_reg, delayReason: delay_reason,
            live: live, lastPolledAt: parseInstant(last_polled_at), updatedAt: parseInstant(updated_at),
            depAirport: airport(dep_iata, dep_name, dep_city, dep_tz, dep_lat, dep_lon),
            arrAirport: airport(arr_iata, arr_name, arr_city, arr_tz, arr_lat, arr_lon),
            inboundFlightId: inbound_flight_id, prediction: prediction?.prediction(),
            hasProInsight: has_pro_insight ?? false,
            depOffblockAt: parseInstant(dep_offblock_at), depRunwayAt: parseInstant(dep_runway_at),
            arrRunwayAt: parseInstant(arr_runway_at), arrOnblockAt: parseInstant(arr_onblock_at),
            aircraftIcaoType: aircraft_icao_type, aircraftAgeYears: aircraft_age_years
        )
    }
}

struct WirePrediction: Decodable {
    var computedAt: String?
    var predictedDep: String?
    var lateMin: Int?
    var reason: String?
    var inbound: WireInbound?
    func prediction() -> InboundPrediction {
        InboundPrediction(
            computedAt: parseInstant(computedAt), predictedDep: parseInstant(predictedDep),
            lateMin: lateMin ?? 0, reason: reason, inbound: inbound?.aircraft()
        )
    }
}

struct WireInbound: Decodable {
    var flight: String?
    var from: String?
    var status: String?
    var schedArr: String?
    var estArr: String?
    var actArr: String?
    func aircraft() -> InboundAircraft {
        InboundAircraft(
            flight: flight ?? "", fromIata: from ?? "", status: FlightStatus.fromWire(status),
            schedArr: parseInstant(schedArr), estArr: parseInstant(estArr), actArr: parseInstant(actArr), live: nil
        )
    }
}

private func airport(_ iata: String, _ name: String?, _ city: String?, _ tz: String?, _ lat: Double?, _ lon: Double?) -> Airport? {
    guard let name, let tz, let lat, let lon else { return nil }
    return Airport(iata: iata, name: name, city: city, tz: tz, lat: lat, lon: lon)
}

extension SupabaseStack {
    // A null URL in a reviewed row overrides a withdrawn bundled form, including while offline.
    func arrivalOverrides() async -> Data? {
        let cache = UserDefaults.standard
        if let date = cache.object(forKey: "arrivalChecked") as? Date,
           (0..<3600).contains(Date().timeIntervalSince(date)) {
            return cache.data(forKey: "arrivalRows")
        }
        guard let client, client.auth.currentSession != nil else { return nil }
        do {
            let data = try await client.from("arrival_overrides").select().execute().data
            cache.set(data, forKey: "arrivalRows")
            cache.set(Date(), forKey: "arrivalChecked")
            return data
        } catch {
            return nil
        }
    }
}
