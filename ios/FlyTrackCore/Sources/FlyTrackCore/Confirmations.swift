import Foundation

// docs/UI_FRIENDLY_PASS.md 5: destructive actions ask first. Pure logic for the parts that depend on state.

/// What the "Sign out?" dialog warns about.
public enum SignOutWarning: String, Sendable, Equatable {
    /// A guest's flights are only on this phone: signing out loses them.
    case guestLosesFlights
    /// A Google account keeps the flights: sign in again to see them.
    case googleKeepsFlights
}

/// The sign-out warning for an account. Every account that is not Google is treated as a guest, so the dialog never
/// promises that flights are kept when they might not be.
public func signOutWarning(_ account: AccountKind) -> SignOutWarning {
    if case .google = account { return .googleKeepsFlights }
    return .guestLosesFlights
}
