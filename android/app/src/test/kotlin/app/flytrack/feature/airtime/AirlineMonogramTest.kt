package app.flytrack.feature.airtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.pow

/** Monogram tile colours: docs/AIR_TIME_SPEC.md 3.7 and 11.2 (M1 to M9). */
class AirlineMonogramTest {

    @Test
    fun `M1 curated colours`() {
        assertEquals(0x1F2F86, monogramColor("6E"))
        assertEquals(0xB01E2C, monogramColor("AI"))
        assertEquals(0xB01226, monogramColor("EK"))
        assertEquals(0x003876, monogramColor("B6"))
        assertEquals(43, MONOGRAM_AIRLINES.size)
    }

    @Test
    fun `M2 the code is upper-cased first`() {
        assertEquals(0x1F2F86, monogramColor("6e"))
    }

    @Test
    fun `M3 to M7 other airlines get a palette colour from the FNV-1a hash`() {
        fun check(code: String, hash: Long, index: Int, rgb: Int) {
            assertEquals(code, hash.toUInt(), monogramHash(code))
            assertEquals(code, index, (monogramHash(code) % 12u).toInt())
            assertEquals(code, rgb, monogramColor(code))
        }
        check("ZZ", 924_325_685L, 5, 0x375A5A) // M3
        check("9W", 1_795_108_441L, 1, 0x3F5E8C) // M4
        check("G8", 382_763_450L, 2, 0x2E6474) // M5
        check("XY", 2_014_576_730L, 2, 0x2E6474) // M6
        check("A1", 2_614_480_967L, 11, 0x4A5563) // M7
    }

    @Test
    fun `M8 anything that is not a two-character code gets the generic tile`() {
        listOf("", "6", "ABC", "é1", null, "A ", "a-").forEach { assertNull("$it", monogramColor(it)) }
    }

    @Test
    fun `M9 white text is readable on every tile colour`() {
        val all = MONOGRAM_AIRLINES.map { (code, a) -> code to a.rgb } + MONOGRAM_FALLBACK_PALETTE.mapIndexed { i, c -> "palette $i" to c }
        all.forEach { (name, rgb) ->
            assertTrue("$name #${"%06X".format(rgb)}: ${contrastWithWhite(rgb)}", contrastWithWhite(rgb) >= 4.5)
        }
        MONOGRAM_FALLBACK_PALETTE.forEachIndexed { i, rgb -> assertTrue("palette $i", contrastWithWhite(rgb) >= 6.0) }
        assertEquals(12, MONOGRAM_FALLBACK_PALETTE.size)
    }

    @Test
    fun `the airline name falls back to the table and then the code`() {
        assertEquals("IndiGo Airlines", airlineDisplayName("IndiGo Airlines", "6E"))
        assertEquals("IndiGo", airlineDisplayName(null, "6E"))
        assertEquals("IndiGo", airlineDisplayName(" ", "6e"))
        assertEquals("ZZ", airlineDisplayName(null, "ZZ"))
        assertNull(airlineDisplayName(null, null))
    }

    /** WCAG 2 contrast ratio of white on [rgb]. */
    private fun contrastWithWhite(rgb: Int): Double {
        fun channel(v: Int): Double {
            val c = v / 255.0
            return if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        }
        val l = 0.2126 * channel(rgb shr 16 and 0xFF) + 0.7152 * channel(rgb shr 8 and 0xFF) + 0.0722 * channel(rgb and 0xFF)
        return 1.05 / (l + 0.05)
    }
}
