package app.flytrack.feature.flights.ui

import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The belt reveal (spec 6.3) plays once per flight and belt value, whichever screen sees it first. */
class BeltRevealsTest {
    @Before fun setUp() = BeltReveals.clear()

    @After fun tearDown() = BeltReveals.clear()

    @Test
    fun `a belt already known on first sight is not revealed`() {
        BeltReveals.firstSeen("f1", "7")
        assertFalse(BeltReveals.shouldReveal("f1", "7"))
    }

    @Test
    fun `a belt that appears later is revealed once, even when a second screen shows it`() {
        // Home hero sees the flight without a belt.
        BeltReveals.firstSeen("f1", null)
        assertFalse(BeltReveals.shouldReveal("f1", null))
        // The belt arrives while home is visible: one reveal.
        assertTrue(BeltReveals.shouldReveal("f1", "7"))
        // The detail screen opens (its first sight) and then home comes back: no second announcement.
        BeltReveals.firstSeen("f1", "7")
        assertFalse(BeltReveals.shouldReveal("f1", "7"))
        assertFalse(BeltReveals.shouldReveal("f1", "7"))
    }

    @Test
    fun `a belt change is revealed again, per flight`() {
        BeltReveals.firstSeen("f1", "7")
        BeltReveals.firstSeen("f2", null)
        assertTrue(BeltReveals.shouldReveal("f1", "9"))
        assertTrue(BeltReveals.shouldReveal("f2", "3"))
        assertFalse(BeltReveals.shouldReveal("f1", "9"))
    }
}
