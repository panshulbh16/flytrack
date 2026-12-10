import Foundation

// docs/UI_FRIENDLY_PASS.md 5: destructive actions ask first. Pure logic for the parts that depend on state.

/// What the "Sign out?" dialog warns about.
public enum SignOutWarning: String, Sendable, Equatable {
    /// A guest's flights are only on this account: signing out loses them. Guests get no Sign out button
    /// (docs/ACCOUNTS_RELEASE_SPEC.md A.8); kept so the dialog never promises too much if one is reached.
    case guestLosesFlights
    /// An Apple or Google account keeps the flights: sign in again to see them.
    case linkedKeepsFlights
}

/// The sign-out warning for an account. Every account that is not saved is treated as a guest, so the dialog never
/// promises that flights are kept when they might not be.
public func signOutWarning(_ account: AccountKind) -> SignOutWarning {
    isLinked(account) ? .linkedKeepsFlights : .guestLosesFlights
}
