package app.flytrack.feature.flights

import androidx.compose.ui.unit.Density
import org.junit.Assert.assertArrayEquals
import org.junit.Test

/** "Past flights" is the footer of My flights: at the bottom of a short list, last in a long one. */
class FooterAtBottomTest {
    private fun arrange(tail: Int, total: Int, vararg sizes: Int): IntArray {
        val out = IntArray(sizes.size)
        with(FooterAtBottom(tail)) { Density(1f).arrange(total, sizes, out) }
        return out
    }

    @Test
    fun `short list pushes the tail to the bottom`() {
        assertArrayEquals(intArrayOf(0, 10, 80, 90), arrange(tail = 2, total = 100, 10, 10, 10, 10))
    }

    @Test
    fun `past only puts the header at the bottom`() {
        assertArrayEquals(intArrayOf(90), arrange(tail = 1, total = 100, 10))
    }

    @Test
    fun `long list stays in order`() {
        assertArrayEquals(intArrayOf(0, 60, 120), arrange(tail = 1, total = 100, 60, 60, 60))
    }

    @Test
    fun `no past flights is plain top alignment`() {
        assertArrayEquals(intArrayOf(0, 10), arrange(tail = 0, total = 100, 10, 10))
    }
}
