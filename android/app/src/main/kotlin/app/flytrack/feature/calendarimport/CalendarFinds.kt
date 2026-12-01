package app.flytrack.feature.calendarimport

import app.flytrack.core.flightnumber.parseFlightNumber
import app.flytrack.core.model.Flight
import app.flytrack.feature.airports.CatalogAirport
import kotlinx.datetime.DatePeriod
import kotlinx.datetime.LocalDate
import kotlinx.datetime.minus
import kotlinx.datetime.plus
import java.time.ZoneId
import kotlin.time.Instant

// From parser candidates to the finds the "Find my flights" screen lists (docs/CALENDAR_IMPORT_V2_CONTRACTS.md,
// section 3). Pure, JVM-tested; the iOS port (FlyTrackCore/CalendarFinds.swift) follows the same rules.

/** Finds are kept from today − 365 days to today + 365 days (section 2). */
const val CALENDAR_WINDOW_DAYS = 365

enum class FindKind { UPCOMING, PAST }

enum class FindConfidence {
    /** Preselected. */
    CONFIDENT,

    /** Selectable, not preselected ("Check the details before adding"). */
    UNSURE,

    /** Not selectable; the row may open Add flight ([CalendarFind.action]). */
    NEEDS_DETAILS,
}

enum class FindState { NEW, TRACKED, IN_PASSPORT }

/** What tapping a row opens (section 3.5). */
sealed interface FindAction {
    /** Add flight, flight-number tab, prefilled; source calendar. */
    data class ByNumber(val flight: String, val date: LocalDate) : FindAction

    /** Add flight, "By route" tab from [from] (and [to] when known); source calendar. */
    data class ByRoute(val from: String, val to: String?, val date: LocalDate) : FindAction

    /** Add flight in past mode (P3 B6) with the number and date: the user's own single past search. */
    data class PastByNumber(val flight: String, val date: LocalDate) : FindAction

    /** Nothing to open. */
    data object None : FindAction
}

/** One row of the results screen. Holds parsed fields only, never event text. */
data class CalendarFind(
    /** The parser's source id: per device, never sent to the server. */
    val id: String,
    val kind: FindKind,
    /** "6E 2341", null when the event names no flight number. */
    val flight: String?,
    val carrier: String?,
    val number: String?,
    val from: CatalogAirport?,
    val to: CatalogAirport?,
    val date: LocalDate,
    /** A split leg that took the first leg's date. */
    val dateInherited: Boolean,
    /** "06:00" at the departure airport, when the event states it. */
    val departTime: String?,
    val issues: List<ReviewIssue>,
    val leg: Int?,
    val legCount: Int?,
    val confidence: FindConfidence,
    val state: FindState,
    val selected: Boolean,
    val action: FindAction,
) {
    val numbered: Boolean get() = carrier != null && number != null
    val routeOk: Boolean get() = from != null && to != null && from.iata != to.iata

    /** `n:6E2341:2026-12-12`, null when unnumbered. */
    val nKey: String? get() = if (carrier != null && number != null) nKey(carrier, number, date) else null

    /** `r:DEL-BOM:2026-12-12`, null unless both airports are known. */
    val rKey: String? get() = if (from != null && to != null) rKey(from.iata, to.iata, date) else null

    /** A row the user can tick: new and not lacking details. */
    val selectable: Boolean get() = state == FindState.NEW && confidence != FindConfidence.NEEDS_DETAILS
}

data class CalendarFinds(val upcoming: List<CalendarFind>, val past: List<CalendarFind>) {
    val isEmpty: Boolean get() = upcoming.isEmpty() && past.isEmpty()
    val all: List<CalendarFind> get() = upcoming + past
}

/** What the logbook and the tracked flights already hold (`my_logbook().known`, section 4.4). */
data class LogbookKnown(val n: Set<String>, val rAny: Set<String>, val rUnnumbered: Set<String>) {
    companion object {
        val Empty = LogbookKnown(emptySet(), emptySet(), emptySet())
    }
}

fun nKey(carrier: String, number: String, date: LocalDate): String = "n:${carrier.uppercase()}$number:$date"

fun rKey(dep: String, arr: String, date: LocalDate): String = "r:${dep.uppercase()}-${arr.uppercase()}:$date"

/** Candidate plus the fields the build steps need. */
private class Prepared(val c: CalendarCandidate, val date: LocalDate, val inherited: Boolean, val carrier: String?, val number: String?, val departTime: String?) {
    val numbered: Boolean get() = carrier != null
    val rKey: String? get() = if (c.from != null && c.to != null) rKey(c.from.iata, c.to.iata, date) else null
}

private val UPCOMING_ORDER = compareBy<Prepared>({ it.date }, { it.departTime ?: "99:99" }, { it.c.sourceId })

/**
 * Section 3.2: [candidates] (already split into legs) to the upcoming and past finds. [trackedUpcoming] are the
 * non-archived tracked flights; [known] comes from `my_logbook()` (empty when it failed). [today] is the local
 * date in the home time zone.
 */
fun buildCalendarFinds(
    candidates: List<CalendarCandidate>,
    trackedUpcoming: List<Flight>,
    known: LogbookKnown,
    today: LocalDate,
): CalendarFinds {
    val first = today.minus(DatePeriod(days = CALENDAR_WINDOW_DAYS))
    val last = today.plus(DatePeriod(days = CALENDAR_WINDOW_DAYS))
    val ownDates = candidates.associate { it.sourceId to candidateDate(it) }
    val prepared = candidates.mapNotNull { c ->
        val parsed = c.number.takeIf { it.isNotEmpty() }?.let(::parseFlightNumber)
        // Step 1: a "Flight" reminder with no number and no airport is not worth a row.
        if (parsed == null && c.from == null && c.to == null) return@mapNotNull null
        // Step 2: date, inherited from leg 1 of the same event for later legs.
        var inherited = false
        val date = ownDates[c.sourceId] ?: run {
            val leg = c.leg ?: return@run null
            if (leg <= 1) return@run null
            val prefix = c.sourceId.substringBeforeLast(":leg")
            ownDates["$prefix:leg1"]?.also { inherited = true }
        } ?: return@mapNotNull null
        // Step 3: the window.
        if (date < first || date > last) return@mapNotNull null
        Prepared(
            c = c,
            date = date,
            inherited = inherited,
            carrier = parsed?.carrier,
            number = parsed?.number,
            departTime = c.departLocal.takeIf { it.length >= 16 }?.substring(11, 16),
        )
    }.sortedWith(UPCOMING_ORDER)

    // Step 4: the "same flight" rule, numbered rows first so they beat unnumbered ones.
    val kept = ArrayList<Prepared>()
    val nKeys = HashSet<String>()
    for (p in prepared) {
        if (!p.numbered) continue
        if (nKeys.add(nKey(p.carrier!!, p.number!!, p.date))) kept += p
    }
    val rKeys = kept.mapNotNullTo(HashSet()) { it.rKey }
    for (p in prepared) {
        if (p.numbered) continue
        val r = p.rKey
        if (r == null) {
            kept += p
        } else if (rKeys.add(r)) {
            kept += p
        }
    }

    val finds = kept.map { p -> toFind(p, today, trackedUpcoming, known) }
    return CalendarFinds(
        upcoming = finds.filter { it.kind == FindKind.UPCOMING }.sortedWith(UPCOMING_FIND_ORDER),
        past = finds.filter { it.kind == FindKind.PAST }.sortedWith(PAST_FIND_ORDER),
    )
}

val UPCOMING_FIND_ORDER: Comparator<CalendarFind> = compareBy({ it.date }, { it.departTime ?: "99:99" }, { it.id })

val PAST_FIND_ORDER: Comparator<CalendarFind> =
    compareByDescending<CalendarFind> { it.date }.thenByDescending { it.departTime ?: "00:00" }.thenBy { it.id }

private fun toFind(p: Prepared, today: LocalDate, tracked: List<Flight>, known: LogbookKnown): CalendarFind {
    val c = p.c
    val kind = if (p.date < today) FindKind.PAST else FindKind.UPCOMING
    val flight = if (p.carrier != null && p.number != null) "${p.carrier} ${p.number}" else null
    val routeOk = c.from != null && c.to != null && c.from.iata != c.to.iata
    val clean = ReviewIssue.CONFLICT !in c.issues && ReviewIssue.SAME_AIRPORT !in c.issues && !p.inherited
    val confidence = when (kind) {
        FindKind.UPCOMING -> when {
            flight == null -> FindConfidence.NEEDS_DETAILS
            clean -> FindConfidence.CONFIDENT
            else -> FindConfidence.UNSURE
        }
        FindKind.PAST -> when {
            !routeOk -> FindConfidence.NEEDS_DETAILS
            clean -> FindConfidence.CONFIDENT
            else -> FindConfidence.UNSURE
        }
    }
    val state = when (kind) {
        FindKind.UPCOMING ->
            if (tracked.any { it.matchesCalendar(flight, c.from?.iata, c.to?.iata, p.date) }) FindState.TRACKED else FindState.NEW
        FindKind.PAST -> {
            val n = if (p.carrier != null && p.number != null) nKey(p.carrier, p.number, p.date) else null
            if (inPassport(n, p.rKey, routeOk, known)) FindState.IN_PASSPORT else FindState.NEW
        }
    }
    val action = when (kind) {
        FindKind.UPCOMING -> when {
            flight != null -> FindAction.ByNumber(flight, p.date)
            c.from != null -> FindAction.ByRoute(c.from.iata, c.to?.iata?.takeIf { it != c.from.iata }, p.date)
            else -> FindAction.None
        }
        FindKind.PAST -> if (!routeOk && flight != null) FindAction.PastByNumber(flight, p.date) else FindAction.None
    }
    return CalendarFind(
        id = c.sourceId,
        kind = kind,
        flight = flight,
        carrier = p.carrier,
        number = p.number,
        from = c.from,
        to = c.to,
        date = p.date,
        dateInherited = p.inherited,
        departTime = p.departTime,
        issues = c.issues,
        leg = c.leg,
        legCount = c.legCount,
        confidence = confidence,
        state = state,
        selected = state == FindState.NEW && confidence == FindConfidence.CONFIDENT,
        action = action,
    )
}

/** The local departure date: from the stated departure time, else the all-day date, else the start instant. */
internal fun candidateDate(c: CalendarCandidate): LocalDate? {
    if (c.departLocal.length >= 10) return runCatching { LocalDate.parse(c.departLocal.take(10)) }.getOrNull()
    c.allDayDate?.let { return runCatching { LocalDate.parse(it) }.getOrNull() }
    val start = c.startInstant ?: return null
    return localDate(start, c.from?.tz ?: HOME_ZONE)
}

private fun localDate(instant: Instant, tz: String): LocalDate? = try {
    val d = java.time.Instant.ofEpochMilli(instant.toEpochMilliseconds()).atZone(ZoneId.of(tz)).toLocalDate()
    LocalDate(d.year, d.monthValue, d.dayOfMonth)
} catch (e: java.time.DateTimeException) {
    null
}

private const val HOME_ZONE = "Asia/Kolkata"

/**
 * v1's tracked rule: the same designator and date; or, without a number, the same departure airport and date
 * and, when known, the same arrival.
 */
fun Flight.matchesCalendar(flight: String?, from: String?, to: String?, date: LocalDate): Boolean {
    if (flightDate != date) return false
    if (flight != null) return designator == flight
    return from != null && depIata == from && (to == null || arrIata == to)
}

/** Re-checks the TRACKED state of upcoming finds against [tracked] (back from Add flight, before a run). */
fun List<CalendarFind>.withTracked(tracked: List<Flight>): List<CalendarFind> = map { f ->
    if (f.kind != FindKind.UPCOMING || f.state != FindState.NEW) return@map f
    val hit = tracked.any { it.matchesCalendar(f.flight, f.from?.iata, f.to?.iata, f.date) }
    if (hit) f.copy(state = FindState.TRACKED, selected = false) else f
}

/** Section 3.4, past finds: the same flight (1.1) as something `my_logbook().known` lists. */
private fun inPassport(nKey: String?, rKey: String?, routeOk: Boolean, known: LogbookKnown): Boolean =
    if (nKey != null) {
        nKey in known.n || (rKey != null && rKey in known.rUnnumbered)
    } else {
        routeOk && rKey != null && rKey in known.rAny
    }

/** Re-applies the past state with [known] (the calendar is read while `my_logbook()` is still loading). */
fun CalendarFinds.withKnown(known: LogbookKnown): CalendarFinds {
    if (known == LogbookKnown.Empty) return this
    return copy(
        past = past.map { f ->
            if (f.state == FindState.NEW && inPassport(f.nKey, f.rKey, f.routeOk, known)) {
                f.copy(state = FindState.IN_PASSPORT, selected = false)
            } else {
                f
            }
        },
    )
}
