import Foundation
import XCTest
@testable import FlyTrackCore

final class ApplePurchaseTests: XCTestCase {
    func testOnlySubscriptionsAndSingleFlightAreSubmitted() throws {
        let user = UUID()
        XCTAssertEqual(PlanKind.allCases.compactMap(\.subscriptionID), ["flightnudge_pro_yearly", "flightnudge_pro_monthly"])
        for product in ["flightnudge_pro_yearly", "flightnudge_pro_monthly", "flightnudge_single_flight"] {
            let request = try XCTUnwrap(ApplePurchase(id: .max, productID: product, accountToken: user, userID: user))
            let body = try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(request))
            XCTAssertEqual(body, ["platform": "apple", "transactionId": String(UInt64.max)])
        }
        for product in ["flightnudge_trip_pass", "flightnudge_gift_year", "unknown"] {
            XCTAssertNil(ApplePurchase(id: 12, productID: product, accountToken: user, userID: user))
        }
    }

    func testMissingOrForeignAccountFailsClosed() {
        let user = UUID()
        XCTAssertNil(ApplePurchase(id: 1, productID: BillingContract.productAnnual, accountToken: nil, userID: user))
        XCTAssertNil(ApplePurchase(id: 1, productID: BillingContract.productAnnual, accountToken: UUID(), userID: user))
    }

    func testWebPlanAndAppleReadinessDecodeIndependently() throws {
        let reply = try JSONDecoder().decode(AppleBillingResponse.self, from: Data(#"{"plan":"pro","appleBillingReady":false,"verified":false}"#.utf8))
        XCTAssertEqual(reply.plan, "pro")
        XCTAssertEqual(reply.appleBillingReady, false)
        XCTAssertEqual(reply.verified, false)
        XCTAssertTrue(reply.canRestoreWithoutStoreKit)
        for body in [#"{"plan":"free","appleBillingReady":false}"#, #"{"plan":"pro","appleBillingReady":true}"#, #"{"appleBillingReady":false}"#] {
            XCTAssertFalse(try JSONDecoder().decode(AppleBillingResponse.self, from: Data(body.utf8)).canRestoreWithoutStoreKit)
        }
    }

    func testOldServerCannotEnablePurchaseOrFinishTransaction() throws {
        let old = try JSONDecoder().decode(AppleBillingResponse.self, from: Data(#"{"plan":"pro"}"#.utf8))
        XCTAssertFalse(old.canRestoreWithoutStoreKit)
        XCTAssertTrue(old.storeKitUnavailable)
        XCTAssertFalse(old.canSell)
        XCTAssertNil(old.appleBillingReady)
        XCTAssertNil(old.verified)
    }

    func testRestoreAndSalesAreIndependent() throws {
        for (sales, verifier, canSell, unavailable) in [(true, true, true, false), (true, false, false, true), (false, true, false, false), (false, false, false, true)] {
            let body = try JSONSerialization.data(withJSONObject: ["appleBillingReady":sales, "appleVerificationReady":verifier])
            let status = try JSONDecoder().decode(AppleBillingResponse.self, from: body)
            XCTAssertEqual(status.canSell, canSell)
            XCTAssertEqual(status.storeKitUnavailable, unavailable)
        }
    }
}
