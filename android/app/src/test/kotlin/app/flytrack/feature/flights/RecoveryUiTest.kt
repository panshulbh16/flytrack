package app.flytrack.feature.flights

import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import app.flytrack.feature.settings.*
import app.flytrack.push.*
import app.flytrack.ui.theme.FlyTrackTheme
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w320dp-h780dp-xxhdpi")
class RecoveryUiTest {
    @get:Rule val compose = createComposeRule()

    @Test fun failedRouteAnnouncesAndAllowsDeliberateRetry() {
        val nav = DetailAlertsNavigation(app.flytrack.testing.FakeAuthRepository())
        var calls = 0
        compose.setContent {
            FlyTrackTheme { Column {
                ManageNotifications(true, true, { false }) {
                    nav.tap("row", { true }) {
                        if (++calls == 1) throw IllegalStateException("unavailable")
                    }
                }
            } }
        }
        val button = compose.onNodeWithText("Manage app notifications")
        val message = compose.onNodeWithText("Could not open notification settings. Try again.")
        message.assertDoesNotExist()
        button.performClick()
        compose.waitForIdle()
        assertEquals(1, calls)
        assertFalse(nav.takeFocus("row"))
        message.assertIsDisplayed().assert(SemanticsMatcher.expectValue(
            androidx.compose.ui.semantics.SemanticsProperties.LiveRegion,
            androidx.compose.ui.semantics.LiveRegionMode.Polite))
        button.assertIsEnabled().assertIsFocused().performClick()
        message.assertDoesNotExist()
        assertEquals(2, calls)
        assertTrue(nav.takeFocus("row"))
    }

    @Test fun largeTextFocusAfterReturnWithoutReplay() {
        var resumed by mutableStateOf(true)
        var taps = 0
        var restore = false
        compose.setContent {
            val density = androidx.compose.ui.platform.LocalDensity.current
            CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides
                androidx.compose.ui.unit.Density(density.density, 2f)) {
                FlyTrackTheme { Column {
                    ManageNotifications(true, resumed, { restore }) { taps++; restore = true; true }
                } }
            }
        }
        val action = compose.onNodeWithText("Manage app notifications")
        action.assertIsDisplayed().assertHeightIsAtLeast(48.dp).performClick()
        compose.runOnIdle { resumed = false }
        compose.runOnIdle { resumed = true }
        action.assertIsFocused()
        assertEquals(1, taps)
    }

    @Test fun androidIntentFallbackAndDoubleFailure() {
        val actions = mutableListOf<String?>()
        var failFallback = true
        val context = object : android.content.ContextWrapper(org.robolectric.RuntimeEnvironment.getApplication()) {
            override fun startActivity(intent: android.content.Intent) {
                actions.add(intent.action)
                if (actions.size == 1) throw android.content.ActivityNotFoundException()
                if (failFallback || intent.action != android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    throw SecurityException()
            }
        }
        val source = AndroidNotificationHealthSource(context, FirebaseTokenSource(context))
        val gate = SettingsLaunch()
        assertFalse(gate.open(true, source::openNotificationSettings))
        assertEquals(listOf(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS,
            android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS), actions)
        failFallback = false
        assertTrue(gate.open(true) { source.openChannelSettings("synthetic") })
        assertEquals(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, actions.last())
        assertEquals(4, actions.size)
    }

    @Test fun noSwitchesAndNoAutomaticAction() {
        var taps = 0
        compose.setContent {
            FlyTrackTheme { Column { ManageNotifications(false, true, { false }) { taps++; true } } }
        }
        compose.onNodeWithText("These switches", substring = true).assertDoesNotExist()
        compose.onNodeWithText("Manage app notifications").assertHasClickAction()
        assertEquals(0, taps)
    }

    @Test fun unavailableRetryAndDeniedHideChannels() {
        var state by mutableStateOf(SettingsUiState())
        var opens = 0
        val denied = NotificationHealth(PermissionHealth.DENIED, ChannelHealth.BLOCKED,
            ChannelHealth.BLOCKED, true, DeviceMaker.OTHER, true)
        compose.setContent {
            FlyTrackTheme { Column {
                NotificationSection(state, true, { state = state.copy(health = denied) },
                    { opens++ }, { error("channel") }, { error("channel") }, {})
            } }
        }
        compose.onNodeWithText("Notification status unavailable").assertExists()
        compose.onNodeWithText("Open Android Settings", substring = true).assertExists()
        compose.onNodeWithText("Retry").performClick()
        compose.onNodeWithText("App notifications are off").assertExists()
        compose.onNodeWithText("Gate, delay and cancellation").assertDoesNotExist()
        assertEquals(0, opens)
        compose.onNodeWithText("Open notification settings").performClick()
        assertEquals(1, opens)
    }
}
