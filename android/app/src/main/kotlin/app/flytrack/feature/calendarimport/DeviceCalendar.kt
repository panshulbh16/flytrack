package app.flytrack.feature.calendarimport

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CalendarContract
import androidx.core.content.ContextCompat
import app.flytrack.core.time.today
import app.flytrack.data.repo.FlightRepository
import app.flytrack.di.DefaultDispatcher
import app.flytrack.di.IoDispatcher
import app.flytrack.feature.addflight.HomeTimeZone
import app.flytrack.feature.airports.AirportCatalog
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.datetime.LocalDate
import javax.inject.Inject
import kotlin.time.Clock
import kotlin.time.Instant

/** What reading the device calendar gave. */
sealed interface DeviceCalendarResult {
    data class Events(val events: List<CalendarEvent>, val truncated: Boolean) : DeviceCalendarResult

    /** READ_CALENDAR is not granted (it is only asked for when the user taps "Find my flights"). */
    data object NoPermission : DeviceCalendarResult

    /** The calendar provider failed or is missing. */
    data object Unavailable : DeviceCalendarResult
}

/** The reader cap (contract section 2): past it, `truncated = true`. */
const val MAX_CALENDAR_EVENTS = 10_000

/** Read-only access to the phone's calendars (P3 A3, calendar import v2). */
interface DeviceCalendar {
    fun hasPermission(): Boolean

    /**
     * Every event instance (recurring ones expanded) that starts between [from] and [to], at most [limit] of them:
     * the earliest first, or the latest first with [newestFirst] (so a cap drops the oldest ones).
     */
    suspend fun events(from: Instant, to: Instant, limit: Int = MAX_CALENDAR_EVENTS, newestFirst: Boolean = false): DeviceCalendarResult
}

class AndroidDeviceCalendar @Inject constructor(
    @ApplicationContext private val context: Context,
    @IoDispatcher private val io: CoroutineDispatcher,
) : DeviceCalendar {

    override fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    override suspend fun events(from: Instant, to: Instant, limit: Int, newestFirst: Boolean): DeviceCalendarResult = withContext(io) {
        if (!hasPermission()) return@withContext DeviceCalendarResult.NoPermission
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
            android.content.ContentUris.appendId(it, from.toEpochMilliseconds())
            android.content.ContentUris.appendId(it, to.toEpochMilliseconds())
        }.build()
        try {
            val events = ArrayList<CalendarEvent>()
            var truncated = false
            val order = "${CalendarContract.Instances.BEGIN} ${if (newestFirst) "DESC" else "ASC"}"
            context.contentResolver.query(uri, PROJECTION, null, null, order)?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (events.size >= limit) {
                        truncated = true
                        break
                    }
                    val row = DeviceEventRow(
                        eventId = cursor.getLong(0),
                        title = cursor.getString(1),
                        description = cursor.getString(2),
                        location = cursor.getString(3),
                        beginMillis = cursor.getLong(4),
                        endMillis = if (cursor.isNull(5)) null else cursor.getLong(5),
                        allDay = cursor.getInt(6) != 0,
                        status = if (cursor.isNull(7)) null else cursor.getInt(7),
                    )
                    events += row.toCalendarEvent()
                }
            } ?: return@withContext DeviceCalendarResult.Unavailable
            DeviceCalendarResult.Events(events, truncated)
        } catch (e: SecurityException) {
            DeviceCalendarResult.NoPermission
        } catch (e: IllegalArgumentException) {
            DeviceCalendarResult.Unavailable
        }
    }

    private companion object {
        val PROJECTION = arrayOf(
            CalendarContract.Instances.EVENT_ID,
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.DESCRIPTION,
            CalendarContract.Instances.EVENT_LOCATION,
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.ALL_DAY,
            CalendarContract.Instances.STATUS,
        )
    }
}

/** One row of `CalendarContract.Instances`, free of android.* types so the mapping is JVM-tested. */
data class DeviceEventRow(
    val eventId: Long,
    val title: String?,
    val description: String?,
    val location: String?,
    val beginMillis: Long,
    val endMillis: Long?,
    val allDay: Boolean,
    /** `Events.STATUS`: 0 tentative, 1 confirmed, 2 cancelled. */
    val status: Int?,
) {
    /**
     * The parser's (Google-shaped) event: timed instances become UTC instants; all-day ones keep their date
     * (the provider stores all-day events at midnight UTC). The id includes the start, so each occurrence of
     * a recurring event is its own suggestion.
     */
    fun toCalendarEvent(): CalendarEvent = CalendarEvent(
        id = "$eventId:$beginMillis",
        summary = title,
        description = description,
        location = location,
        start = time(beginMillis),
        end = endMillis?.let(::time),
        status = if (status == STATUS_CANCELED) "cancelled" else null,
    )

    private fun time(millis: Long): EventTime =
        if (allDay) {
            EventTime(date = Instant.fromEpochMilliseconds(millis).toString().take(10))
        } else {
            EventTime(dateTime = Instant.fromEpochMilliseconds(millis).toString())
        }

    private companion object {
        const val STATUS_CANCELED = 2
    }
}

/** What one scan gave: the finds, or why there are none. */
sealed interface CalendarScanOutcome {
    data class Finds(val finds: CalendarFinds, val eventsRead: Int, val truncated: Boolean) : CalendarScanOutcome
    data object NoPermission : CalendarScanOutcome
    data object Unavailable : CalendarScanOutcome
}

/**
 * Reads the device calendar between [from] and [to], parses it on the CPU dispatcher and builds the finds against
 * the tracked flights and [known]. Event text stays inside this function: only finds come out.
 */
class CalendarScanner @Inject constructor(
    private val calendar: DeviceCalendar,
    private val airports: AirportCatalog,
    private val flights: FlightRepository,
    private val clock: Clock,
    private val homeTimeZone: HomeTimeZone,
    @DefaultDispatcher private val cpu: CoroutineDispatcher,
) {
    val hasPermission: Boolean get() = calendar.hasPermission()

    suspend fun scan(from: Instant, to: Instant, known: LogbookKnown): CalendarScanOutcome =
        when (val read = read(from, to)) {
            DeviceCalendarResult.NoPermission -> CalendarScanOutcome.NoPermission
            DeviceCalendarResult.Unavailable -> CalendarScanOutcome.Unavailable
            is DeviceCalendarResult.Events -> {
                val catalog = airports.load()
                val tracked = flights.observeTrackedFlights().first().map { it.flight }
                val today = today()
                val finds = withContext(cpu) {
                    val parser = CalendarFlightParser(catalog)
                    buildCalendarFinds(read.events.flatMap(parser::candidates), tracked, known, today)
                }
                CalendarScanOutcome.Finds(finds, read.events.size, read.truncated)
            }
        }

    fun today(): LocalDate = clock.today(homeTimeZone.id)

    /**
     * A window around now is read in two parts so that the 10,000-event cap of a very full calendar drops the
     * oldest past events, never the upcoming flights: first now → [to] (soonest first), then [from] → now (newest
     * first) with what is left of the cap. An instance that spans now comes back from both parts; it is kept once.
     */
    private suspend fun read(from: Instant, to: Instant): DeviceCalendarResult {
        val now = clock.now()
        if (now <= from || now >= to) return calendar.events(from, to)
        val ahead = calendar.events(now, to)
        if (ahead !is DeviceCalendarResult.Events) return ahead
        val budget = MAX_CALENDAR_EVENTS - ahead.events.size
        if (budget <= 0) return DeviceCalendarResult.Events(ahead.events.take(MAX_CALENDAR_EVENTS), truncated = true)
        val back = calendar.events(from, now, limit = budget, newestFirst = true)
        if (back !is DeviceCalendarResult.Events) return back
        val ids = ahead.events.mapTo(HashSet()) { it.id }
        val events = ahead.events + back.events.filterNot { it.id in ids }
        return DeviceCalendarResult.Events(events, truncated = ahead.truncated || back.truncated)
    }
}
