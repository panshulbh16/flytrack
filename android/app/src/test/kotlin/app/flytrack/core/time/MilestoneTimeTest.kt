package app.flytrack.core.time

import kotlinx.datetime.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale
import kotlin.time.Instant

/** docs/UI_LIVELY_SPEC.md 3.3, cases D1-D7 (same cases as iOS UILivelyTests). */
class MilestoneTimeTest {
    private val ref = LocalDate.parse("2026-12-12")

    @Test
    fun `D1 check-in opening two days before shows its date`() {
        val t = milestoneTime(Instant.parse("2026-12-10T04:50:00Z"), "Asia/Kolkata", ref)
        assertEquals("10:20", t.time)
        assertEquals(LocalDate.parse("2026-12-10"), t.date)
        assertEquals(-2, t.dayOffset)
        assertTrue(t.showsDate)
        assertEquals("Thu, 10 Dec · 10:20", t.label(Locale.ENGLISH))
        assertEquals("Thursday 10 December, 10:20", t.spokenLabel(Locale.ENGLISH))
    }

    @Test
    fun `D2 same day shows the time only`() {
        val t = milestoneTime(Instant.parse("2026-12-12T04:50:00Z"), "Asia/Kolkata", ref)
        assertEquals("10:20", t.time)
        assertEquals(0, t.dayOffset)
        assertFalse(t.showsDate)
        assertEquals("10:20", t.label(Locale.ENGLISH))
        assertEquals("10:20", t.spokenLabel(Locale.ENGLISH))
    }

    @Test
    fun `D3 overnight arrival in London`() {
        val t = milestoneTime(Instant.parse("2026-12-13T01:30:00Z"), "Europe/London", ref)
        assertEquals("01:30", t.time)
        assertEquals(1, t.dayOffset)
        assertEquals("Sun, 13 Dec · 01:30", t.label(Locale.ENGLISH))
    }

    @Test
    fun `D4 across the date line the arrival is the day before`() {
        val t = milestoneTime(Instant.parse("2026-12-12T09:00:00Z"), "Pacific/Honolulu", ref)
        assertEquals("23:00", t.time)
        assertEquals(LocalDate.parse("2026-12-11"), t.date)
        assertEquals(-1, t.dayOffset)
        assertEquals("Fri, 11 Dec · 23:00", t.label(Locale.ENGLISH))
    }

    @Test
    fun `D5 an unknown zone falls back to India time`() {
        val t = milestoneTime(Instant.parse("2026-12-12T04:50:00Z"), null, ref)
        assertEquals("10:20", t.time)
        assertEquals(0, t.dayOffset)
    }

    @Test
    fun `D6 a note is dated against its row`() {
        val closes = milestoneTime(Instant.parse("2026-12-12T03:50:00Z"), "Asia/Kolkata", LocalDate.parse("2026-12-10"))
        assertTrue(closes.showsDate)
        assertEquals("Sat, 12 Dec · 09:20", closes.label(Locale.ENGLISH))
    }

    @Test
    fun `D7 relative day for the summary`() {
        val now = Instant.parse("2026-12-01T06:00:00Z")
        assertEquals(RelativeDay.InDays(9), relativeDay(LocalDate.parse("2026-12-10"), FlightTimeFormat.localDate(now, "Asia/Kolkata")))
    }

    @Test
    fun `summaries show the date only when it is not today at the airport`() {
        val closes = milestoneTime(Instant.parse("2026-12-12T03:50:00Z"), "Asia/Kolkata", LocalDate.parse("2026-12-10"))
        val today = closes.relativeToToday(Instant.parse("2026-12-12T01:50:00Z"))
        assertFalse(today.showsDate)
        assertEquals("09:20", today.label(Locale.ENGLISH))
    }

    @Test
    fun `Hindi takes weekday and month from the locale, clock stays ASCII`() {
        val t = milestoneTime(Instant.parse("2026-12-10T04:50:00Z"), "Asia/Kolkata", ref)
        val hi = t.label(Locale.forLanguageTag("hi"))
        assertTrue(hi, hi.endsWith(" · 10:20"))
        assertFalse(hi, hi.startsWith("Thu"))
    }
}
