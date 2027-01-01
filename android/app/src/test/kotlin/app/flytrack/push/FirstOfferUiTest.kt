package app.flytrack.push

import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w320dp-h560dp-xxhdpi")
class FirstOfferUiTest {
    @get:Rule val compose = createComposeRule()
    private val offer = FirstOffer(Any(), CompletableDeferred(true), "row", "flight", PermissionHistory.VERIFIED_FRESH)
    private var stable by mutableStateOf(false)
    private var modal by mutableStateOf(false)
    private val events = mutableListOf<String>()

    private fun show() {
        compose.setContent {
            FlyTrackTheme {
                InlineFirstOffer(offer,stable,modal,{ true },
                    { events.add("reserved") }, { events.add("persisted") }, { events.add("requested") })
            }
        }
        compose.onNodeWithText("Enable alerts").assertDoesNotExist()
        compose.runOnIdle { assertTrue(events.isEmpty()); stable = true }
        compose.onNodeWithText("Flight saved. Want alerts for changes to this flight?").assertIsDisplayed()
        compose.runOnIdle { assertEquals(listOf("reserved"),events) }
    }

    @Test fun onlyExplicitEnableLaunches() {
        show()
        compose.onNodeWithText("Enable alerts").performClick()
        compose.waitForIdle()
        assertEquals(listOf("reserved","persisted","requested"),events)
        compose.onNodeWithText("Enable alerts").assertDoesNotExist()
    }

    @Test fun noLaunchAfterDeferral() {
        show()
        compose.onNodeWithText("Not now").performScrollTo().performClick()
        compose.onNodeWithText("Enable alerts").assertDoesNotExist()
        assertEquals(listOf("reserved"),events)
    }

    @Test fun competingSheetConsumesOpportunity() {
        show()
        compose.runOnIdle { modal = true }
        compose.runOnIdle { modal = false }
        compose.onNodeWithText("Enable alerts").assertDoesNotExist()
        assertEquals(listOf("reserved"),events)
    }
}
