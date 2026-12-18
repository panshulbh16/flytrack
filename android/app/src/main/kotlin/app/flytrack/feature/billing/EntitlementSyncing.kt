package app.flytrack.feature.billing

import app.flytrack.core.result.ActionResult

/** A normalized server response; user ownership is assigned by the application, never by an SDK. */
data class SyncedFamilyEntitlement(val ownerName: String?)

data class EntitlementSyncResult(
    val result: ActionResult,
    val family: SyncedFamilyEntitlement? = null,
)

/** Reconciles store purchases with the server. No SDK, HTTP or JSON types cross this boundary. */
fun interface EntitlementSyncing {
    suspend fun syncEntitlement(): EntitlementSyncResult
}
