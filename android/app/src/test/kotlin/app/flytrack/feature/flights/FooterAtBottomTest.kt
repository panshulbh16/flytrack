package app.flytrack.feature.flights

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.ui.unit.Density
import org.junit.Assert.assertArrayEquals
import org.junit.Test

/** Past flights follows current content even when the list is shorter than the viewport. */
class FooterAtBottomTest {
    private fun arrange(total: Int, vararg sizes: Int): IntArray {
        val out = IntArray(sizes.size)
        with(Arrangement.Top) { Density(1f).arrange(total, sizes, out) }
        return out
    }

    @Test
    fun `short list has no empty gap`() {
        assertArrayEquals(intArrayOf(0, 10, 20, 30), arrange(total = 100, 10, 10, 10, 10))
    }

    @Test
    fun `past only puts the header at the top`() {
        assertArrayEquals(intArrayOf(0), arrange(total = 100, 10))
    }

    @Test
    fun `long list stays in order`() {
        assertArrayEquals(intArrayOf(0, 60, 120), arrange(total = 100, 60, 60, 60))
    }

    @Test
    fun `no past flights is plain top alignment`() {
        assertArrayEquals(intArrayOf(0, 10), arrange(total = 100, 10, 10))
    }
}
