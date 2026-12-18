package app.flytrack.feature.billing

import android.content.Context
import app.flytrack.core.result.ActionResult
import app.flytrack.core.result.AuthResult
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.ProfileRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.di.ApplicationScope
import com.android.billingclient.api.BillingClient.BillingResponseCode as Code
import com.android.billingclient.api.BillingClient.ProductType
import com.android.billingclient.api.Purchase
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Inject
import javax.inject.Singleton

/** Play supplies offers and purchase tokens. Only the signed-in backend grants access. */
@Singleton
class PlayBilling @Inject constructor(
    @ApplicationContext context: Context,
    @ApplicationScope private val scope: CoroutineScope,
    private val auth: AuthRepository,
    private val receipts: PlayReceipts,
    private val profiles: ProfileRepository,
) : BillingGateway {
    private val store = PlayStore(context) { scope.launch { syncPurchases() } }
    private val started = AtomicBoolean()
    private val processing = Mutex()
    private val inCheckout = AtomicBoolean()
    private val plans = mapOf(
        PlanKind.ANNUAL to BillingContract.PRODUCT_ANNUAL,
        PlanKind.MONTHLY to BillingContract.PRODUCT_MONTHLY,
    )
    override val isAvailable = true
    override val storeEntitlement: StateFlow<StoreEntitlement?> = MutableStateFlow(null)

    override fun start() {
        if (!started.compareAndSet(false, true)) return
        scope.launch {
            auth.session.map { (it as? SessionState.SignedIn)?.userId }.distinctUntilChanged().collect {
                if (it != null) syncPurchases()
            }
        }
    }

    override suspend fun loadOffer(): OfferResult = try {
        val status = receipts.status()
        when {
            status.result == ActionResult.Offline -> OfferResult.Offline
            !status.ready -> OfferResult.NotAvailable
            else -> {
                val offers = store.offers(ProductType.SUBS, plans.values.toList())
                val options = plans.mapNotNull { (plan, id) ->
                    offers.singleOrNull { it.details.productId == id }?.let { PlanOption(plan, id, it.price) }
                }
                if (options.isEmpty()) OfferResult.NotAvailable else OfferResult.Available(options)
            }
        }
    } catch (e: CancellationException) {
        throw e
    } catch (e: PlayFailure) {
        if (e.offline) OfferResult.Offline else OfferResult.NotAvailable
    } catch (_: Exception) {
        OfferResult.Failed("Play catalog")
    }

    override suspend fun singleFlightPrice(): StorePrice? = try {
        if (!receipts.status().ready) null
        else store.offers(ProductType.INAPP, listOf(BillingContract.PRODUCT_SINGLE_FLIGHT)).singleOrNull()?.price
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    override suspend fun purchase(host: PurchaseHost, plan: PlanKind): PurchaseOutcome {
        val product = plans[plan] ?: return PurchaseOutcome.NotAvailable
        return checkout(host, product, auth.currentUserId, null)
    }

    override suspend fun purchaseSingleFlight(host: PurchaseHost, owner: String, displayedPrice: String) =
        checkout(host, BillingContract.PRODUCT_SINGLE_FLIGHT, owner, displayedPrice)

    private suspend fun checkout(host: PurchaseHost, product: String, owner: String?, price: String?): PurchaseOutcome {
        if (owner == null || !inCheckout.compareAndSet(false, true)) return PurchaseOutcome.NotAvailable
        return try {
            when (auth.ensureSignedIn()) {
                AuthResult.Success -> Unit
                AuthResult.Offline -> return PurchaseOutcome.Offline
                else -> return PurchaseOutcome.NotAvailable
            }
            if (auth.currentUserId != owner) return PurchaseOutcome.NotAvailable
            val status = receipts.status()
            if (!status.ready) return PurchaseOutcome.NotAvailable
            if (status.hasPro) return PurchaseOutcome.AlreadyOwned
            val type = if (product == BillingContract.PRODUCT_SINGLE_FLIGHT) ProductType.INAPP else ProductType.SUBS
            val offer = store.offers(type, listOf(product)).singleOrNull() ?: return PurchaseOutcome.NotAvailable
            if (price != null && offer.price.formatted != price) return PurchaseOutcome.NotAvailable
            val purchase = store.buy(host, offer, playAccountId(owner)) { auth.currentUserId == owner }
                ?: return PurchaseOutcome.Pending
            processing.withLock {
                if (process(owner, purchase)) PurchaseOutcome.Purchased else PurchaseOutcome.Pending
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: PlayFailure) {
            when {
                e.code == Code.USER_CANCELED -> PurchaseOutcome.Cancelled
                e.code == Code.ITEM_ALREADY_OWNED -> PurchaseOutcome.AlreadyOwned
                e.offline -> PurchaseOutcome.Offline
                else -> PurchaseOutcome.Failed("Play checkout")
            }
        } catch (_: Exception) {
            PurchaseOutcome.Failed("Play checkout")
        } finally {
            inCheckout.set(false)
        }
    }

    private suspend fun process(owner: String, purchase: Purchase): Boolean {
        val product = purchase.products.singleOrNull() ?: return false
        if (product !in plans.values && product != BillingContract.PRODUCT_SINGLE_FLIGHT) return false
        if (purchase.purchaseState != Purchase.PurchaseState.PURCHASED || purchase.quantity != 1) return false
        val account = purchase.accountIdentifiers?.obfuscatedAccountId
        if (auth.currentUserId != owner || account != playAccountId(owner)) return false
        val receipt = receipts.verify(product, purchase.purchaseToken)
        val action = settlement(product, account, auth.currentUserId, purchase.isAcknowledged, receipt) ?: return false
        store.settle(purchase.purchaseToken, action)
        return auth.currentUserId == owner
    }

    override suspend fun restore(): RestoreOutcome {
        val owner = auth.currentUserId ?: return RestoreOutcome.NotAvailable
        return try {
            val complete = reconcile(owner)
            if (auth.currentUserId != owner) return RestoreOutcome.Failed("account changed")
            val status = receipts.status()
            when {
                auth.currentUserId != owner -> RestoreOutcome.Failed("account changed")
                status.result == ActionResult.Offline -> RestoreOutcome.Offline
                status.result != ActionResult.Success -> RestoreOutcome.Failed("server status")
                // A web purchase can restore even if the device does not have Play installed.
                status.hasPro -> RestoreOutcome.Restored(true)
                !complete -> RestoreOutcome.Failed("Play restore incomplete")
                else -> RestoreOutcome.Restored(false)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            RestoreOutcome.Failed("store restore")
        }
    }

    private suspend fun reconcile(owner: String): Boolean = processing.withLock {
        var complete = true
        for (type in listOf(ProductType.SUBS, ProductType.INAPP)) {
            if (auth.currentUserId != owner) return@withLock false
            try {
                for (purchase in store.owned(type)) {
                    if (purchase.accountIdentifiers?.obfuscatedAccountId != playAccountId(owner)) continue
                    if (purchase.purchaseState == Purchase.PurchaseState.PENDING) continue
                    if (!process(owner, purchase)) complete = false
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                complete = false
            }
        }
        complete
    }

    override suspend fun syncPurchases() {
        if (inCheckout.get()) return
        val user = auth.currentUserId ?: return
        try {
            reconcile(user)
            if (auth.currentUserId == user) profiles.refresh()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Play redelivers unacknowledged purchases on the next foreground sync or restore.
        }
    }
}
