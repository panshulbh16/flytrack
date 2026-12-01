package app.flytrack.core.time

import kotlinx.datetime.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.time.Instant

/**
 * A milestone's clock time read in the zone of the airport where it happens, plus its local date.
 * When that date is not the reference date (the flight's departure date, or a row's own date for a note
 * inside the row), the UI shows the date as well: check-in opening two days before departure must not
 * read as if it opened at departure time (docs/UI_LIVELY_SPEC.md section 3).
 *
 * @property time "10:20", ASCII digits, in the airport's zone
 * @property date the local date at that airport
 * @property dayOffset [date] minus the reference date, in calendar days
 * @property zone the IANA zone [time] and [date] are read in (null = the India fallback); lets summaries
 *   compare [date] with today's date at the same airport
 */
data class MilestoneTime(
    val instant: Instant,
    val time: String,
    val date: LocalDate,
    val dayOffset: Int,
    val zone: String? = null,
) {
    val showsDate: Boolean get() = dayOffset != 0

    /** The same instant measured against another reference date (e.g. a row's own date). */
    fun relativeTo(reference: LocalDate): MilestoneTime = copy(dayOffset = daysBetween(reference, date))

    /** For summaries and the hero: the date is shown only when it is not today at the airport. */
    fun relativeToToday(now: Instant): MilestoneTime = relativeTo(FlightTimeFormat.localDate(now, zone))
}

fun milestoneTime(instant: Instant, tz: String?, reference: LocalDate): MilestoneTime {
    val date = FlightTimeFormat.localDate(instant, tz)
    return MilestoneTime(
        instant = instant,
        time = FlightTimeFormat.time(instant, tz),
        date = date,
        dayOffset = daysBetween(reference, date),
        zone = tz,
    )
}

private fun daysBetween(from: LocalDate, to: LocalDate): Int = (to.toEpochDays() - from.toEpochDays()).toInt()

/** "10:20", or "Thu, 10 Dec · 10:20" when the date differs from the reference. Weekday and month follow [locale]. */
fun MilestoneTime.label(locale: Locale = Locale.getDefault()): String =
    if (showsDate) "${FlightTimeFormat.weekdayDayMonth(date, locale)} · $time" else time

/** For TalkBack: "Thursday 10 December, 10:20" when the date is shown, else just the time. */
fun MilestoneTime.spokenLabel(locale: Locale = Locale.getDefault()): String =
    if (showsDate) {
        "${DateTimeFormatter.ofPattern("EEEE d MMMM", locale).format(java.time.LocalDate.parse(date.toString()))}, $time"
    } else {
        time
    }
