import FlyTrackCore
import Foundation
import GoogleSignIn
import UIKit

/// A GoogleSignIn answer reduced to Sendable values inside its callback.
enum GoogleAnswer: Sendable {
    case user(token: String, idToken: String?, email: String?, scopes: Set<String>)
    case cancelled
    case refused(GmailTokenResult)

    init(_ user: GIDGoogleUser?, _ error: Error?) {
        if let user {
            self = .user(
                token: user.accessToken.tokenString, idToken: user.idToken?.tokenString,
                email: user.profile?.email, scopes: Set(user.grantedScopes ?? [])
            )
            return
        }
        guard let error = error as NSError? else { self = .refused(.failed); return }
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        if error.domain == GIDSignInError.errorDomain, error.code == GIDSignInError.Code.canceled.rawValue {
            self = .cancelled
        } else if error.domain == NSURLErrorDomain || underlying?.domain == NSURLErrorDomain {
            self = .refused(.offline)
        } else if error.domain == GIDSignInError.errorDomain || error.domain == "org.openid.appauth.oauth_token" {
            // No saved sign-in, or a revoked or expired grant: the user has to act.
            self = .refused(.needsUser)
        } else {
            self = .refused(.failed)
        }
    }
}

/// The only code that calls GoogleSignIn's sign-in, restore and disconnect. The library holds one current user for
/// FlightNudge sign-in, Gmail import and Google Calendar, and keeps the options of one call at a time: a second call
/// while one runs replaces the first one's answer, which then never comes. So calls here run one after another.
@MainActor
final class GoogleSession {
    static let shared = GoogleSession()

    /// The permissions of the features connected now. Set by `AppShell`.
    var connectedScopes: () async -> [String] = { [] }
    private var last: Task<Void, Never>?

    /// Google's sign-in window. Asks again for what is already connected, since the new sign-in replaces the old one.
    /// `extraScopes` in the answer: the token can read more than the user's name and address.
    func signIn(adding scope: String? = nil, nonce: String? = nil, presenting: UIViewController? = nil) async -> (answer: GoogleAnswer, extraScopes: Bool) {
        guard GoogleConfig.configure() else { return (.refused(.notConfigured), false) }
        return await inTurn { [self] in
            guard let presenter = presenting ?? topController() else { return (.refused(.failed), false) }
            let scopes = googleScopes(adding: scope, connected: await connectedScopes())
            let answer: GoogleAnswer = await withCheckedContinuation { continuation in
                GIDSignIn.sharedInstance.signIn(
                    withPresenting: presenter, hint: nil, additionalScopes: scopes.isEmpty ? nil : scopes, nonce: nonce, claims: nil
                ) { result, error in
                    continuation.resume(returning: GoogleAnswer(result?.user, error))
                }
            }
            return (answer, !scopes.isEmpty)
        }
    }

    /// The current user with a fresh token. Never shows anything.
    func restore() async -> GoogleAnswer {
        guard GoogleConfig.configure() else { return .refused(.notConfigured) }
        return await inTurn { await Self.restoreNow() }
    }

    /// Ends Google's access for `email` once no feature uses it. The caller clears its own connection first. Does
    /// nothing offline or after another account took over; the user can remove it at myaccount.google.com.
    func revokeIfUnused(email: String) async {
        guard GoogleConfig.configure() else { return }
        await inTurn { [self] in
            guard await connectedScopes().isEmpty,
                  case .user(_, _, let current?, _) = await Self.restoreNow(),
                  current.caseInsensitiveCompare(email) == .orderedSame else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                GIDSignIn.sharedInstance.disconnect { _ in continuation.resume() }
            }
        }
    }

    private static func restoreNow() async -> GoogleAnswer {
        await withCheckedContinuation { continuation in
            if let user = GIDSignIn.sharedInstance.currentUser {
                user.refreshTokensIfNeeded { user, error in continuation.resume(returning: GoogleAnswer(user, error)) }
            } else {
                GIDSignIn.sharedInstance.restorePreviousSignIn { user, error in continuation.resume(returning: GoogleAnswer(user, error)) }
            }
        }
    }

    /// `work` must not call back into the session: it would wait for itself.
    private func inTurn<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let before = last
        let task = Task { @MainActor in
            await before?.value
            return await work()
        }
        last = Task { _ = await task.value }
        return await task.value
    }
}
