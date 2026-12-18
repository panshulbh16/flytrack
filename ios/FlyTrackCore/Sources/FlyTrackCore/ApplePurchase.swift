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
    public var storeKitUnavailable: Bool { (appleVerificationReady ?? appleBillingReady) == false }
    public let verified: Bool?

    /// A server plan can restore account access, but never verifies a StoreKit transaction.
    public var canRestoreWithoutStoreKit: Bool {
        storeKitUnavailable && plan == "pro"
    }
}
