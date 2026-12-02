package app.flytrack.feature.profile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Display name cleaning and initials: docs/AIR_TIME_SPEC.md 7 and 11.2 (I1 to I8). */
class InitialsTest {

    private fun check(input: String, clean: String, initials: String?) {
        assertEquals(input, clean, cleanDisplayName(input))
        assertEquals(input, initials, initials(input))
    }

    @Test fun `I1 two words`() = check("Panshul Bharadwaj", "Panshul Bharadwaj", "PB")

    @Test fun `I2 one word, trimmed`() = check("  asha  ", "asha", "A")

    @Test fun `I3 first and last word`() = check("Mary Jane Watson", "Mary Jane Watson", "MW")

    @Test
    fun `I4 empty names have no initials`() {
        check("", "", null)
        check("   ", "", null)
        assertNull(initials(null))
    }

    @Test fun `I5 a combining accent stays with its letter`() = check("émile zola", "émile zola", "ÉZ")

    @Test fun `I6 direction overrides are removed and spaces collapsed`() = check("A‮B  C", "AB C", "AC")

    @Test fun `I7 accented letters are upper-cased`() = check("émile zola", "émile zola", "ÉZ")

    @Test
    fun `I8 the limit is 40 characters`() {
        val forty = "Abcdefghi ".repeat(4).trim() + "j"
        assertEquals(40, displayNameLength(forty))
        assertTrue(isDisplayNameValid(forty))
        assertFalse(isDisplayNameValid(forty + "k"))
        assertEquals("AA", initials(forty + "k"))
        assertTrue("an empty name clears the name", isDisplayNameValid("  "))
        // The limit counts what the user sees: forty accented letters typed as two code points each.
        assertTrue(isDisplayNameValid("é".repeat(40)))
        assertFalse(isDisplayNameValid("é".repeat(41)))
    }

    @Test
    fun `control characters and isolates are removed`() {
        assertEquals("AB", cleanDisplayName("A\u0000\u007F⁦⁩B"))
        assertEquals("A B", cleanDisplayName("A   B"))
        assertEquals("AB", cleanDisplayName("A\nB"))
    }
}
