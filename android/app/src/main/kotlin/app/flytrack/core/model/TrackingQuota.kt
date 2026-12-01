package app.flytrack.core.model

/**
 * `tracking_quota()` (migration 40): how many active flights the caller may still add. The server decides; the
 * apps read this only to stop a bulk add (calendar "Track all") at the free limit before searching.
 */
data class TrackingQuota(
    /** "free" or "pro" (`is_pro`: own plan, trip pass, lifetime grant or family). */
    val plan: String,
    val limit: Int,
    val active: Int,
    val remaining: Int,
    /** Grandfathered: more active flights than the free limit allows. */
    val overLimit: Boolean,
) {
    val isFree: Boolean get() = plan == PLAN_FREE

    companion object {
        const val PLAN_FREE = "free"
        const val PLAN_PRO = "pro"
    }
}
