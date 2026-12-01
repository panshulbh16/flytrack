package app.flytrack.feature.calendarimport

import app.flytrack.core.result.ActionResult
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.SupabaseClientProvider
import app.flytrack.data.repo.AuthRepository
import app.flytrack.di.IoDispatcher
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.withContext
import kotlinx.datetime.LocalDate
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import java.io.IOException
import javax.inject.Inject

// The calendar logbook (contract section 4): past flights from the calendar go to Passport with no provider call.

/** At most this many legs per `add_logbook_legs` call (the server rejects more). */
const val LOGBOOK_BATCH = 200

/** One leg to add: exactly the fields the contract allows to leave the phone (no event text, no event id). */
data class LogbookLegRequest(
    val carrier: String?,
    val number: String?,
    val dep: String,
    val arr: String,
    val date: LocalDate,
    /** "06:00" or null. */
    val depTime: String?,
)

/** The request for a past find; null without both airports (those rows are never selected). */
fun CalendarFind.toLogbookRequest(): LogbookLegRequest? {
    val from = from ?: return null
    val to = to ?: return null
    return LogbookLegRequest(carrier, number, from.iata, to.iata, date, departTime)
}

/** The `p_legs` array of `add_logbook_legs`. */
fun logbookRequestJson(legs: List<LogbookLegRequest>): JsonArray = buildJsonArray {
    legs.forEach { leg ->
        add(
            buildJsonObject {
                put("carrier", leg.carrier)
                put("number", leg.number)
                put("dep", leg.dep)
                put("arr", leg.arr)
                put("date", leg.date.toString())
                put("dep_time", leg.depTime)
            },
        )
    }
}

/** One entry of `add_logbook_legs().results`. */
sealed interface LogbookLegResult {
    data class Inserted(val id: String) : LogbookLegResult

    /** [reason]: bad_leg, bad_date, bad_number, unknown_airport, same_airport, tracked, duplicate, logbook_full. */
    data class Skipped(val reason: String) : LogbookLegResult
}

sealed interface AddLegsResult {
    /** [results] has one entry per leg sent, in order. */
    data class Done(val results: List<LogbookLegResult>, val distanceKm: Int) : AddLegsResult
    data object Offline : AddLegsResult
    data object NotConfigured : AddLegsResult
    data class Failed(val message: String?) : AddLegsResult
}

/** One row of `my_logbook().legs`. */
data class LogbookLeg(
    val id: String,
    val carrier: String?,
    val number: String?,
    /** "6E 2341", null when unnumbered. */
    val flight: String?,
    val dep: String,
    val arr: String,
    val date: LocalDate,
    val depTime: String?,
    val distanceKm: Int,
    val source: String,
)

data class Logbook(val legs: List<LogbookLeg>, val known: LogbookKnown) {
    companion object {
        val Empty = Logbook(emptyList(), LogbookKnown.Empty)
    }
}

sealed interface LogbookResult {
    data class Loaded(val logbook: Logbook) : LogbookResult
    data object Offline : LogbookResult
    data object NotConfigured : LogbookResult
    data class Failed(val message: String?) : LogbookResult
}

/** Reads `add_logbook_legs`' answer. A missing or odd entry reads as skipped ("bad_leg"). */
fun parseAddLegsResult(json: JsonObject, sent: Int): AddLegsResult.Done {
    val raw = (json["results"] as? JsonArray).orEmpty()
    val results = (0 until sent).map { i ->
        val o = raw.getOrNull(i) as? JsonObject
        val status = o?.str("status")
        val id = o?.str("id")
        if (status == "inserted" && id != null) LogbookLegResult.Inserted(id) else LogbookLegResult.Skipped(o?.str("reason") ?: "bad_leg")
    }
    val km = (json["distance_km"] as? JsonPrimitive)?.intOrNull ?: 0
    return AddLegsResult.Done(results, km.coerceAtLeast(0))
}

/** Reads `my_logbook()`. Legs without an id, airports or a date are skipped. */
fun parseLogbook(json: JsonObject): Logbook {
    val legs = (json["legs"] as? JsonArray).orEmpty().mapNotNull { e ->
        val o = e as? JsonObject ?: return@mapNotNull null
        val id = o.str("id") ?: return@mapNotNull null
        val dep = o.str("dep") ?: return@mapNotNull null
        val arr = o.str("arr") ?: return@mapNotNull null
        val date = o.str("date")?.let { runCatching { LocalDate.parse(it) }.getOrNull() } ?: return@mapNotNull null
        val carrier = o.str("carrier")
        val number = o.str("number")
        LogbookLeg(
            id = id,
            carrier = carrier,
            number = number,
            flight = o.str("flight") ?: if (carrier != null && number != null) "$carrier $number" else null,
            dep = dep,
            arr = arr,
            date = date,
            depTime = o.str("dep_time"),
            distanceKm = (o["distance_km"] as? JsonPrimitive)?.intOrNull?.coerceAtLeast(0) ?: 0,
            source = o.str("source") ?: "calendar",
        )
    }
    val known = json["known"] as? JsonObject
    fun keys(name: String): Set<String> =
        (known?.get(name) as? JsonArray).orEmpty().mapNotNullTo(LinkedHashSet()) { (it as? JsonPrimitive)?.contentOrNull }
    return Logbook(legs, LogbookKnown(keys("n"), keys("r_any"), keys("r_unnumbered")))
}

private fun JsonObject.str(name: String): String? {
    val e = this[name] ?: return null
    if (e is JsonNull) return null
    return (e as? JsonPrimitive)?.takeIf { it.isString }?.content?.takeIf { it.isNotBlank() }
}

/** The three logbook RPCs, raw. Every function throws [BackendException] and nothing else (cancellation aside). */
interface LogbookApi {
    suspend fun addLogbookLegs(legs: JsonArray): JsonObject
    suspend fun deleteLogbookLeg(id: String): Boolean
    suspend fun myLogbook(): JsonObject
}

class SupabaseLogbookApi @Inject constructor(
    private val provider: SupabaseClientProvider,
    private val json: Json,
) : LogbookApi {

    override suspend fun addLogbookLegs(legs: JsonArray): JsonObject = call { client ->
        obj(client.postgrest.rpc(RPC_ADD, buildJsonObject { put("p_legs", legs) }).data, RPC_ADD)
    }

    override suspend fun deleteLogbookLeg(id: String): Boolean = call { client ->
        val element = json.parseToJsonElement(client.postgrest.rpc(RPC_DELETE, buildJsonObject { put("p_id", id) }).data)
        (element as? JsonPrimitive)?.booleanOrNull ?: throw BackendException.Malformed(IllegalStateException("$RPC_DELETE returned no boolean"))
    }

    override suspend fun myLogbook(): JsonObject = call { client -> obj(client.postgrest.rpc(RPC_MY).data, RPC_MY) }

    private fun obj(body: String, rpc: String): JsonObject =
        json.parseToJsonElement(body) as? JsonObject ?: throw BackendException.Malformed(IllegalStateException("$rpc returned no object"))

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
            throw BackendException.Malformed(e)
        } catch (e: IOException) {
            throw BackendException.Network(e)
        }
    }

    private companion object {
        const val RPC_ADD = "add_logbook_legs"
        const val RPC_DELETE = "delete_logbook_leg"
        const val RPC_MY = "my_logbook"
    }
}

/** The calendar logbook. Never throws. */
interface LogbookRepository {
    /** One `add_logbook_legs` call; the caller chunks to [LOGBOOK_BATCH]. */
    suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult

    /** [ActionResult.Success] when deleted, [ActionResult.NotFound] when there was no such leg of the caller. */
    suspend fun deleteLeg(id: String): ActionResult

    suspend fun myLogbook(): LogbookResult

    /** No backend (previews, older tests). */
    object None : LogbookRepository {
        override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult = AddLegsResult.NotConfigured
        override suspend fun deleteLeg(id: String): ActionResult = ActionResult.NotConfigured
        override suspend fun myLogbook(): LogbookResult = LogbookResult.NotConfigured
    }
}

class SupabaseLogbookRepository @Inject constructor(
    private val api: LogbookApi,
    private val auth: AuthRepository,
    @IoDispatcher private val io: CoroutineDispatcher,
) : LogbookRepository {

    override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult = withContext(io) {
        require(legs.size <= LOGBOOK_BATCH) { "at most $LOGBOOK_BATCH legs per call" }
        signIn()?.let { problem ->
            return@withContext when (problem) {
                Problem.OFFLINE -> AddLegsResult.Offline
                Problem.NOT_CONFIGURED -> AddLegsResult.NotConfigured
                Problem.FAILED -> AddLegsResult.Failed("sign-in failed")
            }
        }
        try {
            parseAddLegsResult(api.addLogbookLegs(logbookRequestJson(legs)), legs.size)
        } catch (e: BackendException) {
            when (e) {
                is BackendException.NotConfigured -> AddLegsResult.NotConfigured
                is BackendException.Network -> AddLegsResult.Offline
                else -> AddLegsResult.Failed(e.message)
            }
        }
    }

    override suspend fun deleteLeg(id: String): ActionResult = withContext(io) {
        signIn()?.let { problem ->
            return@withContext when (problem) {
                Problem.OFFLINE -> ActionResult.Offline
                Problem.NOT_CONFIGURED -> ActionResult.NotConfigured
                Problem.FAILED -> ActionResult.Failed("sign-in failed")
            }
        }
        try {
            if (api.deleteLogbookLeg(id)) ActionResult.Success else ActionResult.NotFound
        } catch (e: BackendException) {
            when (e) {
                is BackendException.NotConfigured -> ActionResult.NotConfigured
                is BackendException.Network -> ActionResult.Offline
                else -> ActionResult.Failed(e.message)
            }
        }
    }

    override suspend fun myLogbook(): LogbookResult = withContext(io) {
        signIn()?.let { problem ->
            return@withContext when (problem) {
                Problem.OFFLINE -> LogbookResult.Offline
                Problem.NOT_CONFIGURED -> LogbookResult.NotConfigured
                Problem.FAILED -> LogbookResult.Failed("sign-in failed")
            }
        }
        try {
            LogbookResult.Loaded(parseLogbook(api.myLogbook()))
        } catch (e: BackendException) {
            when (e) {
                is BackendException.NotConfigured -> LogbookResult.NotConfigured
                is BackendException.Network -> LogbookResult.Offline
                else -> LogbookResult.Failed(e.message)
            }
        }
    }

    private enum class Problem { OFFLINE, NOT_CONFIGURED, FAILED }

    private suspend fun signIn(): Problem? = when (auth.ensureSignedIn()) {
        AuthResult.Success, AuthResult.GoogleAccountInUse -> null
        AuthResult.NotConfigured -> Problem.NOT_CONFIGURED
        AuthResult.Offline -> Problem.OFFLINE
        is AuthResult.Failed -> Problem.FAILED
    }
}
