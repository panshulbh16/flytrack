import Foundation

/// The server verifies the actual product, owner, environment and transaction with Apple.
/// No client-controlled price, account, expiry or plan is accepted as proof of payment.
public struct ApplePurchase: Encodable, Sendable {
    public let platform = "apple"
    public let transactionId: String

    public init?(id: UInt64, productID: String, accountToken: UUID?, userID: UUID) {
        guard id != 0, accountToken == userID,
              productID == BillingContract.productSingleFlight ||
              PlanKind.allCases.contains(where: { $0.subscriptionID == productID }) else { return nil }
        transactionId = String(id)
    }
}

public struct AppleBillingResponse: Decodable, Sendable {
    public let plan: String?
    public let appleBillingReady: Bool?
    public let appleVerificationReady: Bool?
    // A legacy entitlement response has no Apple verifier. Never prompt for a
    // StoreKit sync or submit a purchase to that endpoint.
    public var storeKitUnavailable: Bool { (appleVerificationReady ?? appleBillingReady) != true }
    public var canSell: Bool { appleBillingReady == true && !storeKitUnavailable }
    public let verified: Bool?

    /// A server plan can restore account access, but never verifies a StoreKit transaction.
    public var canRestoreWithoutStoreKit: Bool {
        (appleVerificationReady ?? appleBillingReady) == false && plan == "pro"
    }
}
