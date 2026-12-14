package app.flytrack.feature.flights

import app.flytrack.feature.gmailimport.ScanResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Re-fetch result line: the same parts as iOS refreshFlights. */
class RefetchTest {
    @Test
    fun `nothing connected asks to connect, and nothing else`() {
        val summary = refetchSummary(gmail = null, gmailToReview = 0, calendarGranted = false, calendarToReview = null)
        assertTrue(summary.asksToConnect)
        assertTrue(summary.parts.isEmpty())
    }

    @Test
    fun `gmail and calendar both report`() {
        val summary = refetchSummary(ScanResult.Completed, gmailToReview = 0, calendarGranted = true, calendarToReview = 2)
        assertFalse(summary.asksToConnect)
        assertEquals(listOf(RefetchPart.GmailNoNew, RefetchPart.CalendarToReview(2)), summary.parts)
    }

    @Test
    fun `gmail only leaves the calendar out`() {
        assertEquals(
            listOf(RefetchPart.GmailToReview(3)),
            refetchSummary(ScanResult.Completed, gmailToReview = 3, calendarGranted = false, calendarToReview = null).parts,
        )
    }

    @Test
    fun `calendar only leaves gmail out`() {
        assertEquals(listOf(RefetchPart.CalendarNoNew), refetchSummary(null, 0, calendarGranted = true, calendarToReview = 0).parts)
        assertEquals(listOf(RefetchPart.CalendarUnavailable), refetchSummary(null, 0, calendarGranted = true, calendarToReview = null).parts)
    }

    @Test
    fun `each gmail outcome has its own words`() {
        fun gmail(result: ScanResult) = refetchSummary(result, 0, calendarGranted = true, calendarToReview = 0).parts.first()
        assertEquals(RefetchPart.GmailReconnect, gmail(ScanResult.NeedsReconnect))
        assertEquals(RefetchPart.GmailUnavailable, gmail(ScanResult.Offline))
        assertEquals(RefetchPart.GmailMoreToScan, gmail(ScanResult.Partial))
        // A partial scan that left suggestions waiting reports them, as iOS does.
        assertEquals(RefetchPart.GmailToReview(2), refetchSummary(ScanResult.Partial, 2, false, null).parts.single())
        assertEquals(RefetchPart.GmailPending, gmail(ScanResult.NotConnected))
    }
}
