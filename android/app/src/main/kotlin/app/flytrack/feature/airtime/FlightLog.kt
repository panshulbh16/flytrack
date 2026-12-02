package app.flytrack.feature.airtime

import app.flytrack.feature.passport.PassportScope
import kotlinx.serialization.json.JsonObject

// Flight log: the `my_past_flights` wire format and the pure list logic (docs/AIR_TIME_SPEC.md 3 and 8.3).
// The server sorts, searches, groups and counts; the app only draws what it is given.

/** `p_sort` of `my_past_flights`. */
enum class FlightLogSort(val wire: String) {
    DATE_DESC("date_desc"),
    DATE_ASC("date_asc"),
    FROM("from"),
    TO("to"),
    AIRLINE("airline"),
    PLANE("plane"),
    REG("reg");

    /** The chip that is selected while this sort is active. */
    val chip: SortChip
        get() = when (this) {
            DATE_DESC, DATE_ASC -> SortChip.DATE
            FROM -> SortChip.FROM
            TO -> SortChip.TO
            AIRLINE -> SortChip.AIRLINE
            PLANE -> SortChip.PLANE
            REG -> SortChip.REG
        }

    companion object {
        fun fromWire(value: String?): FlightLogSort = entries.firstOrNull { it.wire == value } ?: DATE_DESC
    }
}

/** The sort chips, in display order. Date has two directions; the others have one. */
enum class SortChip { DATE, FROM, TO, AIRLINE, PLANE, REG }

/**
 * The sort after [tapped] is pressed: Date flips between newest and oldest first when it is already
 * selected and starts at newest first from another chip; every other chip selects its own key.
 */
fun nextSort(current: FlightLogSort, tapped: SortChip): FlightLogSort = when (tapped) {
    SortChip.DATE -> if (current == FlightLogSort.DATE_DESC) FlightLogSort.DATE_ASC else FlightLogSort.DATE_DESC
    SortChip.FROM -> FlightLogSort.FROM
    SortChip.TO -> FlightLogSort.TO
    SortChip.AIRLINE -> FlightLogSort.AIRLINE
    SortChip.PLANE -> FlightLogSort.PLANE
    SortChip.REG -> FlightLogSort.REG
}

/** Where a row came from. */
enum class PastFlightSource { TRACKED, CALENDAR }

/** One row of `my_past_flights`. */
data class PastFlight(
    /** "t:<flight id>" or "l:<logbook id>": stable, used as the list key. */
    val id: String,
    val source: PastFlightSource,
    /** Set for a tracked flight: the row opens the flight detail. */
    val flightId: String?,
    /** Set for a calendar flight. */
    val logbookId: String?,
    val carrier: String?,
    val number: String?,
    val airlineName: String?,
    /** ISO local departure date "2026-11-29". */
    val date: String,
    val dep: String,
    val arr: String,
    val depCity: String?,
    val arrCity: String?,
    val distanceKm: Int?,
    val aircraftModel: String?,
    val aircraftReg: String?,
    val arrDelayMin: Int?,
    /** The server's group value for the active sort; "" when the key is not known. */
    val group: String,
) {
    val isCalendar: Boolean get() = source == PastFlightSource.CALENDAR

    /** "6E 1248", or null for a calendar flight without a number. */
    val designator: String? get() = if (carrier.isNullOrBlank() || number.isNullOrBlank()) null else "$carrier $number"

    /** City names, falling back to the airport codes. */
    val fromPlace: String get() = depCity ?: dep
    val toPlace: String get() = arrCity ?: arr
}

data class FlightLogGroup(val key: String, val count: Int)

/** One page of `my_past_flights`. */
data class PastFlightsPage(
    val scope: PassportScope,
    val year: Int?,
    val sort: FlightLogSort,
    val query: String?,
    val proLimited: Boolean,
    /** First visible date when the 12-month rule cut the answer. */
    val visibleFrom: String?,
    /** Flights in the requested scope that the 12-month rule hid. */
    val hidden: Int,
    val total: Int,
    val limit: Int,
    val offset: Int,
    val hasMore: Boolean,
    /** Counts over the whole matching set, in row order; sent with every page. */
    val groups: List<FlightLogGroup>,
    val rows: List<PastFlight>,
)

/**
 * Reads a `my_past_flights` answer. Rows without an id, a date or an airport are dropped; an unknown scope
 * or sort falls back to the defaults.
 */
fun parsePastFlights(json: JsonObject): PastFlightsPage {
    val rows = json.array("rows").orEmpty().mapNotNull { (it as? JsonObject)?.toPastFlight() }
    val offset = (json.int("offset") ?: 0).coerceAtLeast(0)
    val total = (json.int("total") ?: rows.size).coerceAtLeast(0)
    return PastFlightsPage(
        scope = PassportScope.fromWire(json.string("scope")),
        year = json.int("year"),
        sort = FlightLogSort.fromWire(json.string("sort")),
        query = json.string("q"),
        proLimited = json.bool("pro_limited") ?: false,
        visibleFrom = json.string("visible_from"),
        hidden = (json.int("hidden") ?: 0).coerceAtLeast(0),
        total = total,
        limit = (json.int("limit") ?: FLIGHT_LOG_PAGE_SIZE).coerceAtLeast(1),
        offset = offset,
        hasMore = json.bool("has_more") ?: (offset + rows.size < total),
        groups = json.array("groups").orEmpty().mapNotNull { element ->
            val group = element as? JsonObject ?: return@mapNotNull null
            // The "not known" group has an empty key, which string() would read as missing.
            val key = (group["key"] as? kotlinx.serialization.json.JsonPrimitive)?.takeIf { it.isString }?.content ?: return@mapNotNull null
            FlightLogGroup(key, (group.int("count") ?: 0).coerceAtLeast(0))
        },
        rows = rows,
    )
}

private fun JsonObject.toPastFlight(): PastFlight? {
    val id = string("id") ?: return null
    val date = string("date") ?: return null
    val dep = string("dep") ?: return null
    val arr = string("arr") ?: return null
    return PastFlight(
        id = id,
        source = if (string("src") == "calendar") PastFlightSource.CALENDAR else PastFlightSource.TRACKED,
        flightId = string("flight_id"),
        logbookId = string("logbook_id"),
        carrier = string("carrier"),
        number = string("number"),
        airlineName = string("airline_name"),
        date = date,
        dep = dep,
        arr = arr,
        depCity = string("dep_city"),
        arrCity = string("arr_city"),
        distanceKm = int("distance_km"),
        aircraftModel = string("aircraft_model"),
        aircraftReg = string("aircraft_reg"),
        arrDelayMin = int("arr_delay_min"),
        group = string("group").orEmpty(),
    )
}

/**
 * Row density of the Flight log (docs/AIR_TIME_SPEC.md 3.4; launch core D1). [wire] is what the settings
 * DataStore keeps under `flight_log_density`.
 */
enum class FlightLogDensity(val wire: String) {
    COMFORTABLE("comfortable"),
    COMPACT("compact");

    /** The other one: what the toggle switches to. */
    val toggled: FlightLogDensity get() = if (this == COMPACT) COMFORTABLE else COMPACT
}

/**
 * The density the list is drawn with. Compact needs the stored value to be exactly `compact` and a normal
 * text size: at accessibility text sizes the compact row is not offered, and a missing or unknown stored
 * value is comfortable.
 */
fun effectiveDensity(stored: String?, largeText: Boolean): FlightLogDensity =
    if (!largeText && stored == FlightLogDensity.COMPACT.wire) FlightLogDensity.COMPACT else FlightLogDensity.COMFORTABLE

/** The toggle is drawn only where compact rows can be shown. */
fun showsDensityToggle(largeText: Boolean): Boolean = !largeText

/** The date of a compact row carries its year only when the section header does not already say it. */
fun compactDateHasYear(sort: FlightLogSort): Boolean = sort.chip != SortChip.DATE

/** One sticky-header section of the list. */
data class FlightLogSection(
    /** The server's group key; "" = the key is not known. */
    val key: String,
    /** Flights in this group over the whole filtered set, not just the rows loaded so far. */
    val count: Int,
    val rows: List<PastFlight>,
) {
    /** The "Not known" section (no airline, model or registration). */
    val isUnknown: Boolean get() = key.isEmpty()
}

/**
 * Walks [rows] in order and starts a new section whenever the group changes. The count comes from
 * [groups] by key and falls back to the number of rows seen in that section.
 */
fun flightLogSections(rows: List<PastFlight>, groups: List<FlightLogGroup>): List<FlightLogSection> {
    val counts = groups.associate { it.key to it.count }
    val sections = mutableListOf<FlightLogSection>()
    var key: String? = null
    var current = mutableListOf<PastFlight>()
    fun close() {
        val k = key ?: return
        sections += FlightLogSection(k, counts[k] ?: current.size, current)
    }
    for (row in rows) {
        if (row.group != key) {
            close()
            key = row.group
            current = mutableListOf()
        }
        current += row
    }
    close()
    return sections
}

/** The search text as it is sent: trimmed, cut to [FLIGHT_LOG_QUERY_MAX] characters, null when empty. */
fun cleanLogQuery(text: String): String? = text.trim().take(FLIGHT_LOG_QUERY_MAX).trim().ifEmpty { null }

/** `p_scope` / `p_year` for the selected chip: a year, or everything the plan allows. */
data class PastFlightsRequest(
    /** null = the overview chip. */
    val year: Int? = null,
    val sort: FlightLogSort = FlightLogSort.DATE_DESC,
    val query: String? = null,
    val limit: Int = FLIGHT_LOG_PAGE_SIZE,
    val offset: Int = 0,
)

const val FLIGHT_LOG_PAGE_SIZE = 50
const val FLIGHT_LOG_PREVIEW_ROWS = 5
const val FLIGHT_LOG_QUERY_MAX = 40

/** The server clamps the offset here; the list stops paging at it. */
const val FLIGHT_LOG_MAX_OFFSET = 5000

/** Rows from the end at which the next page is requested. */
const val FLIGHT_LOG_PREFETCH_ROWS = 10

/** How long the search waits after the last keystroke. */
const val FLIGHT_LOG_DEBOUNCE_MS = 300L
