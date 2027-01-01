package app.flytrack.feature.leave

import app.flytrack.testing.TestData
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class DeliveryRaceTest {
    @get:Rule val dir = TemporaryFolder()

    @Test fun replayFailureAndDistinctOccurrences() {
        assertFalse(postLeaveOnce(dir.root,"A","f",1L) { false })
        assertTrue(postLeaveOnce(dir.root,"A","f",1L) { true })
        assertFalse(postLeaveOnce(java.io.File(dir.root.path),"A","f",1L) { error("replay") })
        assertTrue(postLeaveOnce(dir.root,"B","f",1L) { true })
        assertTrue(postLeaveOnce(dir.root,"A","g",1L) { true })
        assertTrue(postLeaveOnce(dir.root,"A","f",2L) { true })
    }

    @Test fun concurrentLegacyAndReplacementPostOnce() {
        val plan = leavePlan(TestData.flight(), 60, false, TestData.NOW)!!
        val posts = AtomicInteger()
        val ready = CountDownLatch(2)
        val jobs = listOf(WorkManagerLeaveReminderScheduler.workName("f"),
            WorkManagerLeaveReminderScheduler.workName("f","A"))
        assertNotEquals(jobs.first(),jobs.last())
        val workers = jobs.map { key -> FutureTask<Unit> {
            ready.countDown()
            assertTrue(ready.await(5,TimeUnit.SECONDS))
            if (ownsReminder("A","A","A") &&
                reminderDecision(plan,true,plan.reminderAt) is ReminderDecision.Notify) {
                postLeaveOnce(dir.root,"A","f",plan.reminderAt.toEpochMilliseconds()) {
                    posts.incrementAndGet()
                    true
                }
            }
        }.also { Thread(it,key).start() } }
        workers.forEach { it.get(10,TimeUnit.SECONDS) }
        assertEquals(1,posts.get())
    }
}
