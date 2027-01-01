package app.flytrack.push

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class FirstOfferTest {
    private fun offer(written: Boolean = true) = FirstOffer(Any(), CompletableDeferred(written), "row", "flight", PermissionHistory.VERIFIED_FRESH)

    @Test fun noAutomaticLaunchAndOnlyOneExplicitEnable() = runTest {
        val action = offer()
        var calls = 0
        var writes = 0
        repeat(12) {
            assertFalse(action.present({ false }) { error("pre-save") })
            action.enable({ true }, { true }) { calls++ }
        }
        assertEquals(0, calls)
        assertTrue(action.present({ true }) { true })
        assertFalse(action.present({ true }) { true })
        assertEquals(0, calls)
        action.enable({ true }, {
            writes++
            action.enable({ true }, { true }) { calls++ }
            true
        }) { calls++ }
        action.enable({ true }, { true }) { calls++ }
        assertEquals(1, calls)
        assertEquals(1, writes)
        assertFalse(action.active())
    }

    @Test fun interruptedOrUncertainNeverLaunch() = runTest {
        for (case in listOf("seen failed","already asked","deferred","denied","write failed","read failed",
                "not now","leave","background","switch","sheet","closed during write","wrong detail","API32","granted")) {
            val action = offer(case != "seen failed")
            var stable = shouldShowNotificationRationale(if (case == "API32") 32 else 33, case == "granted", false)
            action.present({ stable }) {
                if (case == "read failed") throw java.io.IOException()
                case !in listOf("already asked","deferred","denied")
            }
            if (case in listOf("not now","leave")) action.close()
            if (case == "wrong detail") stable = false
            action.enable({ stable }, {
                if (case == "closed during write") action.close()
                if (case == "write failed") throw java.io.IOException()
                if (case in listOf("background","switch","sheet")) stable = false
                true
            }) { fail(case) }
        }
    }
}
