import Foundation

/// `POST sync-entitlement`: the server reconciles verified purchases for the caller.
@MainActor
public protocol EntitlementSyncing: AnyObject {
    func syncEntitlement() async -> ActionResult
}

@MainActor
public protocol ProStateProviding: AnyObject {
    func proState() async -> ProState
}

/// Pro for the whole app: the server profile plus any legacy store snapshot
/// right after a purchase. Purchase and restore always end with `sync-entitlement` and a profile refresh.
@MainActor
public final class ProService: ProStateProviding {
    private let billing: BillingGateway
    private let profiles: ProfileRepository
    private let auth: AuthRepository
    private let sync: EntitlementSyncing
    private let clock: FlyClock
    private let family: FamilyGrantProviding?

    public init(
        billing: BillingGateway, profiles: ProfileRepository, auth: AuthRepository, sync: EntitlementSyncing, clock: FlyClock,
        family: FamilyGrantProviding? = nil
    ) {
        self.billing = billing
        self.profiles = profiles
        self.auth = auth
        self.sync = sync
        self.clock = clock
        self.family = family
    }

    public var isBillingAvailable: Bool { billing.isAvailable }

    public func proState() async -> ProState {
        let userId: String?
        if case .signedIn(let id, _, _) = await auth.session() { userId = id } else { userId = nil }
        let profile = await profiles.profile()
        let store = await billing.storeEntitlement()
        // These reads suspend; a sign-in switch must not publish the previous account's entitlement.
        guard case .signedIn(let currentId, _, _) = await auth.session(), currentId == userId else { return .free }
        return EntitlementRules.resolve(profile: profile, store: store, currentUserId: userId, now: clock.now(), family: family?.familyGrant())
    }

    /// Bind purchases to the active Supabase account.
    public func identifyCurrentUser() async {
        guard billing.isAvailable, case .signedIn(let id, _, _) = await auth.session() else { return }
        await billing.identify(userId: id)
    }

    public func loadOffer() async -> OfferResult { await billing.loadOffer() }

    /// A failed sync is not an error for the user: the webhook catches up.
    public func purchase(_ plan: PlanKind) async -> PurchaseOutcome {
        await identifyCurrentUser()
        let outcome = await billing.purchase(plan)
        if outcome == .purchased { _ = await syncEntitlement() }
        return outcome
    }

    public func restore() async -> RestoreOutcome {
        await identifyCurrentUser()
        guard case .signedIn(let owner, _, _) = await auth.session() else { return .notAvailable }
        let outcome = await billing.restore()
        guard case .signedIn(let active, _, _) = await auth.session(), active == owner else { return .failed("account changed") }
        if outcome == .accountActive {
            // Legacy servers can confirm existing access, but cannot validate Apple receipts.
            guard await profiles.refresh().isSuccess,
                  let account = await profiles.profile(), account.id == owner, account.isPro(now: clock.now()),
                  case .signedIn(let current, _, _) = await auth.session(), current == owner else {
                return .verificationUnavailable
            }
            return .accountActive
        }
        if case .restored = outcome {
            switch await syncEntitlement() {
            case .success: break
            case .offline: return .offline
            default: return .failed("restore verification unavailable")
            }
        }
        return outcome
    }

    /// `sync-entitlement`, then a profile refresh so the cache (and every screen) sees the new plan. Without the
    /// backend the profile is still refreshed.
    public func syncEntitlement() async -> ActionResult {
        switch await auth.ensureSignedIn() {
        case .success: break
        case .offline: return .offline
        case .notConfigured: return .notConfigured
        case .identityInUse, .failed: return .failed("sign-in")
        }
        guard case .signedIn(let userId, _, _) = await auth.session() else { return .failed("sign-in") }
        let synced = await sync.syncEntitlement()
        guard case .signedIn(let currentId, _, _) = await auth.session(), currentId == userId else { return .failed("account changed") }
        let refreshed = await profiles.refresh()
        return synced.isSuccess ? refreshed : synced
    }
}

