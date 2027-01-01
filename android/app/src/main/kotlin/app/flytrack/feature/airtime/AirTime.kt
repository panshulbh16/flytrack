package app.flytrack.feature.airtime

import app.flytrack.core.estimate.GeoPoint
import app.flytrack.core.estimate.GreatCircle
import app.flytrack.feature.passport.CountedAircraft
import app.flytrack.feature.passport.EARTH_CIRCUMFERENCE_KM
import app.flytrack.feature.passport.Passport
import app.flytrack.feature.passport.PassportScope
import app.flytrack.feature.passport.parsePassport
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import java.text.DecimalFormat
import java.text.DecimalFormatSymbols
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.DecimalStyle
import java.time.format.FormatStyle
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

// Air Time: pure models, the parser of the `my_passport` additions and the formatters shared with iOS
// (docs/AIR_TIME_SPEC.md sections 8.2 and 8.7). Nothing here touches Android, so it is all unit tested.

/** The delayed leg with the largest arrival delay. [flightId] is null only when an old server left it out. */
data class WorstArrivalDelay(
    val flightId: String?,
    val carrier: String,
    val number: String,
    val dep: String,
    val arr: String,
    /** ISO date "2024-02-23", or null. */
    val date: String?,
    val arrDelayMin: Int,
)

/**
 * Arrival-based delay figures: a flight is delayed when it reached the gate 15 minutes or more after the
 * planned time. [known] counts flights with a known arrival delay; the others are left out of every figure.
 */
data class ArrivalDelays(
    val count: Int,
    val known: Int,
    /** Whole percent of [known] that were delayed; null when nothing is known. */
    val pct: Int?,
    /** Time lost: the sum of the arrival delays of delayed flights, in minutes. */
    val totalMin: Int,
    val worst: WorstArrivalDelay?,
) {
    companion object {
        val None = ArrivalDelays(count = 0, known = 0, pct = null, totalMin = 0, worst = null)
    }
}

/** One row of "Airlines by time lost". [flights] counts that airline's flights with a known arrival delay. */
data class AirlineDelay(val carrier: String, val name: String?, val totalMin: Int, val delayed: Int, val flights: Int)

/** A unique unordered airport pair with coordinates; [n] counts flights in both directions. */
data class FlownRoute(
    val dep: String,
    val arr: String,
    val depLat: Double,
    val depLon: Double,
    val arrLat: Double,
    val arrLon: Double,
    val n: Int,
) {
    val depPoint: GeoPoint get() = GeoPoint(depLat, depLon)
    val arrPoint: GeoPoint get() = GeoPoint(arrLat, arrLon)
}

/**
 * One `my_passport` answer with the Air Time additions. [core] holds every field the server sent before
 * migration 42, unchanged; the rest is new and has a default for an older server.
 */
data class AirTime(
    val core: Passport,
    val longHaul: Int,
    /** Distance as laps of the Earth, one decimal. */
    val earthLaps: Double,
    val aircraftTop: CountedAircraft?,
    val delayed: ArrivalDelays,
    /** Average arrival delay of delayed flights, minutes; null when none was delayed. */
    val avgDelayMin: Int?,
    val airlineDelay: List<AirlineDelay>,
    val routes: List<FlownRoute>,
    /** Unique routes before the server's cap of 300. */
    val routesTotal: Int,
    /** Every year with at least one flight, newest first. Not cut by the scope or the 12-month rule. */
    val years: List<Int>,
    /** Years whose answer would be cut for this caller (free plan). */
    val lockedYears: List<Int>,
    /** ISO date the account was created, or null. */
    val memberSince: String?,
    val completedOnly: Boolean = false,
) {
    val isEmpty: Boolean get() = core.isEmpty
    val scope: PassportScope get() = core.scope

    /** Distinct airports on the map. */
    val routeAirportCount: Int get() = routes.flatMap { listOf(it.dep, it.arr) }.distinct().size
}

/**
 * Reads a `my_passport` answer. Every Air Time field is optional on the wire (an old server omits them) and
 * falls back to the defaults of spec 8.2; a route with a missing or non-numeric coordinate is dropped.
 * Throws [kotlinx.serialization.SerializationException] only when the old fields have the wrong shape.
 */
fun parseAirTime(json: JsonObject, fallbackYear: Int): AirTime {
    val core = parsePassport(json, fallbackYear)
    val routes = json.array("routes").orEmpty().mapNotNull { (it as? JsonObject)?.toRoute() }
    return AirTime(
        core = core,
        longHaul = (json.int("long_haul") ?: 0).coerceAtLeast(0),
        earthLaps = json.number("earth_laps")?.coerceAtLeast(0.0) ?: localEarthLaps(core.distanceKm),
        aircraftTop = if ("aircraft_top" in json) {
            json.obj("aircraft_top")?.let { top ->
                top.string("model")?.let { CountedAircraft(it, top.int("count") ?: 0) }
            }
        } else {
            core.aircraft.firstOrNull()
        },
        delayed = json.obj("delayed")?.toDelays() ?: ArrivalDelays.None,
        avgDelayMin = json.int("avg_delay_min"),
        airlineDelay = json.array("airline_delay").orEmpty().mapNotNull { (it as? JsonObject)?.toAirlineDelay() },
        routes = routes,
        routesTotal = maxOf(json.int("routes_total") ?: routes.size, routes.size),
        years = json.array("years")?.mapNotNull { it.intValue() }?.distinct()?.sortedDescending() ?: listOf(core.year),
        lockedYears = json.array("locked_years")?.mapNotNull { it.intValue() }?.distinct().orEmpty(),
        memberSince = json.string("member_since"),
        completedOnly = json.bool("completed_only") == true,
    )
}

/** `round(distance_km / 40075, 1)`: what the server sends as `earth_laps`. */
fun localEarthLaps(distanceKm: Int): Double = (distanceKm / EARTH_CIRCUMFERENCE_KM * 10).roundToInt() / 10.0

private fun JsonObject.toDelays(): ArrivalDelays {
    val count = (int("count") ?: 0).coerceAtLeast(0)
    val known = (int("known") ?: 0).coerceAtLeast(0)
    return ArrivalDelays(
        count = count,
        known = known,
        pct = int("pct")?.coerceIn(0, 100),
        totalMin = (int("total_min") ?: 0).coerceAtLeast(0),
        worst = obj("worst")?.let { w ->
            val dep = w.string("dep")
            val arr = w.string("arr")
            val delay = w.int("arr_delay_min")
            if (dep == null || arr == null || delay == null) {
                null
            } else {
                WorstArrivalDelay(w.string("flight_id"), w.string("carrier").orEmpty(), w.string("number").orEmpty(), dep, arr, w.string("date"), delay)
            }
        },
    )
}

private fun JsonObject.toAirlineDelay(): AirlineDelay? {
    val carrier = string("carrier") ?: return null
    return AirlineDelay(
        carrier = carrier,
        name = string("name"),
        totalMin = (int("total_min") ?: 0).coerceAtLeast(0),
        delayed = (int("delayed") ?: 0).coerceAtLeast(0),
        flights = (int("flights") ?: 0).coerceAtLeast(0),
    )
}

private fun JsonObject.toRoute(): FlownRoute? {
    val dep = string("dep") ?: return null
    val arr = string("arr") ?: return null
    val depLat = number("dep_lat") ?: return null
    val depLon = number("dep_lon") ?: return null
    val arrLat = number("arr_lat") ?: return null
    val arrLon = number("arr_lon") ?: return null
    if (abs(depLat) > 90 || abs(arrLat) > 90 || abs(depLon) > 180 || abs(arrLon) > 180) return null
    return FlownRoute(dep, arr, depLat, depLon, arrLat, arrLon, (int("n") ?: 1).coerceAtLeast(1))
}

// ---- lenient JSON reads (a wrong type reads as "missing", never as a failure) -------------------------

internal fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject
internal fun JsonObject.array(key: String): JsonArray? = this[key] as? JsonArray
internal fun JsonObject.string(key: String): String? =
    (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull?.takeIf { it.isNotBlank() }
internal fun JsonObject.int(key: String): Int? = this[key].intValue()
internal fun JsonObject.bool(key: String): Boolean? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull

/** A JSON number only: `"12.5"` (a string) is not a coordinate. */
internal fun JsonObject.number(key: String): Double? =
    (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.takeIf { it.isFinite() }

private fun JsonElement?.intValue(): Int? {
    val primitive = (this as? JsonPrimitive)?.takeIf { !it.isString } ?: return null
    return primitive.intOrNull ?: primitive.doubleOrNull?.takeIf { it.isFinite() && abs(it) < Int.MAX_VALUE }?.roundToInt()
}

// ---- formatters (spec 8.7) ---------------------------------------------------------------------------

/**
 * The few unit phrases the formatters need. The app reads them from resources ([ResourceAirTimeWords]);
 * [English] holds the same texts for unit tests and is checked against the resources by `AirTimeWordingTest`.
 */
interface AirTimeWords {
    /** "11d 15h" */
    fun daysHours(days: Int, hours: Int): String

    /** "21h 24m" */
    fun hoursMinutes(hours: Int, minutes: Int): String

    /** "45m" */
    fun minutesOnly(minutes: Int): String

    /** "12 h" */
    fun unitHours(hours: Int): String

    /** "52 min" */
    fun unitMinutes(minutes: Int): String

    /** "1 h 12 min" */
    fun hoursAndMinutes(hours: Int, minutes: Int): String

    object English : AirTimeWords {
        override fun daysHours(days: Int, hours: Int) = "${days}d ${hours}h"
        override fun hoursMinutes(hours: Int, minutes: Int) = "${hours}h ${minutes}m"
        override fun minutesOnly(minutes: Int) = "${minutes}m"
        override fun unitHours(hours: Int) = "$hours h"
        override fun unitMinutes(minutes: Int) = "$minutes min"
        override fun hoursAndMinutes(hours: Int, minutes: Int) = "$hours h $minutes min"
    }
}

data class AirTimeParts(val days: Int, val hours: Int, val minutes: Int)

/** Under an hour: minutes. Under a day: hours and minutes. Else days and hours (minutes dropped). */
fun airTimeParts(minutes: Int): AirTimeParts {
    val m = minutes.coerceAtLeast(0)
    return when {
        m < 60 -> AirTimeParts(0, 0, m)
        m < 1440 -> AirTimeParts(0, m / 60, m % 60)
        else -> AirTimeParts(m / 1440, (m % 1440) / 60, 0)
    }
}

/** "45m", "21h 24m", "11d 15h". */
fun airTimeText(minutes: Int, words: AirTimeWords = AirTimeWords.English): String {
    val m = minutes.coerceAtLeast(0)
    val parts = airTimeParts(m)
    return when {
        m < 60 -> words.minutesOnly(parts.minutes)
        m < 1440 -> words.hoursMinutes(parts.hours, parts.minutes)
        else -> words.daysHours(parts.days, parts.hours)
    }
}

enum class LostTimeUnit { MINUTES, HOURS }

data class LostTimeParts(val value: Int, val unit: LostTimeUnit)

/** Under an hour: whole minutes. Else whole hours, rounded half up. */
fun lostTimeParts(minutes: Int): LostTimeParts {
    val m = minutes.coerceAtLeast(0)
    return if (m < 60) LostTimeParts(m, LostTimeUnit.MINUTES) else LostTimeParts((m + 30) / 60, LostTimeUnit.HOURS)
}

/** "52 min", "12 h". */
fun lostTimeText(minutes: Int, words: AirTimeWords = AirTimeWords.English): String {
    val parts = lostTimeParts(minutes)
    return when (parts.unit) {
        LostTimeUnit.MINUTES -> words.unitMinutes(parts.value)
        LostTimeUnit.HOURS -> words.unitHours(parts.value)
    }
}

/** "52 min", "1 h 12 min", "2 h". */
fun durationText(minutes: Int, words: AirTimeWords = AirTimeWords.English): String {
    val m = minutes.coerceAtLeast(0)
    return when {
        m < 60 -> words.unitMinutes(m)
        m % 60 == 0 -> words.unitHours(m / 60)
        else -> words.hoursAndMinutes(m / 60, m % 60)
    }
}

/** Share of the time in the air that was lost to delays, 0..1. */
fun lostShare(lostMin: Int, airborneMin: Int): Double =
    if (airborneMin <= 0) 0.0 else (lostMin.coerceAtLeast(0).toDouble() / airborneMin).coerceIn(0.0, 1.0)

fun lostSharePercent(lostMin: Int, airborneMin: Int): Int = (lostShare(lostMin, airborneMin) * 100).roundToInt()

/** One decimal with the locale's decimal separator and ASCII digits: "4.9". */
fun earthLapsText(laps: Double, locale: Locale = Locale.getDefault()): String {
    val symbols = DecimalFormatSymbols.getInstance(locale).apply { zeroDigit = '0' }
    return DecimalFormat("0.0", symbols).format(laps)
}

/** The "around the world" line is not worth showing below a tenth of a lap. */
fun showsEarthLaps(laps: Double): Boolean = laps >= 0.1

/** 0 when [max] is not positive, else [value] / [max] clamped to 0..1. */
fun barFraction(value: Int, max: Int): Double = if (max <= 0) 0.0 else (value.toDouble() / max).coerceIn(0.0, 1.0)

/** "IN" → the two regional-indicator characters of its flag; null unless the code is two letters A to Z. */
fun flagEmoji(code: String?): String? {
    val upper = code?.uppercase(Locale.ROOT) ?: return null
    if (upper.length != 2 || upper.any { it !in 'A'..'Z' }) return null
    return upper.map { String(Character.toChars(REGIONAL_INDICATOR_A + (it - 'A'))) }.joinToString("")
}

private const val REGIONAL_INDICATOR_A = 0x1F1E6

/** "IN" → "India" in [locale]; the code itself when the platform does not know it. */
fun countryName(code: String, locale: Locale = Locale.getDefault()): String {
    val region = try {
        Locale.Builder().setRegion(code).build()
    } catch (_: java.util.IllformedLocaleException) {
        return code
    }
    return region.getDisplayCountry(locale).ifBlank { code }
}

/** "2025-03-14" → "March 2025" (stand-alone month, ASCII digits); null when the date cannot be read. */
fun memberSinceText(iso: String?, locale: Locale = Locale.getDefault()): String? {
    val date = parseIsoDate(iso) ?: return null
    return DateTimeFormatter.ofPattern("LLLL yyyy", locale).withDecimalStyle(DecimalStyle.STANDARD).format(date)
}

/** "2026-11-29" → "29 Nov 2026" in the locale's medium date style, ASCII digits; the input when unreadable. */
fun mediumDateText(iso: String?, locale: Locale = Locale.getDefault()): String {
    val date = parseIsoDate(iso) ?: return iso.orEmpty()
    return DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).withDecimalStyle(DecimalStyle.STANDARD).format(date)
}

/** "2026-11-29" → "29 Nov", or "29 Nov 2026" [withYear]: the date of a compact Flight log row. */
fun compactDateText(iso: String?, withYear: Boolean, locale: Locale = Locale.getDefault()): String {
    val date = parseIsoDate(iso) ?: return iso.orEmpty()
    return DateTimeFormatter.ofPattern(if (withYear) "d MMM yyyy" else "d MMM", locale).withDecimalStyle(DecimalStyle.STANDARD).format(date)
}

/** "2026-11-29" → "29 November 2026" (long style), for screen readers. */
fun longDateText(iso: String?, locale: Locale = Locale.getDefault()): String {
    val date = parseIsoDate(iso) ?: return iso.orEmpty()
    return DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG).withLocale(locale).withDecimalStyle(DecimalStyle.STANDARD).format(date)
}

internal fun parseIsoDate(iso: String?): LocalDate? = try {
    iso?.let(LocalDate::parse)
} catch (_: DateTimeParseException) {
    null
}

// ---- year chips (spec 2.3) ---------------------------------------------------------------------------

enum class ChipKind {
    /** Pro: every flight. */
    ALL,

    /** Free plan: the last 12 months. */
    LAST12,
    YEAR,
}

/** One chip of the year row. [year] is null for the overview chip. */
data class AirTimeChip(val kind: ChipKind, val year: Int? = null, val locked: Boolean = false)

/** The overview chip, then one chip per year, newest first; duplicate years are dropped. */
fun airTimeChips(years: List<Int>, lockedYears: List<Int>, isPro: Boolean): List<AirTimeChip> {
    val locked = lockedYears.toSet()
    return listOf(AirTimeChip(if (isPro) ChipKind.ALL else ChipKind.LAST12)) +
        years.distinct().sortedDescending().map { AirTimeChip(ChipKind.YEAR, it, locked = it in locked) }
}

/** The selected year (null = overview) after a refresh: a year the server no longer lists falls back to the overview. */
fun resolveSelectedYear(selected: Int?, years: List<Int>): Int? = selected?.takeIf { it in years }

// ---- route map geometry ------------------------------------------------------------------------------

const val ROUTE_ARC_SEGMENTS = 48

/**
 * Great-circle points of every route ([segments] + 1 per route, both airports included). A route that
 * crosses the antimeridian is split into two lines, so no segment spans more than 180° of longitude.
 */
fun routeArcs(routes: List<FlownRoute>, segments: Int = ROUTE_ARC_SEGMENTS): List<List<GeoPoint>> =
    routes.flatMap { routeArc(it.depPoint, it.arrPoint, segments) }

fun routeArc(from: GeoPoint, to: GeoPoint, segments: Int = ROUTE_ARC_SEGMENTS): List<List<GeoPoint>> {
    require(segments >= 1) { "segments must be >= 1" }
    val points = (0..segments).map { GreatCircle.interpolate(from, to, it.toDouble() / segments) }
    val lines = mutableListOf<MutableList<GeoPoint>>(mutableListOf(points.first()))
    for (i in 1 until points.size) {
        if (abs(points[i].lon - points[i - 1].lon) > 180) lines += mutableListOf<GeoPoint>()
        lines.last() += points[i]
    }
    return lines
}

/** Equirectangular projection onto a [width] × [height] canvas: x from the longitude, y from the latitude. */
fun projectEquirect(lat: Double, lon: Double, width: Double, height: Double): Pair<Double, Double> =
    (lon + 180.0) / 360.0 * width to (90.0 - lat) / 180.0 * height

enum class ReviewFormat(val pixelHeight: Int) { STORY(1920), FEED(1350) }

/** An overview may link to a year, but a recap must use that exact year's complete response. */
fun AirTime.reviewYear(selectedYear: Int?, today: LocalDate): Int? {
    if (!completedOnly || isEmpty) return null
    val available = years.filter { it in 1950..today.year && it !in lockedYears }
    if (selectedYear == null) return available.maxOrNull()
    return selectedYear.takeIf { scope == PassportScope.YEAR && !core.proLimited && it == core.year && it in available }
}

/** Whitelisted highlights only. Never share raw booking details or the history row used to calculate delays. */
val AirTime.reviewAirline: String?
    get() = core.airlines.firstOrNull()?.takeIf { it.count > 0 }?.let { airlineDisplayName(it.name, it.carrier) }

val AirTime.reviewRoute: String?
    get() = core.topRoute?.takeIf { it.count > 0 && it.dep.length == 3 && it.arr.length == 3 }?.let { "${it.dep} → ${it.arr}" }

val AirTime.reviewDelay: String?
    get() = delayed.takeIf { it.known in 1..core.flights && it.count in 0..it.known }?.let { "${it.count} / ${it.known}" }
