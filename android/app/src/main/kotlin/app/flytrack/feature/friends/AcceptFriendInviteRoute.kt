package app.flytrack.feature.friends

import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.theme.FlyTrackTheme

/**
 * "Enter invite code": type or paste the code (or the whole invite message). A full code typed or pasted connects
 * at once; a code from a link only fills the boxes and waits for Connect.
 */
@Composable
fun AcceptFriendInviteRoute(prefillCode: String?, onDone: () -> Unit, onBack: () -> Unit) {
    val viewModel = hiltViewModel<AcceptInviteViewModel>()
    LaunchedEffect(prefillCode) { viewModel.prefill(prefillCode) }
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    AcceptFriendInviteScreen(
        state = state,
        onInput = viewModel::onInput,
        onPaste = {
            val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip
            val text = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()
            if (!text.isNullOrBlank()) viewModel.onPaste(text)
        },
        onSubmit = viewModel::submit,
        onDone = onDone,
        onBack = onBack,
        autoFocus = prefillCode == null,
    )
}

@Composable
fun AcceptFriendInviteScreen(
    state: AcceptInviteUiState,
    onInput: (String) -> Unit,
    onPaste: () -> Unit,
    onSubmit: () -> Unit,
    onDone: () -> Unit,
    onBack: () -> Unit,
    autoFocus: Boolean = false,
) {
    Scaffold(topBar = { FlyTrackTopBar(title = stringResource(R.string.friends_accept_title), onBack = onBack) }) { padding ->
        val accepted = state.accepted
        if (accepted != null) {
            Column(Modifier.fillMaxSize().padding(padding)) {
                EmptyState(
                    title = stringResource(R.string.friends_accept_done_title, friendName(accepted.displayName)),
                    message = stringResource(R.string.friends_accept_done_message),
                    icon = painterResource(R.drawable.ic_person),
                    actionLabel = stringResource(R.string.friends_view_flights),
                    onAction = onDone,
                )
            }
            return@Scaffold
        }
        Column(
            Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            Text(stringResource(R.string.friends_accept_message), style = MaterialTheme.typography.bodyLarge)
            Spacer(Modifier.height(16.dp))
            InviteCodeBoxes(
                code = state.input,
                onInput = onInput,
                onSubmit = onSubmit,
                errorText = state.error?.let { acceptErrorText(it) },
                busy = state.isSubmitting,
                autoFocus = autoFocus,
            )
            state.error?.let { error ->
                Spacer(Modifier.height(8.dp))
                Text(
                    acceptErrorText(error),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
            Spacer(Modifier.height(8.dp))
            Text(
                stringResource(R.string.friends_code_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            TextButton(onClick = onPaste, enabled = !state.isSubmitting) { Text(stringResource(R.string.friends_action_paste)) }
            Spacer(Modifier.height(8.dp))
            PrimaryButton(
                text = stringResource(R.string.friends_action_add_friend),
                onClick = onSubmit,
                enabled = state.canSubmit,
                loading = state.isSubmitting,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(16.dp))
            Text(
                stringResource(R.string.friends_accept_privacy),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * The code as 8 boxes (4 – 4) drawn by one real text field, so the keyboard, paste, autofill and TalkBack all work
 * on the field itself. The box where the next character goes carries the caret, and the field's own cursor is kept
 * at the end to match it.
 */
@Composable
private fun InviteCodeBoxes(
    code: String,
    onInput: (String) -> Unit,
    onSubmit: () -> Unit,
    errorText: String?,
    busy: Boolean,
    autoFocus: Boolean,
) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    val focusRequester = remember { FocusRequester() }
    LaunchedEffect(autoFocus) { if (autoFocus) focusRequester.requestFocus() }
    // The last value the keyboard sent: keeps its composing state while the text is still the code.
    var field by remember { mutableStateOf(TextFieldValue(code)) }
    val end = TextRange(code.length)
    CompositionLocalProvider(LocalTextSelectionColors provides NoSelectionColors) {
        BasicTextField(
            value = if (field.text == code) field.copy(selection = end) else TextFieldValue(code, end),
            onValueChange = {
                field = it
                onInput(it.text)
            },
            // Read-only rather than disabled while connecting, so the keyboard stays up for a retry.
            readOnly = busy,
            singleLine = true,
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Characters,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Ascii,
                imeAction = ImeAction.Go,
            ),
            keyboardActions = KeyboardActions(onGo = { onSubmit() }),
            interactionSource = interaction,
            modifier = Modifier
                .fillMaxWidth()
                .focusRequester(focusRequester)
                .semantics { if (errorText != null) error(errorText) },
            decorationBox = { innerTextField ->
                Column {
                    Text(
                        stringResource(R.string.friends_code_label),
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Spacer(Modifier.height(8.dp))
                    Box {
                        // The field's own text and cursor are not drawn: the boxes show both.
                        Box(Modifier.alpha(0f)) { innerTextField() }
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            // TalkBack reads the label and the field's text, not each box.
                            modifier = Modifier.alpha(if (busy) 0.5f else 1f).clearAndSetSemantics {},
                        ) {
                            for (index in 0 until INVITE_CODE_LENGTH) {
                                if (index == INVITE_CODE_LENGTH / 2) {
                                    Text("–", color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                CodeBox(
                                    char = code.getOrNull(index),
                                    current = focused && index == minOf(code.length, INVITE_CODE_LENGTH - 1),
                                    isError = errorText != null,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }
            },
        )
    }
}

/** No handles or highlight for the invisible text of [InviteCodeBoxes]. */
private val NoSelectionColors = TextSelectionColors(handleColor = Color.Transparent, backgroundColor = Color.Transparent)

@Composable
private fun CodeBox(char: Char?, current: Boolean, isError: Boolean, modifier: Modifier) {
    val colors = MaterialTheme.colorScheme
    val shape = MaterialTheme.shapes.small
    val stroke = when {
        isError -> colors.error
        current -> colors.primary
        else -> colors.outline
    }
    Box(
        modifier
            .heightIn(min = 56.dp)
            .background(colors.surfaceContainerLow, shape)
            .border(if (current) 2.dp else 1.dp, stroke, shape),
        contentAlignment = Alignment.Center,
    ) {
        if (char != null) {
            Text(char.toString(), style = FlyTrackTheme.type.numeralSmall)
        } else if (current) {
            Box(Modifier.width(2.dp).height(24.dp).background(colors.primary))
        }
    }
}

@Composable
private fun acceptErrorText(error: AcceptError): String = stringResource(
    when (error) {
        AcceptError.INVALID_CODE -> R.string.friends_error_invalid_code
        AcceptError.OWN_CODE -> R.string.friends_error_own_code
        AcceptError.ALREADY_FRIENDS -> R.string.friends_error_already_friends
        AcceptError.RATE_LIMITED -> R.string.invite_error_rate_limited
        AcceptError.FRIEND_LIMIT -> R.string.friends_error_limit
        AcceptError.OFFLINE -> R.string.friends_message_offline
        AcceptError.FAILED -> R.string.friends_message_failed
    },
)

@Preview(showBackground = true)
@Composable
private fun AcceptPreview() {
    FlyTrackTheme {
        AcceptFriendInviteScreen(
            AcceptInviteUiState(input = "ABCDEFG", error = AcceptError.INVALID_CODE),
            onInput = {}, onPaste = {}, onSubmit = {}, onDone = {}, onBack = {},
        )
    }
}
