package app.flytrack.feature.calendarimport

import app.flytrack.core.model.Flight
import app.flytrack.core.model.TrackExtras
import app.flytrack.core.model.TrackSource
import app.flytrack.core.result.SearchResult
import app.flytrack.core.result.TrackResult
import app.flytrack.data.remote.PgErrors
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.TrackingQuotaRepository
import kotlinx.datetime.LocalDate

// Bulk add (contract section 5): past finds to the logbook in one call per 200, then upcoming finds through the
// normal search-and-track path, strictly one at a time.

/** At most this many upcoming flights are searched per run (the soonest selected ones). */
const val MAX_TRACK_PER_RUN = 20

/** Three provider errors in a row stop a run. */
private const val MAX_FAILURES_IN_A_ROW = 3

/** The live status of a row during and after a run. */
enum class RowStatus {
    SEARCHING,
    TRACKED_NOW,
    ADDED,
    IN_PASSPORT,
    PICK_ONE,
    NOT_FOUND,
    LIMIT,

    /** Launch core A.9: flight lookups are paused on the server (`provider_budget`). Not the user's limit. */
    BUDGET,
    OFFLINE,
    FAILED,
    /** The Pro anti-abuse cap (300) is reached: only archiving helps. */
    TRACKING_LIMIT,
    FAILED_PAST,

    /**
     * Pro tiers: the free plan's active-flight limit is full, so this row was not searched (no provider cost).
     * Not a failure: Pro, or a flight landing, makes it trackable. Retryable.
     */
    NEEDS_PRO,
    ;

    /** The row is finished for good: it is no longer selectable. */
    val isDone: Boolean get() = this == TRACKED_NOW || this == ADDED || this == IN_PASSPORT

    /** The row now opens Add flight by number. */
    val needsPick: Boolean get() = this == PICK_ONE || this == NOT_FOUND

    /** The row can be retried with the primary button. */
    val retry: Boolean get() = this == LIMIT || this == BUDGET || this == OFFLINE || this == FAILED || this == TRACKING_LIMIT || this == FAILED_PAST || this == NEEDS_PRO
}

/** What the resolver needs of an upcoming row (a [CalendarFind] or a banner entry). */
data class UpcomingRow(val id: String, val flight: String, val date: LocalDate, val fromIata: String?, val toIata: String?)

fun CalendarFind.toUpcomingRow(): UpcomingRow? = flight?.let { UpcomingRow(id, it, date, from?.iata, to?.iata) }

/**
 * Section 5.4: the leg of a search result that is the calendar's flight, or null when the user must pick.
 * Legs on the calendar's date first; then one leg, or the leg from the calendar's departure airport (and arrival).
 */
fun pickCalendarLeg(legs: List<Flight>, date: LocalDate, fromIata: String?, toIata: String?): Flight? {
    if (legs.isEmpty()) return null
    val sameDay = legs.filter { it.flightDate == date }.ifEmpty { legs }
    if (sameDay.size == 1) return sameDay[0]
    if (fromIata != null) {
        val byFrom = sameDay.filter { it.depIata == fromIata }
        if (byFrom.size == 1) return byFrom[0]
        if (byFrom.size > 1 && toIata != null) {
            val byRoute = byFrom.filter { it.arrIata == toIata }
            if (byRoute.size == 1) return byRoute[0]
        }
    }
    return null
}

fun pickCalendarLeg(legs: List<Flight>, find: CalendarFind): Flight? = pickCalendarLeg(legs, find.date, find.from?.iata, find.to?.iata)

/** Maps one `add_logbook_legs` result to a row status (section 5.2). */
fun LogbookLegResult.toRowStatus(): RowStatus = when (this) {
    is LogbookLegResult.Inserted -> RowStatus.ADDED
    is LogbookLegResult.Skipped -> if (reason == "duplicate" || reason == "tracked") RowStatus.IN_PASSPORT else RowStatus.FAILED_PAST
}

/** Runs the two parts of a bulk add. Statuses are reported through callbacks as they change. */
class CalendarBulkRunner(
    private val flights: FlightRepository,
    private val logbook: LogbookRepository,
    private val quota: TrackingQuotaRepository = TrackingQuotaRepository.None,
) {
    /**
     * Past finds, [LOGBOOK_BATCH] per call, one call after the other. Finds without both airports are skipped
     * (they are never selectable). Returns the km added.
     */
    suspend fun addPast(finds: List<CalendarFind>, onStatus: (id: String, RowStatus) -> Unit): Int {
        var km = 0
        val sendable = finds.mapNotNull { f -> f.toLogbookRequest()?.let { f.id to it } }
        for (chunk in sendable.chunked(LOGBOOK_BATCH)) {
            when (val result = logbook.addLegs(chunk.map { it.second })) {
                is AddLegsResult.Done -> {
                    km += result.distanceKm
                    chunk.forEachIndexed { i, (id, _) ->
                        onStatus(id, result.results.getOrNull(i)?.toRowStatus() ?: RowStatus.FAILED_PAST)
                    }
                }
                AddLegsResult.Offline -> chunk.forEach { (id, _) -> onStatus(id, RowStatus.OFFLINE) }
                AddLegsResult.NotConfigured, is AddLegsResult.Failed -> chunk.forEach { (id, _) -> onStatus(id, RowStatus.FAILED_PAST) }
            }
        }
        return km
    }

    /**
     * Section 5.3: [rows] in order (the caller passes at most [MAX_TRACK_PER_RUN], soonest first). [shouldStop] is
     * checked before each row: a Stop ends the run after the current row and leaves the rest untouched.
     * [onProgress] gets the rows done of the rows in the run.
     *
     * Pro tiers (section 4.3): `tracking_quota()` is asked once first. On the free plan rows run until `remaining`
     * flights have been newly tracked; the rest become [RowStatus.NEEDS_PRO] without a search. Rows that end
     * otherwise (not found, pick one, failed, already tracked) use no slot, so they never push a later row to
     * [RowStatus.NEEDS_PRO] while slots are free. When the quota is unknown (offline, old server) every row runs
     * as before, and the server's refusal still stops the run.
     */
    suspend fun trackUpcoming(
        rows: List<UpcomingRow>,
        shouldStop: () -> Boolean = { false },
        onProgress: (done: Int, total: Int) -> Unit = { _, _ -> },
        onStatus: (id: String, RowStatus) -> Unit,
    ) {
        if (rows.isEmpty()) return onProgress(0, 0)
        val freeQuota = quota.quota()?.takeIf { it.isFree }
        trackRows(rows, freeQuota != null, freeQuota?.remaining?.coerceAtLeast(0), shouldStop, onProgress, onStatus)
    }

    /** [slots]: new active flights the free plan still allows; null = not limited here (Pro, or unknown). */
    private suspend fun trackRows(
        rows: List<UpcomingRow>,
        free: Boolean,
        slots: Int?,
        shouldStop: () -> Boolean,
        onProgress: (done: Int, total: Int) -> Unit,
        onStatus: (id: String, RowStatus) -> Unit,
    ) {
        var failures = 0
        var used = 0
        onProgress(0, rows.size)
        for ((index, row) in rows.withIndex()) {
            if (shouldStop()) return
            if (slots != null && used >= slots) {
                // The free plan is full: this row and the rest wait for Pro, with no search (no provider cost).
                rows.subList(index, rows.size).forEach { onStatus(it.id, RowStatus.NEEDS_PRO) }
                onProgress(rows.size, rows.size)
                return
            }
            onStatus(row.id, RowStatus.SEARCHING)
            val outcome = resolve(row, free)
            val rest = rows.subList(index + 1, rows.size)
            when (outcome) {
                is Outcome.Row -> {
                    if (outcome.usedSlot) used++
                    onStatus(row.id, outcome.status)
                }
                is Outcome.StopAll -> {
                    onStatus(row.id, outcome.status)
                    rest.forEach { onStatus(it.id, outcome.status) }
                    onProgress(rows.size, rows.size)
                    return
                }
            }
            failures = if ((outcome as Outcome.Row).status == RowStatus.FAILED) failures + 1 else 0
            onProgress(index + 1, rows.size)
            if (failures >= MAX_FAILURES_IN_A_ROW) {
                rest.forEach { onStatus(it.id, RowStatus.FAILED) }
                onProgress(rows.size, rows.size)
                return
            }
        }
    }

    private sealed interface Outcome {
        /** [usedSlot]: a new active row was created (a re-track of an already tracked flight uses none). */
        data class Row(val status: RowStatus, val usedSlot: Boolean = false) : Outcome

        /** This row and every later row of the run get [status]; the run stops. */
        data class StopAll(val status: RowStatus) : Outcome
    }

    private suspend fun resolve(row: UpcomingRow, free: Boolean): Outcome {
        val leg = when (val result = flights.search(row.flight, row.date)) {
            is SearchResult.Found -> {
                if (result.legs.isEmpty()) return Outcome.Row(RowStatus.NOT_FOUND)
                pickCalendarLeg(result.legs, row.date, row.fromIata, row.toIata) ?: return Outcome.Row(RowStatus.PICK_ONE)
            }
            SearchResult.NotFound -> return Outcome.Row(RowStatus.NOT_FOUND)
            SearchResult.RateLimited -> return Outcome.StopAll(RowStatus.LIMIT)
            SearchResult.ProviderBudget -> return Outcome.StopAll(RowStatus.BUDGET)
            SearchResult.Offline -> return Outcome.StopAll(RowStatus.OFFLINE)
            SearchResult.ProviderError, is SearchResult.BadInput -> return Outcome.Row(RowStatus.FAILED)
            SearchResult.NotConfigured -> return Outcome.StopAll(RowStatus.FAILED)
        }
        return when (val result = flights.track(leg.id, TrackExtras(source = TrackSource.CALENDAR))) {
            is TrackResult.Tracked -> Outcome.Row(RowStatus.TRACKED_NOW, usedSlot = true)
            is TrackResult.AlreadyTracked -> Outcome.Row(RowStatus.TRACKED_NOW)
            is TrackResult.TrackingLimitReached -> Outcome.StopAll(limitStatus(result.limitHint, free))
            TrackResult.FlightNotFound -> Outcome.Row(RowStatus.NOT_FOUND)
            TrackResult.Offline -> Outcome.StopAll(RowStatus.OFFLINE)
            else -> Outcome.Row(RowStatus.FAILED)
        }
    }
}

/**
 * The row status for a tracking-limit refusal: the free plan's limit is an upsell ([RowStatus.NEEDS_PRO]); the Pro
 * anti-abuse cap, or an old server's refusal without a hint for a user not known to be free, is [RowStatus.TRACKING_LIMIT].
 */
internal fun limitStatus(hint: String?, knownFree: Boolean): RowStatus = when {
    hint == PgErrors.HINT_ABUSE_CAP -> RowStatus.TRACKING_LIMIT
    hint == PgErrors.HINT_FREE_LIMIT || knownFree -> RowStatus.NEEDS_PRO
    else -> RowStatus.TRACKING_LIMIT
}

/**
 * The finish lines of section 5.5. [retry] does not include [needsPro]: those rows get the free-plan upsell instead of
 * the "try again" line.
 */
data class FinishCounts(val tracked: Int, val added: Int, val pick: Int, val retry: Int, val needsPro: Int = 0) {
    val anything: Boolean get() = tracked > 0 || added > 0
}

fun finishCounts(statuses: Collection<RowStatus>): FinishCounts = FinishCounts(
    tracked = statuses.count { it == RowStatus.TRACKED_NOW },
    added = statuses.count { it == RowStatus.ADDED },
    pick = statuses.count { it.needsPick },
    retry = statuses.count { it.retry && it != RowStatus.NEEDS_PRO },
    needsPro = statuses.count { it == RowStatus.NEEDS_PRO },
)
