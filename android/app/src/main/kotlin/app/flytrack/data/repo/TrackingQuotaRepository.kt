package app.flytrack.data.repo

import app.flytrack.core.model.TrackingQuota
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.TravelApi
import app.flytrack.di.IoDispatcher
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import javax.inject.Inject

/** The caller's active-flight quota (`tracking_quota()`). */
interface TrackingQuotaRepository {
    /** null when it cannot be known (offline, not signed in, an old server without the RPC): keep the old flow. */
    suspend fun quota(): TrackingQuota?

    /** No backend (previews, older tests): always unknown. */
    object None : TrackingQuotaRepository {
        override suspend fun quota(): TrackingQuota? = null
    }
}

class SupabaseTrackingQuotaRepository @Inject constructor(
    private val api: TravelApi,
    private val auth: AuthRepository,
    @IoDispatcher private val io: CoroutineDispatcher,
) : TrackingQuotaRepository {

    override suspend fun quota(): TrackingQuota? = withContext(io) {
        when (auth.ensureSignedIn()) {
            AuthResult.Success, AuthResult.GoogleAccountInUse -> Unit
            else -> return@withContext null
        }
        try {
            parseTrackingQuota(api.trackingQuota())
        } catch (e: BackendException) {
            null
        }
    }
}

/** The `tracking_quota()` jsonb, or null when it is not readable. */
fun parseTrackingQuota(json: JsonObject): TrackingQuota? {
    fun int(key: String) = (json[key] as? JsonPrimitive)?.intOrNull
    val plan = (json["plan"] as? JsonPrimitive)?.contentOrNull ?: return null
    val limit = int("limit") ?: return null
    val active = int("active") ?: return null
    return TrackingQuota(
        plan = plan,
        limit = limit,
        active = active,
        remaining = int("remaining") ?: (limit - active).coerceAtLeast(0),
        overLimit = (json["over_limit"] as? JsonPrimitive)?.booleanOrNull ?: (active > limit),
    )
}
