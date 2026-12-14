package app.flytrack.feature.friends

import android.content.ClipDescription
import android.content.ClipboardManager
import androidx.activity.ComponentActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import app.flytrack.R
import app.flytrack.ui.theme.FlyTrackTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowToast

/** The real text field behind the 8 boxes, and the copied code. */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = android.app.Application::class)
class InviteCodeFieldTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test fun editsGoToTheEndAfterAPasteAndATap() {
        var state by mutableStateOf(AcceptInviteUiState())
        compose.setContent {
            FlyTrackTheme {
                AcceptFriendInviteScreen(
                    state = state,
                    onInput = { state = state.copy(input = inviteInput(it, state.input) ?: state.input) },
                    onPaste = {}, onSubmit = {}, onDone = {}, onBack = {}, autoFocus = true,
                )
            }
        }
        val field = compose.onNode(hasSetTextAction())
        compose.runOnIdle { state = AcceptInviteUiState(input = "ABCDEFGH") } // Paste or a link, not the keyboard
        field.performTouchInput { click(Offset(2f, height - 4f)) }
        field.performKeyInput { pressKey(Key.Backspace) }
        compose.runOnIdle { assertEquals("ABCDEFG", state.input) }
        field.performTextInput("0")
        field.performTextInput("X")
        compose.runOnIdle { assertEquals("ABCDEFGX", state.input) }
        field.assertTextContains("Invite code").assertTextContains("ABCDEFGX")
    }

    @Test fun copiedCodeIsHiddenInTheSystemPreviewAndConfirmed() {
        copyText(compose.activity, "Invite code", "ABCD-EFGH", R.string.friends_code_copied, sensitive = true)
        val clip = compose.activity.getSystemService(ClipboardManager::class.java).primaryClip!!
        assertEquals("ABCD-EFGH", clip.getItemAt(0).text)
        assertTrue(clip.description.extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE))
        assertEquals("Code copied", ShadowToast.getTextOfLatestToast())
    }
}
