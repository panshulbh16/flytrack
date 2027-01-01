package app.flytrack.push

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import app.flytrack.data.repo.DataStoreSettingsStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class PermissionHistoryTest {
    @get:Rule val folder = TemporaryFolder()

    private fun scenario(history: PermissionHistory? = null, asked: Boolean? = null,
                         switchDuringCommit: Boolean = false, expected: Int = 0) = runTest {
        val settings = DataStoreSettingsStore(PreferenceDataStoreFactory.create(scope = backgroundScope) {
            File(folder.root, "settings.preferences_pb")
        })
        settings.setFirstRunTourSeen(true)
        if (asked != null) settings.setNotificationPermissionAsked(asked)
        val original = Any()
        var current = original
        val seen = CompletableDeferred(true)
        val offer = if (history == null) FirstOffer(original, seen, "row", "flight")
                    else FirstOffer(original, seen, "row", "flight", history)
        val stable = { current === offer.generation }
        var launches = 0
        var reservations = 0
        val shown = offer.present(stable) { reservations++; settings.reserveFirstOffer() }
        assertEquals(history == PermissionHistory.VERIFIED_FRESH && asked != true, shown)
        assertEquals(if (history == PermissionHistory.VERIFIED_FRESH) 1 else 0, reservations)
        assertEquals(0, launches)
        repeat(3) {
            offer.enable(stable, {
                val ok = settings.consumeFirstOffer()
                if (switchDuringCommit) current = Any()
                ok
            }) { launches++ }
        }
        assertEquals(expected, launches)
        if (!shown) assertEquals(asked == true, settings.notificationPermissionAsked.first())
    }

    @Test fun upgradeMissingDenialKey() = scenario()
    @Test fun restoreWithFalseKeyIsAmbiguous() = scenario(PermissionHistory.UNKNOWN, false)
    @Test fun previousChoiceOverridesMissingKey() = scenario(PermissionHistory.PRIOR_CHOICE)
    @Test fun persistedDenialOverridesFreshFixture() = scenario(PermissionHistory.VERIFIED_FRESH, true)
    @Test fun accountSwitchDuringCommit() = scenario(PermissionHistory.VERIFIED_FRESH, switchDuringCommit = true)
    @Test fun verifiedFixtureDuplicateTap() = scenario(PermissionHistory.VERIFIED_FRESH, expected = 1)
}
