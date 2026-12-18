package app.flytrack.feature.billing

import android.app.Activity
import kotlinx.coroutines.flow.StateFlow

/** TRIP_PASS remains for historical grants. A new single-flight credit is never a Pro plan. */
enum class PlanKind { ANNUAL, MONTHLY, TRIP_PASS }

/**
 * A price from the store. [formatted] is the store's own text ("₹4,999.00") and is what the UI
 * shows; the micros are only for derived figures (per-month price, saving).
 */
data class StorePrice(val formatted: String, val amountMicros: Long, val currencyCode: String)

/** One store subscription. */
data class PlanOption(val kind: PlanKind, val productId: String, val price: StorePrice)

/** Result of loading the subscription catalog. */
sealed interface OfferResult {
    /** At least one plan exists. Sorted annual, then monthly. */
    data class Available(val plans: List<PlanOption>) : OfferResult

    /** Local staging, or the store has no products yet: "Pro coming soon". */
    data object NotAvailable : OfferResult

    data object Offline : OfferResult

    /** [message] is technical English for logs. */
    data class Failed(val message: String?) : OfferResult
}

sealed interface PurchaseOutcome {
    data object Purchased : PurchaseOutcome
    data object Cancelled : PurchaseOutcome

    /** Slow payment (UPI collect, cash): verify after Play completes payment. */
    data object Pending : PurchaseOutcome

    /** The Play account already owns this subscription (maybe under another FlightNudge user): offer restore. */
    data object AlreadyOwned : PurchaseOutcome
    data object NotAvailable : PurchaseOutcome
    data object Offline : PurchaseOutcome
    data class Failed(val message: String?) : PurchaseOutcome
}

sealed interface RestoreOutcome {
    /** [hasPro]: the restored purchases grant Pro (subscription or a trip pass still running). */
    data class Restored(val hasPro: Boolean) : RestoreOutcome
    data object NotAvailable : RestoreOutcome
    data object Offline : RestoreOutcome
    data class Failed(val message: String?) : RestoreOutcome
}

/**
 * What a purchase needs from the screen: Google Play Billing shows its sheet over an Activity.
 * An interface so ViewModels can be tested without an Activity.
 */
interface PurchaseHost {
    val activity: Activity
}

class ActivityPurchaseHost(override val activity: Activity) : PurchaseHost

/** Native Play checkout and fail-closed local staging. */
interface BillingGateway {
    /** False in local staging: every command returns its NotAvailable result. */
    val isAvailable: Boolean

    /** Optional store snapshot. Play leaves this null and relies on the verified server profile. */
    val storeEntitlement: StateFlow<StoreEntitlement?>

    /** Configures the SDK and keeps its user equal to the Supabase user. Idempotent; returns immediately. */
    fun start()

    suspend fun loadOffer(): OfferResult
    suspend fun purchase(host: PurchaseHost, plan: PlanKind): PurchaseOutcome
    suspend fun singleFlightPrice(): StorePrice? = null
    suspend fun purchaseSingleFlight(host: PurchaseHost, owner: String, displayedPrice: String): PurchaseOutcome =
        PurchaseOutcome.NotAvailable
    suspend fun restore(): RestoreOutcome

    /** Reconcile only receipts belonging to the currently signed-in user. */
    suspend fun syncPurchases()
}
