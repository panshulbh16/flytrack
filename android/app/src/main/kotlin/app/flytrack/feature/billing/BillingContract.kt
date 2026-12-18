package app.flytrack.feature.billing

import kotlin.time.Duration
import kotlin.time.Duration.Companion.days

/** Store product identifiers. Prices are always supplied by Google Play. */
object BillingContract {
    const val PRODUCT_SINGLE_FLIGHT = "flightnudge_single_flight"
    const val PRODUCT_ANNUAL = "flightnudge_pro_yearly"
    const val PRODUCT_MONTHLY = "flightnudge_pro_monthly"

    /** Legacy seven-day grants only. Never sell this SKU or use it for single-flight purchases. */
    const val PRODUCT_TRIP_PASS = "flightnudge_trip_pass"
    val TRIP_PASS_DURATION: Duration = 7.days

    /** Edge Function the app calls after a purchase or restore (user JWT, POST). */
    const val FUNCTION_SYNC_ENTITLEMENT = "sync-entitlement"
}
