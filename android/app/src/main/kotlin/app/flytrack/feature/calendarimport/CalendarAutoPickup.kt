package app.flytrack.feature.calendarimport

import android.util.Log
import app.flytrack.core.model.Flight
import app.flytrack.data.repo.FlightRepository
import app.flytrack.di.ApplicationScope
import app.flytrack.feature.gmailimport.GmailSuggestions
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.datetime.LocalDate
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration.Companion.days

// Auto-pickup (contract section 6): a quiet re-scan at app start and on foreground, at most every 12 hours, that
// surfaces new upcoming flights as a banner on the Flights screen. No notification and no background job in v2.

/** At most one auto scan every 12 hours. */
const val AUTO_SCAN_INTERVAL_SECONDS = 12L * 3_600L

internal const val CALENDAR_LOG_TAG = "FlyTrackCalendar"

/** Section 6.2. A last scan in the future (clock set back) does not block it. */
fun calendarAutoScanDue(autoPickup: Boolean, permissionGranted: Boolean, lastAutoScanAt: Long?, nowEpochSeconds: Long): Boolean {
    if (!autoPickup || !permissionGranted) return false
    val last = lastAutoScanAt ?: return true
    return nowEpochSeconds < last || nowEpochSeconds - last >= AUTO_SCAN_INTERVAL_SECONDS
}

/** The store key of a find: its n-key, else its r-key, else its id. */
val CalendarFind.pickupKey: String get() = nKey ?: rKey ?: "id:$id"

fun CalendarFind.toPickupEntry(): PickupEntry = PickupEntry(id, pickupKey, date)

/**
 * Section 6.3 step 1 and 2: upcoming, confident, new finds whose id and key were never seen or dismissed. [manual]
 * (Re-fetch): the user is asking, so a flight that was listed before but never added is offered again. Never one that
 * was dismissed or already waits on the banner.
 */
fun newCalendarFinds(finds: List<CalendarFind>, state: CalendarPickupState, manual: Boolean = false): List<CalendarFind> {
    val ids = HashSet<String>()
    val keys = HashSet<String>()
    (state.dismissed + state.pending.map { it.entry } + if (manual) emptyList() else state.seen).forEach {
        ids += it.id
        keys += it.key
    }
    return finds.filter { f ->
        f.kind == FindKind.UPCOMING && f.confidence == FindConfidence.CONFIDENT && f.state == FindState.NEW &&
            f.nKey != null && f.id !in ids && f.pickupKey !in keys
    }
}

private fun CalendarFind.toPending(): PendingFind? {
    val carrier = carrier ?: return null
    val number = number ?: return null
    return PendingFind(
        id = id,
        key = pickupKey,
        flight = flight ?: "$carrier $number",
        carrier = carrier,
        number = number,
        fromIata = from?.iata,
        toIata = to?.iata,
        date = date,
        departTime = departTime,
    )
}

/** Section 6.3 step 3: an auto scan found [finds] (any); the new ones go to pending and to seen. */
fun CalendarPickupState.withAutoScan(finds: List<CalendarFind>, nowEpochSeconds: Long, manual: Boolean = false): CalendarPickupState {
    val fresh = newCalendarFinds(finds, this, manual)
    return copy(
        pending = pending + fresh.mapNotNull { it.toPending() },
        seen = seen + fresh.map { it.toPickupEntry() },
        lastScanAt = nowEpochSeconds,
    )
}

/** Section 6.3 step 4: the results screen showed [finds]; they are seen, and their keys leave pending. */
fun CalendarPickupState.withFullScan(finds: List<CalendarFind>, nowEpochSeconds: Long): CalendarPickupState {
    val keys = finds.mapTo(HashSet()) { it.pickupKey }
    return copy(
        seen = seen + finds.map { it.toPickupEntry() },
        pending = pending.filterNot { it.key in keys },
        lastScanAt = nowEpochSeconds,
    )
}

/** Dismiss: never shown again (by id and by key). */
fun CalendarPickupState.dismiss(entries: List<PendingFind>): CalendarPickupState {
    val ids = entries.mapTo(HashSet()) { it.id }
    return copy(dismissed = dismissed + entries.map { it.entry }, pending = pending.filterNot { it.id in ids })
}

fun CalendarPickupState.withoutPending(id: String): CalendarPickupState = copy(pending = pending.filterNot { it.id == id })

/** Section 6.4: pending entries from today on that are not tracked now. */
fun visibleBannerEntries(pending: List<PendingFind>, today: LocalDate, tracked: List<Flight>): List<PendingFind> =
    pending.filter { p -> p.date >= today && tracked.none { it.matchesCalendar(p.flight, p.fromIata, p.toIata, p.date) } }

/** The quiet scan of section 6.2. Runs in the application scope; one run at a time. */
@Singleton
class CalendarAutoPickup @Inject constructor(
    private val scanner: CalendarScanner,
    private val store: CalendarImportStore,
    private val flights: FlightRepository,
    private val clock: Clock,
    @ApplicationScope private val scope: CoroutineScope,
) {
    private var running: Job? = null

    /** Calendar permission is granted. */
    val hasPermission: Boolean get() = scanner.hasPermission

    /** Called from MainActivity.onStart on the main thread. */
    fun onForeground() {
        if (running?.isActive == true) return
        running = scope.launch {
            val state = runCatchingLogged { store.state.first() } ?: return@launch
            if (!calendarAutoScanDue(state.autoPickup, scanner.hasPermission, state.lastAutoScanAt, clock.now().epochSeconds)) return@launch
            scanAndStore(manual = false)
        }
    }

    /**
     * Re-fetch on the Flights screen: scans now, without the 12-hour or Auto-pickup check (as iOS `manual: true`), and
     * offers flights that were listed before but never added. Returns how many flights now wait on the banner, earlier
     * finds included, or null when the calendar could not be read (no permission included).
     */
    suspend fun scanNow(): Int? {
        // One scan at a time: a foreground scan in flight finishes first.
        running?.join()
        return scanAndStore(manual = true)
    }

    private suspend fun scanAndStore(manual: Boolean): Int? = runCatchingLogged {
        val now = clock.now()
        val today = scanner.today()
        // Before reading, so a crash or a kill mid-scan does not make the next start scan again at once.
        store.update(today) { it.copy(lastAutoScanAt = now.epochSeconds) }
        val outcome = scanner.scan(now - 1.days, now + 366.days, LogbookKnown.Empty)
        if (outcome !is CalendarScanOutcome.Finds) return@runCatchingLogged null
        // The scanner only knows the active flights: an archived one was added before, so it is not new either.
        val all = flights.allTrackedFlights()
        val added = all.mapTo(HashSet()) { GmailSuggestions.compact(it.flight.designator) to it.flight.flightDate }
        val finds = outcome.finds.upcoming.filterNot { f -> f.flight != null && (GmailSuggestions.compact(f.flight) to f.date) in added }
        store.update(today) { it.withAutoScan(finds, now.epochSeconds, manual) }
        visibleBannerEntries(store.state.first().pending, today, all.filterNot { it.tracking.isArchived }.map { it.flight }).size
    }

    private inline fun <T> runCatchingLogged(block: () -> T?): T? = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        // Class name only: a message could carry calendar text.
        Log.w(CALENDAR_LOG_TAG, "auto-pickup failed: ${e.javaClass.simpleName}")
        null
    }
}
