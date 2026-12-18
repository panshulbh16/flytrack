package app.flytrack.data.remote

import app.flytrack.core.result.ActionResult
import app.flytrack.data.repo.toActionResult
import app.flytrack.feature.billing.BillingContract
import app.flytrack.feature.billing.EntitlementSyncResult
import app.flytrack.feature.billing.EntitlementSyncing
import app.flytrack.feature.billing.SyncedFamilyEntitlement
import app.flytrack.feature.billing.PlayReceiptResult
import app.flytrack.feature.billing.PlayReceipts
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import javax.inject.Inject
import java.util.UUID
import kotlin.time.Instant

/** Default transport adapter. The backend owns receipt verification and entitlement expiry. */
class BackendEntitlementSync @Inject constructor(
    private val api: BackendApi,
    json: Json,
) : EntitlementSyncing, PlayReceipts {
    // The general decoder tolerates missing/null/coerced values for rolling upgrades. Entitlement
    // reconciliation must validate its complete response before clearing an existing grant.
    private val responseJson = Json(json) {
        explicitNulls = true
        coerceInputValues = false
        isLenient = false
    }

    override suspend fun syncEntitlement(): EntitlementSyncResult = request("{}").sync

    override suspend fun status(): PlayReceiptResult = request("{}").play

    override suspend fun verify(productId: String, purchaseToken: String): PlayReceiptResult =
        request(buildJsonObject {
            put("platform", "google")
            put("productId", productId)
            put("purchaseToken", purchaseToken)
        }.toString(), isReceipt = true).play

    private data class Reply(
        val sync: EntitlementSyncResult,
        val play: PlayReceiptResult = PlayReceiptResult(sync.result),
    )

    private suspend fun request(body: String, isReceipt: Boolean = false): Reply = try {
        val payload = responseJson.parseToJsonElement(api.invokeFunction(BillingContract.FUNCTION_SYNC_ENTITLEMENT, body)).jsonObject
        val plan = payload["plan"]
        require(plan is JsonPrimitive && plan.isString)
        payload.requireNullableString("pro_until")
        payload.requireNullableString("trial_flight_id")
        require(payload.containsKey("via_family"))
        val family = payload.getValue("via_family")
        require(family is JsonObject || family == JsonNull)
        if (family is JsonObject) family.requireNullableString("owner_name")
        val response = responseJson.decodeFromJsonElement(SyncEntitlementResponse.serializer(), payload)
        require(response.plan == "free" || response.plan == "pro")
        require(response.plan != "free" || (response.proUntil == null && response.viaFamily == null))
        response.proUntil?.let { Instant.parse(it) }
        response.trialFlightId?.let { require(UUID.fromString(it).toString().equals(it, ignoreCase = true)) }
        val sync = EntitlementSyncResult(
            ActionResult.Success,
            response.viaFamily?.let { SyncedFamilyEntitlement(it.ownerName?.trim()?.ifEmpty { null }) },
        )
        Reply(sync, PlayReceiptResult(
            result = sync.result,
            ready = payload["googleBillingReady"] == JsonPrimitive(true),
            verified = isReceipt && payload["verified"] == JsonPrimitive(true),
            hasPro = response.plan == "pro",
        ))
    } catch (e: BackendException) {
        Reply(EntitlementSyncResult(e.toActionResult()))
    } catch (e: SerializationException) {
        Reply(EntitlementSyncResult(ActionResult.Failed("sync-entitlement: unreadable response")))
    } catch (e: IllegalArgumentException) {
        Reply(EntitlementSyncResult(ActionResult.Failed("sync-entitlement: unreadable response")))
    }
}

@Serializable
private data class SyncEntitlementResponse(
    val plan: String,
    @SerialName("pro_until") val proUntil: String?,
    @SerialName("trial_flight_id") val trialFlightId: String?,
    @SerialName("via_family") val viaFamily: ViaFamilyDto?,
)

@Serializable
private data class ViaFamilyDto(@SerialName("owner_name") val ownerName: String?)

private fun JsonObject.requireNullableString(name: String) {
    require(containsKey(name))
    val value = getValue(name)
    require(value == JsonNull || (value is JsonPrimitive && value.isString))
}
