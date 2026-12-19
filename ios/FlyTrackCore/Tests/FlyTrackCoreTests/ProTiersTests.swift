import Foundation
import XCTest
@testable import FlyTrackCore

/// Pro tiers (docs/PRO_TIERS.md): the free plan's limit of 5 live flights per month, the Pro anti-abuse cap of 300, and the
/// `tracking_quota()` contract. The server decides; these check how the app reads its answers.
final class ProTiersTests: XCTestCase {
    private let now = parseInstant("2026-12-01T04:00:00Z")!
    private let free = UserProfile(id: "u", displayName: nil, plan: .free, proUntil: nil)
    /// The owner's manual lifetime Pro: `plan pro`, no end.
    private let lifetime = UserProfile(id: "u", displayName: nil, plan: .pro, proUntil: nil)

    func testLimits() {
        XCTAssertEqual(UserProfile.freeTrackingLimit, 5)
        XCTAssertEqual(UserProfile.proTrackingLimit, 300)
        XCTAssertEqual(free.trackingLimit(now: now), 5)
        XCTAssertEqual(lifetime.trackingLimit(now: now), 300)
        let tripPass = UserProfile(id: "u", displayName: nil, plan: .pro, proUntil: now.addingTimeInterval(86_400))
        XCTAssertEqual(tripPass.trackingLimit(now: now), 300)
        XCTAssertEqual(tripPass.trackingLimit(now: now.addingTimeInterval(2 * 86_400)), 5, "after the pass: free again")
    }

    func testParseTrackingQuota() throws {
        let q = try XCTUnwrap(parseTrackingQuota(Data(#"{"plan":"free","limit":5,"active":3,"remaining":2,"over_limit":false}"#.utf8)))
        XCTAssertEqual(q, TrackingQuota(plan: "free", limit: 5, active: 3, remaining: 2, overLimit: false))
        XCTAssertTrue(q.isFree)

        let grandfathered = try XCTUnwrap(parseTrackingQuota(Data(#"{"plan":"free","limit":5,"active":7,"remaining":0,"over_limit":true}"#.utf8)))
        XCTAssertEqual(grandfathered.remaining, 0)
        XCTAssertTrue(grandfathered.overLimit)

        let pro = try XCTUnwrap(parseTrackingQuota(Data(#"{"plan":"pro","limit":300,"active":12,"remaining":288,"over_limit":false}"#.utf8)))
        XCTAssertFalse(pro.isFree)

        // Missing optional fields are derived; a negative count never goes below zero.
        let derived = try XCTUnwrap(parseTrackingQuota(Data(#"{"plan":"free","limit":5,"active":6}"#.utf8)))
        XCTAssertEqual(derived.remaining, 0)
        XCTAssertTrue(derived.overLimit)

        XCTAssertNil(parseTrackingQuota(Data(#"{"error":"not_found"}"#.utf8)), "an old server: unknown")
        XCTAssertNil(parseTrackingQuota(Data("[]".utf8)))
        XCTAssertNil(parseTrackingQuota(Data("<html>".utf8)))
    }

    func testTrackingLimitProblem() {
        // The free plan's limit: an upsell (proLimit set), naming 1.
        XCTAssertEqual(trackingLimitProblem(hint: TrackingLimitHint.freeLimit, profile: free, now: now),
                       .limitReached(limit: 5, proLimit: 300))
        XCTAssertEqual(trackingLimitProblem(hint: TrackingLimitHint.freeLimit, profile: nil, now: now),
                       .limitReached(limit: 5, proLimit: 300))
        XCTAssertEqual(trackingLimitProblem(hint: nil, profile: free, now: now), .limitReached(limit: 5, proLimit: 300))
        // The anti-abuse cap: archive only, whatever the profile says (a family member has a free own plan).
        XCTAssertEqual(trackingLimitProblem(hint: TrackingLimitHint.abuseCap, profile: free, now: now),
                       .limitReached(limit: 300, proLimit: nil))
        XCTAssertEqual(trackingLimitProblem(hint: TrackingLimitHint.abuseCap, profile: nil, now: now),
                       .limitReached(limit: 300, proLimit: nil))
        // Pro (the owner's lifetime grant included): never an upsell.
        XCTAssertEqual(trackingLimitProblem(hint: nil, profile: lifetime, now: now), .limitReached(limit: 300, proLimit: nil))
        XCTAssertEqual(trackingLimitProblem(hint: TrackingLimitHint.abuseCap, profile: lifetime, now: now, active: 312),
                       .limitReached(limit: 312, proLimit: nil), "never names fewer flights than the user follows")
        XCTAssertTrue(TrackProblem.limitReached(limit: 5, proLimit: 300).offersPro)
        XCTAssertFalse(TrackProblem.limitReached(limit: 300, proLimit: nil).offersPro)
        XCTAssertFalse(TrackProblem.offline.offersPro)
    }

    func testHintsMatchTheServerContract() {
        // supabase/migrations/20261202000040_pro_tiers.sql: hint = case when v_pro then 'abuse_cap' else 'free_limit' end
        XCTAssertEqual(TrackingLimitHint.freeLimit, "free_limit")
        XCTAssertEqual(TrackingLimitHint.abuseCap, "abuse_cap")
        XCTAssertEqual(TrackingQuota.planFree, "free")
        XCTAssertEqual(TrackingQuota.planPro, "pro")
    }
}
