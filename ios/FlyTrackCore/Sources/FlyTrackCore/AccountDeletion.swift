import Foundation

// Account deletion (docs/LAUNCH_CORE_SPEC.md B.4 and B.5). The server does the deleting (Edge Function
// `delete-account`); the app asks, then resets this phone as a sign-out does, and a little more. Same rules as
// Android's DeleteAccount.kt.

/// What the user is told after "Delete my account".
public enum DeleteAccountOutcome: String, Sendable, Equatable {
    /// The account is gone on the server (or was already gone). This phone must be reset.
    case deleted
    /// No connection: nothing was changed.
    case offline
    /// Anything else: nothing on this phone was changed; trying again is safe.
    case failed
}

/// The word the user types. The app always sends exactly this.
public let deleteConfirmWord = "DELETE"

/// The destructive button is enabled only when the trimmed text is the word, in any letter case.
public func deleteConfirmMatches(_ input: String) -> Bool {
    input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == deleteConfirmWord.lowercased()
}

/// The `error` code of `delete-account` that a retry gets once the user no longer exists.
public let deleteAccountUnauthorizedCode = "unauthorized"

/// Maps the answer of `delete-account` to an outcome.
/// - Parameters:
///   - status: the HTTP status, or nil when the request never got an answer (no connection, timeout).
///   - errorCode: the `error` field of the function's JSON body, when there is one.
///
/// 200 is success. 401 `unauthorized` is what a retry gets once the user no longer exists, so it also counts as
/// deleted. A 401 without the function's own code (a token refused before the function ran) does not.
public func deleteAccountOutcome(status: Int?, errorCode: String?) -> DeleteAccountOutcome {
    guard let status else { return .offline }
    if (200...299).contains(status) { return .deleted }
    if status == 401 && errorCode == deleteAccountUnauthorizedCode { return .deleted }
    return .failed
}

/// The "cancel your subscription in the App Store first" notice: shown when Pro comes from a store subscription,
/// or when the app cannot tell where Pro comes from (the server says Pro; that may be a subscription). Not shown
/// for free users, a trip pass (nothing renews) or Pro through someone else's family.
public func showsSubscriptionNotice(_ pro: ProState) -> Bool {
    pro.isPro && (pro.source == .subscription || pro.source == .server)
}

/// One answer of the Edge Function `delete-account`.
public struct DeleteAccountAnswer: Sendable, Equatable {
    /// The HTTP status; nil when the request never got an answer.
    public var status: Int?
    /// The `error` field of the JSON body.
    public var errorCode: String?

    public init(status: Int?, errorCode: String? = nil) {
        self.status = status
        self.errorCode = errorCode
    }
}

/// The server and device side of account deletion. None of these throw.
@MainActor
public protocol AccountDeletionGateway: AnyObject {
    /// `POST delete-account` with `{ "confirm": "DELETE", "platform": "ios" }` and the user's JWT.
    func requestDeletion() async -> DeleteAccountAnswer
    /// Asks the server whether the stored session can still be renewed. True = the account still exists; false =
    /// the server refuses the session (the user is gone); nil = cannot tell right now. Never creates a user.
    func sessionStillValid() async -> Bool?
    /// The local reset of B.5: drops the dead session without needing the server, wipes like sign-out (and what
    /// sign-out leaves behind) and starts a fresh guest session.
    func resetLocalData() async
}

/// Deletes the signed-in account and resets this phone.
@MainActor
public protocol AccountDeleting: AnyObject {
    func delete() async -> DeleteAccountOutcome
}

@MainActor
public final class AccountDeletionService: AccountDeleting {
    private let auth: AuthRepository
    private let gateway: AccountDeletionGateway

    public init(auth: AuthRepository, gateway: AccountDeletionGateway) {
        self.auth = auth
        self.gateway = gateway
    }

    public func delete() async -> DeleteAccountOutcome {
        // The session is checked before any request: this must never create a new guest only to delete it, and
        // without a session there is no account on this phone to delete.
        switch await auth.session() {
        case .notConfigured, .loading, .signedOut: return .failed
        case .signedIn: break
        }
        let answer = await gateway.requestDeletion()
        var outcome = deleteAccountOutcome(status: answer.status, errorCode: answer.errorCode)
        if answer.status == 401 && answer.errorCode == deleteAccountUnauthorizedCode {
            // 401 `unauthorized` means deleted. Wiping a phone is not undoable and a guest account cannot be signed
            // in to again, so the app makes sure first: a session the server still renews belongs to a living account.
            switch await gateway.sessionStillValid() {
            case .some(false): outcome = .deleted
            case .some(true): outcome = .failed
            case .none: outcome = .offline
            }
        }
        if outcome == .deleted { await gateway.resetLocalData() }
        return outcome
    }
}

// MARK: - the screen's state

/// Why the last attempt did not delete the account.
public enum DeleteAccountProblem: String, Sendable, Equatable {
    case offline, failed
}

public struct DeleteAccountState: Equatable, Sendable {
    public var confirmText: String
    /// The request is running: the button shows progress and back is disabled.
    public var working: Bool
    public var problem: DeleteAccountProblem?
    /// "Cancel your subscription in the App Store first".
    public var showsSubscriptionNotice: Bool
    /// The user owns a family group: its members lose Pro from this plan.
    public var ownsFamily: Bool
    /// The last confirm dialog is open.
    public var confirming: Bool
    /// The account is gone and this phone was reset: leave the screen.
    public var deleted: Bool

    public init(
        confirmText: String = "", working: Bool = false, problem: DeleteAccountProblem? = nil,
        showsSubscriptionNotice: Bool = false, ownsFamily: Bool = false, confirming: Bool = false, deleted: Bool = false
    ) {
        self.confirmText = confirmText
        self.working = working
        self.problem = problem
        self.showsSubscriptionNotice = showsSubscriptionNotice
        self.ownsFamily = ownsFamily
        self.confirming = confirming
        self.deleted = deleted
    }

    /// The destructive button.
    public var canDelete: Bool { !working && !deleted && deleteConfirmMatches(confirmText) }
}

/// The state behind the Delete account screen: type-to-confirm, one last dialog, then the request.
@MainActor
public final class DeleteAccountModel {
    /// Longer input is cut: the word has six letters.
    public static let maxConfirmLength = 24

    public private(set) var state: DeleteAccountState
    public var onChange: ((DeleteAccountState) -> Void)?

    private let deletion: AccountDeleting
    private let ownsFamily: @MainActor () async -> Bool

    /// `ownsFamily`: one read of the user's own family; false on any failure (the extra line is then not shown).
    public init(deletion: AccountDeleting, pro: ProState, ownsFamily: @escaping @MainActor () async -> Bool) {
        self.deletion = deletion
        self.ownsFamily = ownsFamily
        state = DeleteAccountState(showsSubscriptionNotice: showsSubscriptionNotice(pro))
    }

    public func load() async {
        let owner = await ownsFamily()
        if owner != state.ownsFamily {
            state.ownsFamily = owner
            publish()
        }
    }

    /// The Pro state the app already holds (no extra call).
    public func setPro(_ pro: ProState) {
        let shows = showsSubscriptionNotice(pro)
        guard shows != state.showsSubscriptionNotice else { return }
        state.showsSubscriptionNotice = shows
        publish()
    }

    public func setConfirmText(_ text: String) {
        if state.working { return }
        state.confirmText = String(text.prefix(Self.maxConfirmLength))
        state.problem = nil
        publish()
    }

    /// "Delete my account": opens the last confirm dialog.
    public func deleteTapped() {
        guard state.canDelete else { return }
        state.confirming = true
        state.problem = nil
        publish()
    }

    public func dialogDismissed() {
        guard state.confirming else { return }
        state.confirming = false
        publish()
    }

    /// "Delete" in the dialog.
    public func deleteConfirmed() async {
        guard state.canDelete else {
            dialogDismissed()
            return
        }
        state.confirming = false
        state.working = true
        state.problem = nil
        publish()
        let outcome = await deletion.delete()
        state.working = false
        switch outcome {
        case .deleted:
            state.deleted = true
            state.confirmText = ""
        case .offline:
            state.problem = .offline
        case .failed:
            state.problem = .failed
        }
        publish()
    }

    private func publish() { onChange?(state) }
}
