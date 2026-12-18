package app.flytrack.feature.billing

import android.content.Context
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClient.BillingResponseCode as Code
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.ConsumeParams
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicReference

internal class PlayFailure(val code: Int) : Exception() {
    val offline = code == Code.SERVICE_DISCONNECTED || code == Code.SERVICE_UNAVAILABLE || code == Code.NETWORK_ERROR
}

internal class PlayOffer(val details: ProductDetails, val token: String, val price: StorePrice)

/** One application-scoped connection. Never reuse ProductDetails from a prior checkout. */
internal class PlayStore(context: Context, private val onUnsolicitedPurchase: () -> Unit) {
    private val connecting = Mutex()
    private val buyer = AtomicReference<CompletableDeferred<Pair<BillingResult, List<Purchase>>>?>(null)
    private val client = BillingClient.newBuilder(context)
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .enableAutoServiceReconnection()
        .setListener { result, purchases ->
            if (buyer.get()?.complete(result to purchases.orEmpty()) != true && result.responseCode == Code.OK) {
                onUnsolicitedPurchase()
            }
        }.build()

    private fun BillingResult.requireSuccess() {
        if (responseCode != Code.OK) throw PlayFailure(responseCode)
    }

    private suspend fun <T : Any> CompletableDeferred<T>.response(): T =
        withTimeoutOrNull(15_000) { await() } ?: throw PlayFailure(Code.SERVICE_UNAVAILABLE)

    private suspend fun connect() = connecting.withLock {
        if (!client.isReady) {
            val ready = CompletableDeferred<BillingResult>()
            client.startConnection(object : BillingClientStateListener {
                override fun onBillingSetupFinished(result: BillingResult) { ready.complete(result) }
                override fun onBillingServiceDisconnected() {
                    ready.completeExceptionally(PlayFailure(Code.SERVICE_DISCONNECTED))
                }
            })
            ready.response().requireSuccess()
        }
    }

    suspend fun offers(type: String, ids: List<String>): List<PlayOffer> {
        connect()
        val request = QueryProductDetailsParams.newBuilder().setProductList(ids.map {
            QueryProductDetailsParams.Product.newBuilder().setProductId(it).setProductType(type).build()
        }).build()
        val reply = CompletableDeferred<Pair<BillingResult, List<ProductDetails>>>()
        client.queryProductDetailsAsync(request) { result, products -> reply.complete(result to products.productDetailsList) }
        val (result, products) = reply.response()
        result.requireSuccess()
        return products.filter { it.productId in ids && it.productType == type }.mapNotNull { it.offer() }
    }

    private fun ProductDetails.offer(): PlayOffer? {
        if (productId == BillingContract.PRODUCT_SINGLE_FLIGHT) {
            val option = oneTimePurchaseOfferDetailsList?.singleOrNull {
                it.purchaseOptionId == "single-flight" && it.offerId == null
            } ?: return null
            return PlayOffer(this, option.offerToken ?: return null, StorePrice(
                option.formattedPrice, option.priceAmountMicros, option.priceCurrencyCode,
            ))
        }
        val basePlan = when (productId) {
            BillingContract.PRODUCT_ANNUAL -> "yearly"
            BillingContract.PRODUCT_MONTHLY -> "monthly"
            else -> return null
        }
        val offer = subscriptionOfferDetails?.singleOrNull { it.basePlanId == basePlan && it.offerId == null }
            ?: return null
        val price = offer.pricingPhases.pricingPhaseList.singleOrNull() ?: return null
        return PlayOffer(this, offer.offerToken, StorePrice(price.formattedPrice, price.priceAmountMicros, price.priceCurrencyCode))
    }

    suspend fun buy(host: PurchaseHost, offer: PlayOffer, account: String, stillSignedIn: () -> Boolean): Purchase? =
        withContext(Dispatchers.Main.immediate) {
            val product = BillingFlowParams.ProductDetailsParams.newBuilder()
                .setProductDetails(offer.details).setOfferToken(offer.token).build()
            val params = BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(product))
                .setObfuscatedAccountId(account).build()
            val reply = CompletableDeferred<Pair<BillingResult, List<Purchase>>>()
            if (!stillSignedIn() || !buyer.compareAndSet(null, reply)) throw PlayFailure(Code.ERROR)
            try {
                client.launchBillingFlow(host.activity, params).requireSuccess()
                val (result, purchases) = withTimeoutOrNull(300_000) { reply.await() } ?: return@withContext null
                result.requireSuccess()
                purchases.singleOrNull {
                    it.products.singleOrNull() == offer.details.productId &&
                        it.accountIdentifiers?.obfuscatedAccountId == account
                }
            } finally {
                buyer.compareAndSet(reply, null)
            }
        }

    suspend fun owned(type: String): List<Purchase> {
        connect()
        val reply = CompletableDeferred<Pair<BillingResult, List<Purchase>>>()
        client.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build()) { result, purchases ->
            reply.complete(result to purchases)
        }
        val (result, purchases) = reply.response()
        result.requireSuccess()
        return purchases
    }

    suspend fun settle(token: String, settlement: Settlement) {
        val reply = CompletableDeferred<BillingResult>()
        when (settlement) {
            Settlement.ALREADY_ACKNOWLEDGED -> return
            Settlement.ACKNOWLEDGE -> client.acknowledgePurchase(
                AcknowledgePurchaseParams.newBuilder().setPurchaseToken(token).build(),
            ) { reply.complete(it) }
            Settlement.CONSUME -> client.consumeAsync(
                ConsumeParams.newBuilder().setPurchaseToken(token).build(),
            ) { result, _ -> reply.complete(result) }
        }
        reply.response().requireSuccess()
    }
}
