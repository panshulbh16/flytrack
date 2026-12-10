import FlyTrackCore
import Foundation
import Observation
import Supabase

// "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.3.5): the server side of the merge, the ticket store that the
// user-data wipe never touches, and the one store the save card, the sheet and Settings share.

// MARK: - server

private struct MergeRequest: Encodable {
    var ticket: String
    var action: String
    var platform: String
}

private struct AppleTokenRequest: Encodable {
    var authorization_code: String
}

private struct MergeResultWire: Decodable {
    var flights_moved: Int?
    var plan_upgraded: Bool?
    var restore_purchases: Bool?
    var forwarding_address_changed: Bool?
    var calendar_link_changed: Bool?
}

private struct MergeResponseWire: Decodable {
    var result: MergeResultWire?
}

/// `begin_guest_merge` (RPC, as the guest), `merge-guest` and `apple-token` (Edge Functions, as the signed-in user).
/// Never throws.
@MainActor
final class LiveAccountMerge: AccountMergeGateway {
    private let stack: SupabaseStack

    init(stack: SupabaseStack) { self.stack = stack }

    func beginGuestMerge() async -> BeginMergeAnswer {
        guard let client = stack.client, client.auth.currentSession != nil else { return .failed }
        do {
            let data = try await client.rpc("begin_guest_merge").execute().data
            guard let merge = parseBeginMerge(data) else { return .failed }
            return .ticket(merge)
        } catch let error as PostgrestError {
            return error.message.contains("not_a_guest") ? .notGuest : .failed
        } catch is URLError {
            return .offline
        } catch {
            return .failed
        }
    }

    func merge(ticket: String) async -> MergeAnswer {
        guard let client = stack.client else { return .failed }
        do {
            let response: MergeResponseWire = try await client.functions.invoke(
                "merge-guest",
                options: FunctionInvokeOptions(body: MergeRequest(ticket: ticket, action: "merge", platform: "ios"))
            )
            let result = response.result
            return .merged(MergeSummary(
                flightsMoved: result?.flights_moved ?? 0,
                planUpgraded: result?.plan_upgraded ?? false,
                restorePurchases: result?.restore_purchases ?? false,
                forwardingAddressChanged: result?.forwarding_address_changed ?? false,
                calendarLinkChanged: result?.calendar_link_changed ?? false
            ))
        } catch let error as FunctionsError {
            guard case .httpError(let status, let data) = error else { return .failed }
            return mergeAnswer(status: status, data: data)
        } catch is URLError {
            return .offline
        } catch {
            // A session the SDK could not renew, or an answer that did not decode: the ticket stays for a retry.
            return .failed
        }
    }

    func storeAppleCode(_ code: String) async {
        guard let client = stack.client else { return }
        // The answer does not matter to the app (A.7.3): without the server's Sign in with Apple key it says
        // `stored: false`, and deletion then logs that the token could not be revoked.
        do {
            try await client.functions.invoke(
                "apple-token",
                options: FunctionInvokeOptions(body: AppleTokenRequest(authorization_code: code))
            )
        } catch {
            // Offline, not deployed yet, or Apple refused the code: nothing for the user to do.
        }
    }
}

// MARK: - ticket store

/// The merge ticket in `UserDefaults.standard`, key `flightnudge.pendingGuestMerge`, JSON with ISO-8601 dates.
/// `LocalCache.wipeUserData`, the `onUserDataWiped` hook and `DeviceSettings.clearUserPreferences()` remove only their
/// own keys, so a switch of users keeps the ticket; sign-out and account deletion clear it explicitly.
@MainActor
final class UserDefaultsPendingMergeStore: PendingMergeStore {
    static let key = "flightnudge.pendingGuestMerge"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> PendingMerge? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PendingMerge.self, from: data)
    }

    func save(_ merge: PendingMerge) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(merge) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}

// MARK: - the shared store

/// Owned by `AppShell`: the save card, the save sheet and Settings → Account & plan use this one instance, so the merge
/// offer can open over whichever screen started the flow.
@MainActor
@Observable
final class SaveAccountStore {
    private(set) var state: SaveAccountState
    let model: SaveAccountModel
    /// The account as the save flow sees it (session plus providers, A.2). Read by the save card.
    private(set) var account: AccountKind = .loading
    /// The save sheet (or the merge offer in it) is on screen.
    var sheetShown = false
    /// A one-line notice over the app after the sheet closed ("Account saved…").
    var toast: String?
    /// Bumped whenever a flow ends, so Settings redraws its account section.
    private(set) var revision = 0

    private let auth: LiveAuthRepository

    init(model: SaveAccountModel, auth: LiveAuthRepository) {
        self.model = model
        self.auth = auth
        state = model.state
        model.onChange = { [weak self] next in self?.apply(next) }
    }

    /// Re-reads the session and its providers (launch, after a flow, sign-out, deletion).
    func refreshAccount() async {
        let session = await auth.session()
        let providers = await auth.linkedProviders()
        account = accountKind(session, providers: providers)
    }

    /// "Continue with Google": Google sign-in, then the flow.
    func continueWithGoogle() async {
        guard model.begin(.google) else { return }
        switch await GoogleLinker.token() {
        case .success(let token):
            await model.credential(ProviderCredential(provider: .google, idToken: token.idToken, nonce: nil, authorizationCode: nil))
        case .failure(.cancelled):
            model.cancelled()
        case .failure(.missingCredential):
            model.credentialFailed(missing: true)
        case .failure(.notConfigured), .failure(.failed):
            model.credentialFailed(missing: false)
        }
    }

    /// The Apple button's request is about to go out.
    func appleRequested() {
        model.begin(.apple)
    }

    /// The Apple button's answer.
    func appleFinished(_ outcome: AppleSignInOutcome) async {
        switch outcome {
        case .credential(let credential): await model.credential(credential)
        case .cancelled: model.cancelled()
        case .missingCredential: model.credentialFailed(missing: true)
        case .failed: model.credentialFailed(missing: false)
        }
    }

    func acceptMerge() async { await model.acceptMerge() }
    func notNow() { model.notNow() }
    func resumePendingMerge() async { await model.resumePendingMerge() }

    /// Sign-out and account deletion.
    func forgetPendingMerge() { model.forgetPendingMerge() }

    func reload() { model.reload() }

    func clearMessage() { model.clearMessage() }

    private func apply(_ next: SaveAccountState) {
        let previous = state.phase
        let wasBusy = state.isBusy || state.offer != nil
        state = next
        // The flow can be started from Settings: its merge offer opens the sheet over whatever is on screen.
        if next.offer != nil { sheetShown = true }
        guard next.phase == .idle, wasBusy else { return }
        revision += 1
        Task { await self.refreshAccount() }
        guard let message = next.message else {
            // A silent merge after switching to the saved account (the guest had nothing): the account is saved.
            if previous == .merging(silent: true) {
                sheetShown = false
                toast = saveAccountText(.saved)
            }
            return
        }
        switch message {
        case .saved, .merged, .mergeLater:
            // The sheet's job is done: it closes and the message shows as a toast.
            sheetShown = false
            toast = saveAccountText(message)
            model.clearMessage()
        case .noCredential, .notConfigured, .offline, .failed, .identityInUse, .mergeGone, .mergeFailed:
            // Errors stay in the sheet (or in Settings) next to the buttons.
            break
        }
    }
}
