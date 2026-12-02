package app.flytrack.feature.forwarding

import app.flytrack.data.remote.BackendException
import app.flytrack.feature.friends.RemoteResult
import app.flytrack.feature.friends.Wave2Caller
import app.flytrack.feature.friends.textAnswer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import javax.inject.Inject
import kotlin.time.Instant

// Import by email (P2 wave 2, section 2; docs/LAUNCH_CORE_SPEC.md C.7 and C.9). Pure models and parsing first,
// then the repository. The server decides everything; the app only shows what `my_forwarding_status()` says.

/** Gmail asked "may I forward to this address?" and is waiting for the user to confirm. */
data class ForwardingConfirmation(
    val id: Long,
    /** 6 to 12 digits, or null when the email carried none. */
    val code: String?,
    val link: String,
    /** The Gmail account, already masked by the server ("as•••@gmail.com"), or null. */
    val account: String?,
    val receivedAt: Instant? = null,
    val expiresAt: Instant? = null,
) {
    /** The link may be opened: only Google's own two mail hosts, over https. */
    val canOpenLink: Boolean get() = isGmailConfirmLink(link)
}

/** One forwarded email and what became of it. */
data class ForwardingImport(
    val id: Long,
    val receivedAt: Instant?,
    val fromDomain: String?,
    val status: String,
    val flightsAdded: Int,
    /** `email_imports.error`, passed through by the server. */
    val reason: String?,
) {
    val outcome: ForwardingOutcome get() = forwardingOutcome(status, reason, flightsAdded)
}

/** `my_forwarding_status()`. */
data class ForwardingStatus(
    val address: String,
    val confirmation: ForwardingConfirmation? = null,
    val imports: List<ForwardingImport> = emptyList(),
    /**
     * False when the server does not have `my_forwarding_status` yet and only the address could be read:
     * the confirmation card and the recent imports are then not drawn at all.
     */
    val detailsAvailable: Boolean = true,
)

/** What one row of "Recent imports" says. */
sealed interface ForwardingOutcome {
    data class Added(val flights: Int) : ForwardingOutcome
    data object AlreadyTracked : ForwardingOutcome
    data object NoFlights : ForwardingOutcome
    data object NotPro : ForwardingOutcome
    data object TrackingLimit : ForwardingOutcome
    data object TooLarge : ForwardingOutcome

    /** The check could not be done (paused lookups, search trouble, too many emails, unknown): forward it again later. */
    data object Retry : ForwardingOutcome
}

/** The table of C.9. Unknown statuses and reasons end in [ForwardingOutcome.Retry]. */
fun forwardingOutcome(status: String?, reason: String?, flightsAdded: Int): ForwardingOutcome = when (status) {
    "added" -> if (flightsAdded >= 1) ForwardingOutcome.Added(flightsAdded) else ForwardingOutcome.AlreadyTracked
    "no_flights" -> ForwardingOutcome.NoFlights
    "not_pro" -> ForwardingOutcome.NotPro
    "error" -> when (reason) {
        "tracking_limit" -> ForwardingOutcome.TrackingLimit
        "too_large" -> ForwardingOutcome.TooLarge
        else -> ForwardingOutcome.Retry
    }
    else -> ForwardingOutcome.Retry
}

/**
 * The link-host guard of C.9: the app opens a confirmation link only on Google's two mail hosts. A prefix
 * check on the whole origin including the slash, so "https://mail.google.com.evil.example/" does not pass.
 */
fun isGmailConfirmLink(link: String?): Boolean =
    link != null && link.none { it.isWhitespace() } && GMAIL_LINK_PREFIXES.any { link.startsWith(it) }

private val GMAIL_LINK_PREFIXES = listOf("https://mail.google.com/", "https://mail-settings.google.com/")

/**
 * Reads the JSON of `my_forwarding_status()`. Unknown fields are ignored; a confirmation or an import row the
 * app cannot read is left out, not fatal.
 * @throws IllegalArgumentException when there is no usable address
 */
fun parseForwardingStatus(json: JsonElement): ForwardingStatus {
    val root = json as? JsonObject ?: throw IllegalArgumentException("my_forwarding_status: not an object")
    val address = root.text("address")?.takeIf(::isForwardingAddress)
        ?: throw IllegalArgumentException("my_forwarding_status: not a forwarding address")
    val confirmation = (root["confirmation"] as? JsonObject)?.let { c ->
        val id = c.long("id")
        val link = c.text("link")
        if (id == null || link == null) {
            null
        } else {
            ForwardingConfirmation(
                id = id,
                code = c.text("code")?.takeIf { CONFIRM_CODE.matches(it) },
                link = link,
                account = c.text("account"),
                receivedAt = c.instant("received_at"),
                expiresAt = c.instant("expires_at"),
            )
        }
    }
    val imports = (root["imports"] as? JsonArray).orEmpty().mapNotNull { row ->
        val o = row as? JsonObject ?: return@mapNotNull null
        ForwardingImport(
            id = o.long("id") ?: return@mapNotNull null,
            receivedAt = o.instant("received_at"),
            fromDomain = o.text("from_domain"),
            status = o.text("status") ?: return@mapNotNull null,
            flightsAdded = (o["flights_added"] as? JsonPrimitive)?.intOrNull ?: 0,
            reason = o.text("reason"),
        )
    }.take(MAX_RECENT_IMPORTS)
    return ForwardingStatus(address, confirmation, imports)
}

const val MAX_RECENT_IMPORTS = 10

private val CONFIRM_CODE = Regex("^[0-9]{6,12}$")

private fun JsonObject.text(key: String): String? =
    (this[key] as? JsonPrimitive)?.takeIf { it !is JsonNull && it.isString }?.content?.trim()?.ifEmpty { null }

private fun JsonObject.long(key: String): Long? = (this[key] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.longOrNull

private fun JsonObject.instant(key: String): Instant? = text(key)?.let { runCatching { Instant.parse(it) }.getOrNull() }

/** The user's email forwarding address and what happened to forwarded emails. */
interface ForwardingRepository {
    /** `my_forwarding_address()`: "trips+{token}@{domain}", created on the first call. Never throws. */
    suspend fun address(): RemoteResult<String>

    /**
     * `my_forwarding_status()` in one call. When the server does not have that RPC yet (HTTP 404 / PGRST202),
     * falls back to [address] and answers with `detailsAvailable = false`. Never throws.
     */
    suspend fun status(): RemoteResult<ForwardingStatus>

    /** `dismiss_forwarding_confirmation(p_id)`: "I've confirmed". Never throws. */
    suspend fun dismissConfirmation(id: Long): RemoteResult<Unit>
}

class SupabaseForwardingRepository @Inject constructor(
    private val caller: Wave2Caller,
) : ForwardingRepository {
    override suspend fun address(): RemoteResult<String> = caller.call { api, _ -> readAddress(api.rpc(RPC_MY_FORWARDING_ADDRESS)) }

    override suspend fun status(): RemoteResult<ForwardingStatus> = caller.call { api, _ ->
        val answer = try {
            api.rpc(RPC_MY_FORWARDING_STATUS)
        } catch (e: BackendException.Http) {
            if (!isMissingRpc(e.status, e.code)) throw e
            return@call ForwardingStatus(readAddress(api.rpc(RPC_MY_FORWARDING_ADDRESS)), detailsAvailable = false)
        }
        parseForwardingStatus(answer)
    }

    override suspend fun dismissConfirmation(id: Long): RemoteResult<Unit> = caller.call { api, _ ->
        api.rpc(RPC_DISMISS_CONFIRMATION, buildJsonObject { put("p_id", id) })
        Unit
    }

    private fun readAddress(json: JsonElement): String =
        textAnswer(json)?.takeIf(::isForwardingAddress) ?: throw IllegalArgumentException("not a forwarding address")

    private companion object {
        const val RPC_MY_FORWARDING_ADDRESS = "my_forwarding_address"
        const val RPC_MY_FORWARDING_STATUS = "my_forwarding_status"
        const val RPC_DISMISS_CONFIRMATION = "dismiss_forwarding_confirmation"
    }
}

/** PostgREST answers 404 with code PGRST202 for a function it does not know. */
fun isMissingRpc(status: Int, code: String?): Boolean = code == "PGRST202" || status == 404

/** A plausible `local@domain` address without spaces; anything else from the server is not shown. */
fun isForwardingAddress(value: String): Boolean = FORWARDING_ADDRESS.matches(value)

private val FORWARDING_ADDRESS = Regex("^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$")
