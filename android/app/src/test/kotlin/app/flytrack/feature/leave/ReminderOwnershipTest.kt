package app.flytrack.feature.leave

import kotlin.time.Instant
import org.junit.Assert.*
import org.junit.Test

class ReminderOwnershipTest {
    @Test fun onlyTheCurrentTrackingOwnerCanReceiveOrRetime() {
        assertTrue(ownsReminder("A","A","A"))
        assertFalse(ownsReminder("B","B","A"))
        assertFalse(ownsReminder("B","A","A"))
        assertFalse(ownsReminder("A","B","A"))
        assertFalse(ownsReminder(null,"A","A"))
        assertFalse(ownsReminder("A","A",null))
        assertFalse(ownsReminder("B","B",null))
        assertFalse(ownsReminder("","",""))
    }

    @Test fun uniqueJobsSurviveRestartAndCancelWithoutCache() {
        val jobs = mutableMapOf<String,Pair<Instant,String>>()
        var writes = 0
        fun name(id: String, owner: String = "B") = WorkManagerLeaveReminderScheduler.workName(id, owner)
        fun fresh() = ReminderQueue(
            replace = { id, time, owner -> writes++; jobs[name(id, owner)] = time to owner },
            remove = { id, owner -> jobs.remove(name(id, owner)) },
        )
        val first = fresh()
        val time = Instant.fromEpochSeconds(100)
        val later = Instant.fromEpochSeconds(200)
        first.schedule("f",time,"A")
        first.schedule("f",time,"A")
        first.schedule("f",time,"")
        assertEquals(1,writes)
        first.cancel("f","A")
        first.schedule("f",time,"B")
        first.schedule("f",later,"B")
        assertEquals(3,writes)
        assertEquals(mapOf(name("f") to (later to "B")),jobs)
        first.reschedule("f",later,"B")
        first.schedule("f",later,"B")
        assertEquals(4,writes)
        assertEquals(1,jobs.size)
        first.schedule("g",time,"B")
        val cold = fresh()
        cold.cancel("f","B")
        cold.cancel("f","B")
        assertEquals(mapOf(name("g") to (time to "B")),jobs)
        cold.schedule("f",later,"B")
        cold.cancel("f","B")
        cold.schedule("f",later,"B")
        assertEquals(later to "B",jobs[name("f")])
    }
}
