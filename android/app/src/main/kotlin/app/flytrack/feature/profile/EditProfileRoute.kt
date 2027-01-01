package app.flytrack.feature.profile

import android.widget.Toast
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.PrimaryButton

@Composable
fun RequiredNameDialog(owner: String) {
    val model: EditProfileViewModel = hiltViewModel(key = "required-name-$owner")
    val state by model.uiState.collectAsStateWithLifecycle()
    androidx.compose.ui.window.Dialog(
        onDismissRequest = {},
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
    ) {
        EditProfileScreen(state, null, model::onTextChange, model::save)
    }
}

/** Entry point of Edit profile, opened from the profile menu's header. */
@Composable
fun EditProfileRoute(onBack: () -> Unit, viewModel: EditProfileViewModel = hiltViewModel()) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    LaunchedEffect(state.saved) {
        if (state.saved) {
            // The screen closes, so "Saved" is said by a toast that outlives it.
            haptics.performHapticFeedback(HapticFeedbackType.Confirm)
            Toast.makeText(context, R.string.profile_saved, Toast.LENGTH_SHORT).show()
            onBack()
        }
    }
    EditProfileScreen(state = state, onBack = onBack, onTextChange = viewModel::onTextChange, onSave = viewModel::save)
}

@Composable
fun EditProfileScreen(
    state: EditProfileUiState,
    onBack: (() -> Unit)?,
    onTextChange: (String) -> Unit,
    onSave: () -> Unit,
) {
    Scaffold(topBar = { FlyTrackTopBar(title = stringResource(R.string.profile_edit_title), onBack = onBack) }) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(padding)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            val shownName = state.cleaned.ifEmpty { null }
            // The avatar follows the typing. Its label is the full name, not the initials.
            ProfileAvatar(
                name = shownName,
                size = 72.dp,
                textStyle = MaterialTheme.typography.headlineMedium,
                modifier = if (shownName != null) Modifier.semantics { contentDescription = shownName } else Modifier,
            )
            Spacer(Modifier.height(24.dp))
            val nameType = ContentType.PersonFullName
            OutlinedTextField(
                value = state.text,
                onValueChange = onTextChange,
                modifier = Modifier.fillMaxWidth().semantics { contentType = nameType },
                label = { Text(stringResource(R.string.profile_name_label)) },
                supportingText = {
                    Text(stringResource(when {
                        state.cleaned.isEmpty() -> R.string.profile_name_required
                        state.tooLong -> R.string.profile_name_too_long
                        else -> R.string.profile_name_helper
                    }))
                },
                isError = state.tooLong || state.cleaned.isEmpty(),
                singleLine = true,
                enabled = !state.saving,
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.Words,
                    autoCorrectEnabled = false,
                    imeAction = ImeAction.Done,
                ),
                keyboardActions = KeyboardActions(onDone = { if (state.canSave) onSave() }),
            )
            if (state.failed) {
                Spacer(Modifier.height(12.dp))
                Text(
                    stringResource(R.string.profile_save_failed),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
            Spacer(Modifier.height(24.dp))
            PrimaryButton(
                text = stringResource(R.string.profile_save),
                onClick = onSave,
                enabled = state.canSave,
                loading = state.saving,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}
