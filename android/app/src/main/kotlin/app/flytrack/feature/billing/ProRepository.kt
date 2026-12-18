package app.flytrack.feature.billing

import app.flytrack.core.result.ActionResult
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.ProfileRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.data.repo.toActionResult
import app.flytrack.di.IoDispatcher
import app.flytrack.feature.social.FamilyGrant
import app.flytrack.feature.social.NoSocialStore
import app.flytrack.feature.social.SocialStore
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.withContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes

/**
 * Pro for the whole app: the server profile (`plan`, `pro_until`, `trial_flight_id`) combined with
 * the store's CustomerInfo for an optimistic "you're Pro" right after a purchase. It also runs the
 * purchase and restore flows, which always end with `sync-entitlement` and a profile refresh.
 */
@Singleton
class ProRepository @Inject constructor(
    private val billing: BillingGateway,
    private val profiles: ProfileRepository,
    private val auth: AuthRepository,
    private val sync: EntitlementSyncing,
    private val clock: Clock,
    @IoDispatcher private val io: CoroutineDispatcher,
    private val social: SocialStore = NoSocialStore,
) {
    val isBillingAvailable: Boolean get() = billing.isAvailable

    /** Configures the store SDK and starts following the signed-in user. Idempotent. */
    fun start() = billing.start()

    suspend fun reconcilePurchases() = billing.syncPurchases()

    /** Re-evaluated whenever the profile or CustomerInfo changes, and every minute so expiries apply. */
    fun observe(tick: Duration = 1.minutes): Flow<ProState> = combine(
        profiles.observeProfile(),
        billing.storeEntitlement,
        auth.session,
        social.familyGrants,
        ticker(tick),
    ) { profile, store, session, families, _ ->
        val userId = (session as? SessionState.SignedIn)?.userId
        EntitlementRules.resolve(profile, store, userId, clock.now(), userId?.let(families::get))
    }.distinctUntilChanged()

    suspend fun loadOffer(): OfferResult = billing.loadOffer()

    /** Buys [plan]; on success the server is asked to refresh the profile. A failed sync is not an error for the user. */
    suspend fun purchase(host: PurchaseHost, plan: PlanKind): PurchaseOutcome {
        // A second subscription product (or a trip pass) on top of an active subscription would be
        // billed in addition to it; Play does not stop that across different products.
        if (observe().first().subscriptionActive) return PurchaseOutcome.AlreadyOwned
        val outcome = billing.purchase(host, plan)
        if (outcome == PurchaseOutcome.Purchased) syncEntitlement()
        return outcome
    }

    suspend fun restore(): RestoreOutcome {
        val outcome = billing.restore()
        if (outcome is RestoreOutcome.Restored) syncEntitlement()
        return outcome
    }

    /**
     * `POST sync-entitlement`, then a profile refresh so Room (and every screen) sees the new plan.
     * Without the backend the profile is still refreshed; the billing backend catches up later.
     */
    suspend fun syncEntitlement(): ActionResult = withContext(io) {
        val signedIn = auth.ensureSignedIn().toActionResult()
        if (signedIn != ActionResult.Success) return@withContext signedIn
        // A response belongs to the account that requested it, even if sign-in changes during the request.
        val userId = auth.currentUserId ?: return@withContext ActionResult.Failed("sign-in")
        val response = sync.syncEntitlement()
        if (auth.currentUserId != userId) return@withContext ActionResult.Failed("account changed")
        val synced = response.result
        if (synced == ActionResult.Success) {
            social.setFamilyGrant(userId, response.family?.let { FamilyGrant(userId, it.ownerName) })
            if (auth.currentUserId != userId) return@withContext ActionResult.Failed("account changed")
        }
        val refreshed = profiles.refresh()
        if (synced == ActionResult.Success) refreshed else synced
    }

    private fun ticker(period: Duration): Flow<Unit> = flow {
        while (true) {
            emit(Unit)
            delay(period)
        }
    }
}
