import Foundation

// Pro tiers (docs/PRO_TIERS.md): the free plan follows `UserProfile.freeTrackingLimit` active flights at a time, Pro
// up to the anti-abuse cap. The server decides (`enforce_tracking_limit`, migration 40); the app only reads its answer.

/// The machine-readable `hint` of a `tracking_limit_reached` refusal (migration 40).
public enum TrackingLimitHint {
    /// The free plan's active-flight limit is reached: Pro lifts it.
    public static let freeLimit = "free_limit"
    /// The Pro anti-abuse cap is reached: only archiving helps.
    public static let abuseCap = "abuse_cap"
}

/// `tracking_quota()` (migration 40): how many active flights the caller may still add. Read only to stop a bulk add
/// (calendar "Track all", the banner's Track) at the free limit before searching.
public struct TrackingQuota: Hashable, Sendable {
    /// "free" or "pro" (`is_pro`: own plan, trip pass, lifetime grant or family).
    public var plan: String
    public var limit: Int
    public var active: Int
    public var remaining: Int
    /// Grandfathered: more active flights than the free limit allows.
    public var overLimit: Bool

    public static let planFree = "free"
    public static let planPro = "pro"

    public init(plan: String, limit: Int, active: Int, remaining: Int, overLimit: Bool) {
        self.plan = plan
        self.limit = limit
        self.active = active
        self.remaining = remaining
        self.overLimit = overLimit
    }

    public var isFree: Bool { plan == Self.planFree }
}

/// Reads a `tracking_quota()` answer. Nil when it is not the contract's object (an old server, a proxy page): the
/// caller then keeps the flow it had before the quota existed.
public func parseTrackingQuota(_ data: Data) -> TrackingQuota? {
    guard let o = JSON.object(from: data),
          let plan = JSON.string(o["plan"]),
          let limit = JSON.int(o["limit"]),
          let active = JSON.int(o["active"]) else { return nil }
    return TrackingQuota(
        plan: plan,
        limit: limit,
        active: max(0, active),
        remaining: max(0, JSON.int(o["remaining"]) ?? (limit - active)),
        overLimit: JSON.bool(o["over_limit"]) ?? (active > limit)
    )
}

/// The Track button's notice for a `tracking_limit_reached` refusal (docs/PRO_TIERS.md section 4).
/// `abuse_cap`, or a Pro profile: the archive-only notice (`proLimit` nil). Anything else (`free_limit`, or no hint
/// from an old server) on a profile that is not Pro: the free plan's limit, an upsell (`proLimit` non-nil).
/// `active` (the flights tracked here) keeps the archive notice from naming fewer flights than the user follows.
public func trackingLimitProblem(hint: String?, profile: UserProfile?, now: Date, active: Int = 0) -> TrackProblem {
    let pro = profile?.isPro(now: now) == true
    if hint != TrackingLimitHint.abuseCap && !pro {
        return .limitReached(limit: UserProfile.freeTrackingLimit, proLimit: UserProfile.proTrackingLimit)
    }
    // A family member is Pro on the server with a free `plan`: the hint says the cap is the Pro one.
    let cap = hint == TrackingLimitHint.abuseCap ? UserProfile.proTrackingLimit
        : (profile?.trackingLimit(now: now) ?? UserProfile.proTrackingLimit)
    return .limitReached(limit: max(cap, active), proLimit: nil)
}

extension TrackProblem {
    /// The free plan's limit: the notice offers Pro (unless crew mode hides upsells).
    public var offersPro: Bool {
        if case .limitReached(_, let proLimit) = self { return proLimit != nil }
        return false
    }
}
