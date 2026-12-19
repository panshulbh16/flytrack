package app.flytrack.feature.terminalmap

import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.SupabaseClientProvider
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.functions.functions
import io.ktor.client.plugins.timeout
import io.ktor.client.statement.HttpResponse
import io.ktor.client.statement.bodyAsText
import io.ktor.http.HttpMethod
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import java.io.IOException

/**
 * One raw answer of `GET /functions/v1/terminal-map?iata=XXX` (supabase/functions/terminal-map/handler.ts):
 * the status, the body and the two headers the app reads.
 */
data class TerminalMapHttp(
    val status: Int,
    val body: String?,
    val etag: String? = null,
    val retryAfterS: Int? = null,
)

/**
 * `GET terminal-map?iata=XXX` with the user's JWT. Answers every HTTP status (also 3xx/4xx/5xx) as a
 * [TerminalMapHttp]; throws only [BackendException.NotConfigured] and [BackendException.Network] (and cancellation).
 */
interface TerminalMapApi {
    suspend fun get(iata: String, ifNoneMatch: String?, flightId: String?): TerminalMapHttp
}

class SupabaseTerminalMapApi(private val provider: SupabaseClientProvider) : TerminalMapApi {
    override suspend fun get(iata: String, ifNoneMatch: String?, flightId: String?): TerminalMapHttp {
        val client = provider.client ?: throw BackendException.NotConfigured()
        return try {
            val response = client.functions.invoke(TerminalMapContract.FUNCTION) {
                method = HttpMethod.Get
                url.parameters.append("iata", iata.uppercase())
                flightId?.let { url.parameters.append("flight_id", it) }
                ifNoneMatch?.let { headers.append("If-None-Match", "\"$it\"") }
                // The server waits up to 40 s for a first build before it answers 202.
                timeout {
                    requestTimeoutMillis = TerminalMapContract.REQUEST_TIMEOUT_MS
                    socketTimeoutMillis = TerminalMapContract.REQUEST_TIMEOUT_MS
                }
            }
            response.toHttp()
        } catch (e: CancellationException) {
            throw e
        } catch (e: BackendException) {
            throw e
        } catch (e: RestException) {
            // supabase-kt throws on non-2xx; the status and body are still the contract's answer.
            e.response.toHttp(statusOverride = e.statusCode)
        } catch (e: IOException) {
            throw BackendException.Network(e)
        }
    }

    private suspend fun HttpResponse.toHttp(statusOverride: Int? = null): TerminalMapHttp = TerminalMapHttp(
        status = statusOverride ?: status.value,
        body = runCatching { bodyAsText() }.getOrNull(),
        etag = headers["etag"],
        retryAfterS = headers["retry-after"]?.trim()?.toIntOrNull(),
    )
}

/** What one request told us, typed. */
sealed interface TerminalMapAnswer {
    /**
     * 200 with a map. [geojson] is the FeatureCollection's text, ready to cache and draw. [serverStale]: the server's
     * copy is past its 30 days (it is refreshing it), so the app asks again sooner.
     */
    data class Map(val geojson: String, val etag: String?, val fetchedAt: String?, val serverStale: Boolean = false) : TerminalMapAnswer

    /** 304: the cached copy (sent as If-None-Match) is still current. */
    data object NotModified : TerminalMapAnswer

    /** 200 `status: "empty"`: OpenStreetMap has no terminal data for this airport. */
    data object Empty : TerminalMapAnswer

    /** 202 `status: "building"`: try again after [retryAfterS]. */
    data class Building(val retryAfterS: Int) : TerminalMapAnswer

    /** 402 `pro_required`. */
    data object ProRequired : TerminalMapAnswer

    /** 503 `map_unavailable`: OpenStreetMap could not be reached; the server backs off. */
    data class Unavailable(val retryAfterS: Int?) : TerminalMapAnswer

    /** 404 `not_found` / 400 `bad_input`: no such airport. */
    data object UnknownAirport : TerminalMapAnswer

    /** Anything else (401, 500, an unreadable body). */
    data class Failed(val reason: String) : TerminalMapAnswer
}

object TerminalMapAnswers {
    private val json = Json { ignoreUnknownKeys = true }

    fun parse(http: TerminalMapHttp): TerminalMapAnswer {
        val body = http.body?.let { runCatching { json.parseToJsonElement(it) as? JsonObject }.getOrNull() }
        val status = body?.string("status")
        val error = body?.string("error")
        val retry = (body?.get("retry_after_s") as? JsonPrimitive)?.intOrNull ?: http.retryAfterS
        return when (http.status) {
            304 -> TerminalMapAnswer.NotModified
            200 -> when (status) {
                "ok" -> {
                    val geojson = body["geojson"] as? JsonObject
                    if (geojson == null || geojson.string("type") != "FeatureCollection") {
                        TerminalMapAnswer.Failed("terminal-map: no FeatureCollection")
                    } else {
                        TerminalMapAnswer.Map(
                            geojson = geojson.toString(),
                            etag = body.string("etag") ?: http.etag?.trim()?.removePrefix("W/")?.trim('"'),
                            fetchedAt = body.string("fetched_at"),
                            serverStale = (body["stale"] as? JsonPrimitive)?.booleanOrNull == true,
                        )
                    }
                }
                "empty" -> TerminalMapAnswer.Empty
                else -> TerminalMapAnswer.Failed("terminal-map: status $status")
            }
            202 -> TerminalMapAnswer.Building(retry?.coerceIn(1, 60) ?: TerminalMapContract.DEFAULT_RETRY_S)
            402 -> TerminalMapAnswer.ProRequired
            400, 404 -> TerminalMapAnswer.UnknownAirport
            503 -> if (error == "not_configured") TerminalMapAnswer.Failed("terminal-map: not configured") else TerminalMapAnswer.Unavailable(retry)
            else -> TerminalMapAnswer.Failed("terminal-map: HTTP ${http.status} ${error.orEmpty()}".trim())
        }
    }

    private fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
}
