package app.flytrack.feature.gift

import app.flytrack.feature.billing.BillingGateway
import app.flytrack.feature.billing.PurchaseHost
import app.flytrack.feature.billing.StorePrice
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import javax.inject.Inject
import javax.inject.Singleton

/** Enable only once new gift purchases have a store catalog and a server verifier. */
internal const val GIFT_SALES_ENABLED = false

/** One gift product as the store sells it; [price] is the store's own text. */
data class GiftOption(val product: GiftProduct, val price: StorePrice)

sealed interface GiftOfferResult {
    /** Sorted year, then trip. */
    data class Available(val options: List<GiftOption>) : GiftOfferResult

    /** Gift sales unavailable. */
    data object NotAvailable : GiftOfferResult
    data object Offline : GiftOfferResult
    data class Failed(val message: String?) : GiftOfferResult
}

sealed interface GiftPurchaseOutcome {
    /** Paid; the code arrives through the billing backend (`my_gifts()`). */
    data class Purchased(val transactionId: String?) : GiftPurchaseOutcome
    data object Cancelled : GiftPurchaseOutcome

    /** Slow payment (UPI collect): the code appears in "My gifts" once Play completes it. */
    data object Pending : GiftPurchaseOutcome
    data object NotAvailable : GiftPurchaseOutcome
    data object Offline : GiftPurchaseOutcome
    data class Failed(val message: String?) : GiftPurchaseOutcome
}

/**
 * The gift products in the store. They are consumables outside the `default` offering and outside the
 * `pro` entitlement, so they are fetched by product id rather than through [BillingGateway]'s offering.
 */
interface GiftStore {
    val isAvailable: Boolean
    suspend fun loadOptions(): GiftOfferResult
    suspend fun purchase(host: PurchaseHost, product: GiftProduct): GiftPurchaseOutcome
}

class NoopGiftStore @Inject constructor() : GiftStore {
    override val isAvailable: Boolean = false
    override suspend fun loadOptions(): GiftOfferResult = GiftOfferResult.NotAvailable
    override suspend fun purchase(host: PurchaseHost, product: GiftProduct): GiftPurchaseOutcome = GiftPurchaseOutcome.NotAvailable
}

@Module
@InstallIn(SingletonComponent::class)
object GiftStoreModule {
    // No Play gift catalog or receipt verifier is configured. Existing codes remain redeemable.
    @Provides
    @Singleton
    fun provideGiftStore(noop: NoopGiftStore): GiftStore = noop
}
