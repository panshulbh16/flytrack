package app.flytrack.feature.account

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.flytrack.core.result.AuthResult
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.SettingsStore
import app.flytrack.feature.live.LiveDismissals
import app.flytrack.feature.live.LiveUpdates
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeSettingsStore
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

/** The phone-side reset after an account deletion (docs/LAUNCH_CORE_SPEC.md B.5). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class AccountLocalResetTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val order = mutableListOf<String>()

    private val fakeSettings = FakeSettingsStore()
    private val settings = object : SettingsStore by fakeSettings {
        override suspend fun clearUserPreferences() {
            order += "preferences"
            fakeSettings.clearUserPreferences()
        }
    }
    private var authThrows = false
    private val fakeAuth = FakeAuthRepository()
    private val auth = object : AuthRepository by fakeAuth {
        override suspend fun resetAfterAccountDeletion(): AuthResult {
            order += "session"
            if (authThrows) error("unexpected")
            return fakeAuth.resetAfterAccountDeletion()
        }
    }
    private val live = object : LiveUpdates {
        override suspend fun refreshNow() {
            order += "live"
        }
    }

    private val pendingMerges = InMemoryPendingMergeStore(PendingMerge("t".repeat(43), Long.MAX_VALUE, 2, hasData = true))

    private fun reset() = AndroidAccountLocalReset(context, auth, settings, LiveDismissals(context), live, pendingMerges)

    @Test
    fun `preferences go before the new guest session, then the live surfaces are redrawn`() = runTest {
        val cards = File(context.cacheDir, "shared_cards").apply { mkdirs() }
        File(cards, "card.png").writeText("png")
        LiveDismissals(context).dismiss("f1")

        reset().run()

        assertEquals(listOf("preferences", "session", "live"), order)
        assertEquals(1, fakeAuth.deletionResets)
        assertEquals(1, fakeSettings.clearUserPreferencesCalls)
        assertTrue("swiped-away flights are forgotten", LiveDismissals(context).dismissed.value.isEmpty())
        assertFalse("shared card images are deleted", cards.exists())
        assertEquals("a pending guest merge goes with the account", null, pendingMerges.load())
    }

    @Test
    fun `a failing step does not stop the ones after it`() = runTest {
        authThrows = true
        reset().run()
        assertEquals(listOf("preferences", "session", "live"), order)
    }
}
