package app.flytrack.feature.onboarding

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FirstRunTourTest {
    @Test fun singleUseCurrentEntryOnly() {
        val a = String(charArrayOf('A'))
        val again = String(charArrayOf('A'))
        val exit = TourExitGate(a)
        assertFalse(exit.take(null,true))
        assertFalse(exit.take("B",true))
        assertFalse(exit.take(again,true))
        assertFalse(exit.take(a,false))
        assertTrue(exit.take(a,true))
        assertFalse(exit.take(a,true))
    }


    @Test
    fun `seen tour is never shown again`() {
        assertEquals(TourDecision.NONE, tourDecision(seen = true, trackedFlightCount = 0, openedFromLink = false))
        assertEquals(TourDecision.NONE, tourDecision(seen = true, trackedFlightCount = null, openedFromLink = false))
        assertEquals(TourDecision.NONE, tourDecision(seen = true, trackedFlightCount = 3, openedFromLink = true))
    }

    @Test
    fun `unknown flight count waits`() {
        assertEquals(TourDecision.WAIT, tourDecision(seen = false, trackedFlightCount = null, openedFromLink = false))
        assertEquals(TourDecision.WAIT, tourDecision(seen = false, trackedFlightCount = null, openedFromLink = true))
    }

    @Test
    fun `a user who already has flights is marked seen silently`() {
        assertEquals(TourDecision.MARK_SEEN_SILENTLY, tourDecision(seen = false, trackedFlightCount = 3, openedFromLink = false))
        assertEquals(TourDecision.MARK_SEEN_SILENTLY, tourDecision(seen = false, trackedFlightCount = 1, openedFromLink = true))
    }

    @Test
    fun `a launch from a link waits for the next plain launch`() {
        assertEquals(TourDecision.NONE, tourDecision(seen = false, trackedFlightCount = 0, openedFromLink = true))
    }

    @Test
    fun `fresh install with no flights shows the tour`() {
        assertEquals(TourDecision.SHOW, tourDecision(seen = false, trackedFlightCount = 0, openedFromLink = false))
    }

    @Test
    fun `three cards, the last one opens Find my flights`() {
        assertEquals(3, TOUR_PAGES)
        assertEquals(TourPrimaryAction.ADD_BY_NUMBER, tourPrimaryAction(0))
        assertEquals(TourPrimaryAction.NEXT, tourPrimaryAction(1))
        assertEquals(TourPrimaryAction.FIND_MY_FLIGHTS, tourPrimaryAction(2))
    }

    @Test
    fun `skip shows on the first two cards only`() {
        assertTrue(tourShowsSkip(0))
        assertTrue(tourShowsSkip(1))
        assertFalse(tourShowsSkip(2))
    }

    @Test
    fun `only a plain launcher start counts as a plain launch`() {
        assertFalse(isLinkLaunch("android.intent.action.MAIN", null, null, null))
        assertFalse(isLinkLaunch(null, null, null, null))
        assertTrue(isLinkLaunch("android.intent.action.VIEW", "https://flightnudge.com/f/abc", null, null))
        assertTrue(isLinkLaunch("android.intent.action.MAIN", "flightnudge://tripit/done", null, null))
        assertTrue(isLinkLaunch("app.flytrack.OPEN_FLIGHT", null, "flight-1", null))
        assertTrue(isLinkLaunch("android.intent.action.MAIN", null, "flight-1", null))
        assertTrue(isLinkLaunch("android.intent.action.MAIN", null, null, "6E2341_2026-12-03"))
        assertTrue(isLinkLaunch("android.intent.action.SEND", null, null, null))
    }
}
