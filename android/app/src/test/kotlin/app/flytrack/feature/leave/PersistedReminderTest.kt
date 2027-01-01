package app.flytrack.feature.leave

import java.io.File
import kotlin.time.Instant
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PersistedReminderTest {
    @get:Rule val dir = TemporaryFolder()

    private fun job(id: String, owner: String): File =
        File(dir.root, WorkManagerLeaveReminderScheduler.workName(id,owner))
    private fun fresh() = ReminderQueue(
        replace = { id, at, owner -> job(id,owner).writeText("$owner:$at") },
        remove = { id, owner -> job(id,owner).delete() },
    )
    @Test fun staleOwnerCancellationCannotDeleteReplacement() {
        val at = Instant.fromEpochSeconds(100)
        fresh().schedule("f",at,"A")
        fresh().schedule("f",at,"B")
        assertTrue(job("f","B").exists())
        assertTrue(job("f","A").exists())
        fresh().cancel("f","A")
        assertFalse(job("f","A").exists())
        assertTrue("B lost its pending job after stale A cancellation", job("f","B").exists())
        fresh().schedule("f",at,"B")
        assertEquals(1, dir.root.listFiles()!!.size)
        fresh().cancel("f","B")
        assertTrue(dir.root.listFiles()!!.isEmpty())
    }
}
