package app.flytrack.data.remote

import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.IOException

/**
 * Backend calls of the P2 wave 2 features: friends, email forwarding, calendar feed, arrival forecast
 * (docs/P2_WAVE2_CONTRACTS.md sections 1 to 4). Kept apart from [BackendApi] (like [TravelApi]) so the
 * foundation's interface and its fakes do not change.
 *
 * Every function throws [BackendException] and nothing else (cancellation aside).
 */
interface Wave2Api {
    /**
     * Calls the RPC [name] with [args] and returns its JSON answer: [JsonNull] for `void` functions and SQL
     * nulls. The RPC names and argument names are those of the contract.
     */
    suspend fun rpc(name: String, args: JsonObject = JsonObject(emptyMap())): JsonElement

    /** The caller's own row for [flightId] (RLS); null when the user does not track it. */
    suspend fun shareWithFriends(userId: String, flightId: String): Boolean?

    /** Explicit time-limited sharing with existing connections. Returns the value after the update; null when no row matched. */
    suspend fun setShareWithFriends(userId: String, flightId: String, share: Boolean): Boolean?
}

class SupabaseWave2Api(
    private val provider: SupabaseClientProvider,
    private val json: Json,
) : Wave2Api {

    override suspend fun rpc(name: String, args: JsonObject): JsonElement = call { client ->
        val body = client.postgrest.rpc(name, args).data
        if (body.isBlank()) JsonNull else json.parseToJsonElement(body)
    }

    override suspend fun shareWithFriends(userId: String, flightId: String): Boolean? =
        (rpc("flight_sharing_enabled", buildJsonObject { put("p_flight_id", flightId) }) as? JsonPrimitive)?.booleanOrNull

    override suspend fun setShareWithFriends(userId: String, flightId: String, share: Boolean): Boolean? =
        (rpc("set_flight_sharing", buildJsonObject {
            put("p_flight_id", flightId)
            put("p_enabled", share)
        }) as? JsonPrimitive)?.booleanOrNull

    /** Same error conversion as [SupabaseBackendApi]. */
    private suspend fun <T> call(block: suspend (SupabaseClient) -> T): T {
        val client = provider.client ?: throw BackendException.NotConfigured()
        return try {
            block(client)
        } catch (e: CancellationException) {
            throw e
        } catch (e: BackendException) {
            throw e
        } catch (e: PostgrestRestException) {
            throw BackendException.Http(status = e.statusCode, code = e.code, message = e.error, hint = e.hint)
        } catch (e: RestException) {
            throw BackendException.Http(status = e.statusCode, code = null, message = e.error)
        } catch (e: SerializationException) {
            throw BackendException.Malformed(e)
        } catch (e: IllegalArgumentException) {
            // parseToJsonElement on a body that is not JSON
            throw BackendException.Malformed(e)
        } catch (e: IOException) {
            throw BackendException.Network(e)
        }
    }
}
