package app.flytrack.feature.friends

import app.flytrack.core.model.Airport
import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.model.LivePosition
import kotlinx.datetime.LocalDate
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import java.net.URI
import java.net.URISyntaxException
import java.net.URLDecoder
import java.util.Locale
import kotlin.time.Instant
import kotlin.time.TimeSource
import kotlin.time.Duration.Companion.hours

// ---- invite codes (P2 wave 2, section 1) -----------------------------------------------------------

/** The 31 characters of a friend code: no 0/O, 1/I/L look-alikes. */
const val INVITE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
const val INVITE_CODE_LENGTH = 8

/**
 * A typed or pasted code in its canonical form ("ABCDEFGH"), or null when it cannot be a code. Spaces and
 * dashes are ignored and letters upper-cased, like the server's `accept_friend_invite`.
 */
fun normalizeInviteCode(input: String): String? {
    val code = input.uppercase().filterNot { it.isWhitespace() || it == '-' }
    return code.takeIf { it.length == INVITE_CODE_LENGTH && it.all { c -> c in INVITE_ALPHABET } }
}

/**
 * Finds a friend code in pasted text, such as the whole invite message ("... code ABCD-EFGH ..."). Text that is
 * only a code wins; then an invite link; then the first "ABCD-EFGH" group (the form the invite message uses); then
 * the first 8-character word made only of the alphabet that also contains a digit, so ordinary words like
 * "TRAVELER" are not taken for a code. Matching is case-insensitive.
 */
fun extractInviteCode(text: String): String? {
    val upper = text.trim().uppercase()
    if (BARE_CODE.matches(upper)) return normalizeInviteCode(upper)
    (LINK_CODE.find(upper)?.groupValues?.get(1) ?: DASHED_CODE.find(upper)?.value)?.let { return it.replace("-", "") }
    return PLAIN_CODE.findAll(upper).map { it.value }.firstOrNull { candidate -> candidate.any { it.isDigit() } }
}

/**
 * What the code field holds after [value] replaces [current], one character per box. Typing keeps only the characters
 * a code uses (no dashes, spaces, 0/O/1/I/L). A pasted code replaces everything, and pasted text without one gives
 * null, so ordinary words never turn into a code. Fast typing can arrive as 2 or 3 characters at once; more is a paste.
 */
fun inviteInput(value: String, current: String = ""): String? {
    val upper = value.uppercase()
    val added = upper.removePrefix(current)
    // Typed and pasted text together count only when all of it is a code, or a half-typed code plus "Meet" would be one.
    (extractInviteCode(added) ?: upper.trim().takeIf(BARE_CODE::matches)?.let(::normalizeInviteCode))?.let { return it }
    val kept = upper.filter { it in INVITE_ALPHABET }
    if (added.length > 3 && (kept.length > INVITE_CODE_LENGTH || added.any { it !in INVITE_ALPHABET && it != '-' })) return null
    return kept.take(INVITE_CODE_LENGTH)
}

private val BARE_CODE = Regex("[$INVITE_ALPHABET]{4}[\\s-]*[$INVITE_ALPHABET]{4}")
private val LINK_CODE = Regex("FLIGHTNUDGE://FRIEND(?:/?\\?(?:[^\\s#]*&)?CODE=|/)([$INVITE_ALPHABET]{4}-?[$INVITE_ALPHABET]{4})(?![A-Z0-9-])")
private val DASHED_CODE = Regex("(?<![A-Z0-9-])[$INVITE_ALPHABET]{4}-[$INVITE_ALPHABET]{4}(?![A-Z0-9-])")
private val PLAIN_CODE = Regex("(?<![A-Z0-9-])[$INVITE_ALPHABET]{8}(?![A-Z0-9-])")

/** An invite link only fills in the code. Accepting is a separate action. */
fun inviteCodeFromLink(link: String): String? {
    val uri = try {
        URI(link)
    } catch (_: URISyntaxException) {
        return null
    }
    if (uri.scheme.equals("https", ignoreCase = true) && uri.rawAuthority.equals("flightnudge.com", ignoreCase = true) &&
        uri.rawPath == "/invite/" && uri.rawQuery == null) {
        return uri.rawFragment?.let(::normalizeInviteCode)
    }
    if (!uri.scheme.equals("flightnudge", ignoreCase = true) || !uri.rawAuthority.equals("friend", ignoreCase = true)) {
        return null
    }
    val queryCode = uri.rawQuery?.split('&')?.firstOrNull { it.startsWith("code=") }
        ?.substringAfter('=')?.let { URLDecoder.decode(it.replace("+", "%2B"), Charsets.UTF_8.name()) }
    return normalizeInviteCode(queryCode ?: uri.path.orEmpty().trim('/'))
}

/** Share both a readable code and the app link so the recipient can choose how to open it. */
fun inviteMessage(template: String, code: String): String {
    val instructions = String.format(Locale.ROOT, template, formatInviteCode(code)).trim()
    return "$instructions\n\nhttps://flightnudge.com/invite/#${formatInviteCode(code)}"
}

/** "ABCD-EFGH": easier to read aloud and to type. The server ignores the dash. */
fun formatInviteCode(code: String): String =
    if (code.length == INVITE_CODE_LENGTH) "${code.take(4)}-${code.drop(4)}" else code

// ---- models ----------------------------------------------------------------------------------------

/** One row of `my_friends()`. [displayName] null = the friend set no name ("Your friend"). */
data class Friend(
    val id: String,
    val displayName: String?,
    /** I get alerts for this friend's flights. */
    val alertsEnabled: Boolean,
    val since: Instant?,
)

/** One row of `friends_flights()`: a flight a friend tracks and shares. */
data class FriendFlight(
    val friendId: String,
    val friendName: String?,
    val flight: Flight,
    val deadline: TimeSource.Monotonic.ValueTimeMark,
)

/** `accept_friend_invite` succeeded. */
data class AcceptedFriend(val friendId: String, val displayName: String?)

// ---- wire format -------------------------------------------------------------------------------------

private val FriendsJson = Json {
    ignoreUnknownKeys = true
    coerceInputValues = true
    explicitNulls = false
}

@Serializable
private data class FriendDto(
    @SerialName("friend_id") val friendId: String,
    @SerialName("display_name") val displayName: String? = null,
    @SerialName("alerts_enabled") val alertsEnabled: Boolean = true,
    val since: String? = null,
)

@Serializable
private data class AcceptDto(
    @SerialName("friend_id") val friendId: String,
    @SerialName("display_name") val displayName: String? = null,
)

@Serializable
private data class FriendFlightDto(
    @SerialName("friend_id") val friendId: String,
    @SerialName("display_name") val displayName: String? = null,
    @SerialName("flight_id") val flightId: String? = null,
    val flight: PublicFlightDto? = null,
    @SerialName("expires_at") val expiresAt: String? = null,
    @SerialName("server_time") val serverTime: String? = null,
)

/** `flight_public_json`: the shared-flight shape (migration 20261126000017). */
@Serializable
private data class PublicFlightDto(
    val carrier: String? = null,
    val number: String? = null,
    val date: String? = null,
    val airline: String? = null,
    val status: String? = null,
    @SerialName("sched_dep") val schedDep: String? = null,
    @SerialName("est_dep") val estDep: String? = null,
    @SerialName("act_dep") val actDep: String? = null,
    @SerialName("sched_arr") val schedArr: String? = null,
    @SerialName("est_arr") val estArr: String? = null,
    @SerialName("act_arr") val actArr: String? = null,
    val dep: EndpointDto? = null,
    val arr: EndpointDto? = null,
    val aircraft: AircraftDto? = null,
    val live: LiveDto? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
)

@Serializable
private data class EndpointDto(
    val iata: String? = null,
    val name: String? = null,
    val city: String? = null,
    val lat: Double? = null,
    val lon: Double? = null,
    val tz: String? = null,
    val terminal: String? = null,
    val gate: String? = null,
    val belt: String? = null,
)

@Serializable
private data class AircraftDto(val model: String? = null)

@Serializable
private data class LiveDto(
    val lat: Double? = null,
    val lon: Double? = null,
    @SerialName("alt_ft") val altFt: Int? = null,
    @SerialName("speed_kts") val speedKts: Double? = null,
    val heading: Double? = null,
    val at: String? = null,
)

/** `my_friends()`: newest friend first, as the server orders them. Throws SerializationException on a wrong shape. */
fun parseFriends(json: JsonElement): List<Friend> {
    if (json is JsonNull) return emptyList()
    return FriendsJson.decodeFromJsonElement(ListSerializer(FriendDto.serializer()), json).map {
        Friend(it.friendId, cleanName(it.displayName), it.alertsEnabled, it.since.toInstantOrNull())
    }
}

/** `friends_flights()`. Rows without a usable flight (no id, carrier, number or date) are skipped. */
fun parseFriendsFlights(
    json: JsonElement,
    start: TimeSource.Monotonic.ValueTimeMark = TimeSource.Monotonic.markNow(),
): List<FriendFlight> {
    if (json is JsonNull) return emptyList()
    return FriendsJson.decodeFromJsonElement(ListSerializer(FriendFlightDto.serializer()), json).mapNotNull { row ->
        val flight = row.flight?.toFlight(row.flightId ?: return@mapNotNull null) ?: return@mapNotNull null
        val deadline = sharedDeadline(row.serverTime, row.expiresAt, start) ?: return@mapNotNull null
        FriendFlight(row.friendId, cleanName(row.displayName), flight, deadline)
    }
}

/** `accept_friend_invite`. */
fun parseAcceptedFriend(json: JsonElement): AcceptedFriend {
    val dto = FriendsJson.decodeFromJsonElement(AcceptDto.serializer(), json)
    return AcceptedFriend(dto.friendId, cleanName(dto.displayName))
}

/** A `text` RPC answer (`create_friend_invite`, `my_forwarding_address`, `my_calendar_url`); null when empty. */
fun textAnswer(json: JsonElement): String? = (json as? JsonPrimitive)?.takeIf { it.isString }?.content?.trim()?.ifEmpty { null }

private fun cleanName(name: String?): String? = name?.trim()?.ifEmpty { null }

private fun String?.toInstantOrNull(): Instant? = this?.let { runCatching { Instant.parse(it) }.getOrNull() }

private fun EndpointDto.toAirport(): Airport? {
    val code = iata ?: return null
    val zone = tz ?: return null
    return Airport(code, name ?: code, city, zone, lat ?: return null, lon ?: return null)
}

private fun PublicFlightDto.toFlight(id: String): Flight? {
    val carrierIata = carrier?.takeIf { it.isNotBlank() } ?: return null
    val flightNumber = number?.takeIf { it.isNotBlank() } ?: return null
    val flightDate = date?.let { runCatching { LocalDate.parse(it.take(10)) }.getOrNull() } ?: return null
    val depIata = dep?.iata ?: return null
    val arrIata = arr?.iata ?: return null
    return Flight(
        id = id, carrierIata = carrierIata, flightNumber = flightNumber, flightDate = flightDate,
        depIata = depIata, arrIata = arrIata, airlineName = airline, status = FlightStatus.fromWire(status),
        schedDep = schedDep.toInstantOrNull(), estDep = estDep.toInstantOrNull(), actDep = actDep.toInstantOrNull(),
        depTerminal = dep.terminal, depGate = dep.gate, depCheckin = null,
        schedArr = schedArr.toInstantOrNull(), estArr = estArr.toInstantOrNull(), actArr = actArr.toInstantOrNull(),
        arrTerminal = arr.terminal, arrGate = arr.gate, baggageBelt = arr.belt,
        aircraftModel = aircraft?.model, aircraftReg = null, delayReason = null,
        live = live?.let { l ->
            if (l.lat == null || l.lon == null) null else LivePosition(l.lat, l.lon, l.altFt, l.heading, l.speedKts, l.at.toInstantOrNull())
        },
        lastPolledAt = null, updatedAt = updatedAt.toInstantOrNull(),
        depAirport = dep.toAirport(), arrAirport = arr.toAirport(),
        inboundFlightId = null, prediction = null, hasProInsight = false,
    )
}

/** Server-relative and conservative: in-flight requests use up access time too. */
private fun sharedDeadline(server: String?, expiry: String?, start: TimeSource.Monotonic.ValueTimeMark): TimeSource.Monotonic.ValueTimeMark? {
    val ttl = (expiry.toInstantOrNull() ?: return null) - (server.toInstantOrNull() ?: return null)
    if (!ttl.isPositive() || ttl > 24.hours) return null
    return (start + ttl).takeUnless { it.hasPassedNow() }
}

@Serializable
private data class SharedEnvelope(
    @SerialName("server_time") val server: String,
    @SerialName("expires_at") val expiry: String,
    val flight: PublicFlightDto,
)

internal data class LinkedFlight(val flight: Flight, val deadline: TimeSource.Monotonic.ValueTimeMark)

internal fun parseLinkedFlight(body: String, start: TimeSource.Monotonic.ValueTimeMark): LinkedFlight? {
    val data = FriendsJson.decodeFromString(SharedEnvelope.serializer(), body)
    val deadline = sharedDeadline(data.server, data.expiry, start) ?: return null
    return LinkedFlight(data.flight.toFlight("shared") ?: return null, deadline)
}
