import AuthenticationServices
import CryptoKit
import FlyTrackCore
import Foundation
import Security
import SwiftUI

// Sign in with Apple for "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.3.2). Apple's system button and sheet;
// the identity token goes to Supabase (link or sign-in) with the raw nonce, the authorization code to `apple-token`
// so the server can revoke the token when the account is deleted. Only the email scope: no name is ever stored.

/// The nonce of one Apple request: Apple gets its SHA-256, Supabase the raw value, so a stolen token cannot be replayed.
enum AppleNonce {
    /// 32 random bytes as 64 lowercase hex characters.
    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // The system generator is also cryptographically secure on Apple platforms.
            bytes = (0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max) }
        }
        return hex(bytes)
    }

    /// Lowercase hex SHA-256 of the UTF-8 text.
    static func sha256(_ raw: String) -> String {
        hex(Array(SHA256.hash(data: Data(raw.utf8))))
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// What the Apple sheet handed back.
enum AppleSignInOutcome: Sendable {
    case credential(ProviderCredential)
    case cancelled
    case missingCredential
    case failed
}

/// Maps the system button's result. `nonce` is the raw nonce whose hash went into the request.
@MainActor
func appleSignInOutcome(_ result: Result<ASAuthorization, any Error>, nonce: String) -> AppleSignInOutcome {
    switch result {
    case .success(let authorization):
        guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = apple.identityToken,
              let token = String(data: tokenData, encoding: .utf8), !token.isEmpty,
              !nonce.isEmpty
        else { return .missingCredential }
        let code = apple.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        return .credential(ProviderCredential(provider: .apple, idToken: token, nonce: nonce, authorizationCode: code))
    case .failure(let error):
        if let error = error as? ASAuthorizationError, error.code == .canceled { return .cancelled }
        return .failed
    }
}

/// "Continue with Apple": the system button, black on light and white on dark, 50 pt high with 12 pt corners. It keeps
/// its system VoiceOver label.
struct AppleSaveButton: View {
    let store: SaveAccountStore
    @Environment(\.colorScheme) private var colorScheme
    /// Generated just before each request and kept until its answer.
    @State private var rawNonce = ""

    var body: some View {
        SignInWithAppleButton(.continue) { request in
            let raw = AppleNonce.random()
            rawNonce = raw
            request.requestedScopes = [.email]
            request.nonce = AppleNonce.sha256(raw)
            store.appleRequested()
        } onCompletion: { result in
            let outcome = appleSignInOutcome(result, nonce: rawNonce)
            Task { await store.appleFinished(outcome) }
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .disabled(store.state.isBusy)
        // A new color scheme rebuilds the button with the matching style.
        .id(colorScheme)
    }
}
