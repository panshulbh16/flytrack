package app.flytrack.feature.account

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.ui.components.DestructiveConfirmDialog
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.theme.FlyTrackTheme

/** Where Google Play lists the user's subscriptions. */
internal const val PLAY_SUBSCRIPTIONS_URL = "https://play.google.com/store/account/subscriptions"

/**
 * Settings → Account & plan → Delete account (docs/LAUNCH_CORE_SPEC.md B.5). [onDeleted] runs once the
 * account is gone and this phone was reset: the caller goes to My flights.
 */
@Composable
fun DeleteAccountRoute(onBack: () -> Unit, onDeleted: () -> Unit) {
    val viewModel = hiltViewModel<DeleteAccountViewModel>()
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val pro = LocalProState.current
    val context = LocalContext.current
    LaunchedEffect(pro) { viewModel.setPro(pro) }
    LaunchedEffect(state.deleted) {
        if (state.deleted) {
            viewModel.onDeletedHandled()
            Toast.makeText(context, R.string.delete_account_done, Toast.LENGTH_LONG).show()
            onDeleted()
        }
    }
    DeleteAccountScreen(
        state = state,
        onBack = onBack,
        onConfirmTextChange = viewModel::onConfirmTextChange,
        onDelete = viewModel::onDeleteTapped,
        onDialogConfirm = viewModel::onDeleteConfirmed,
        onDialogDismiss = viewModel::onDialogDismissed,
        onManageSubscription = { openSubscriptions(context) },
    )
}

@Composable
fun DeleteAccountScreen(
    state: DeleteAccountUiState,
    onBack: () -> Unit,
    onConfirmTextChange: (String) -> Unit,
    onDelete: () -> Unit,
    onDialogConfirm: () -> Unit,
    onDialogDismiss: () -> Unit,
    onManageSubscription: () -> Unit,
) {
    // While the request runs, back (system and top bar) does nothing: the screen must see the answer.
    BackHandler(enabled = state.working) {}
    Scaffold(
        topBar = {
            FlyTrackTopBar(
                title = stringResource(R.string.delete_account_title),
                onBack = { if (!state.working) onBack() },
            )
        },
    ) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(padding)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Text(
                stringResource(R.string.delete_account_intro),
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(Modifier.height(16.dp))
            FlyCard {
                SectionCaption(stringResource(R.string.delete_account_list_title))
                Spacer(Modifier.height(4.dp))
                // One Text per line, so TalkBack reads the list one line at a time.
                listOf(
                    R.string.delete_account_item_flights,
                    R.string.delete_account_item_people,
                    R.string.delete_account_item_imports,
                    R.string.delete_account_item_alerts,
                ).forEach { item ->
                    Text(
                        stringResource(item),
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp),
                    )
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    stringResource(R.string.delete_account_kept),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (state.showSubscriptionNotice || state.ownsFamily) {
                Spacer(Modifier.height(16.dp))
                FlyCard {
                    if (state.showSubscriptionNotice) {
                        Text(
                            stringResource(R.string.delete_account_subscription_android),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                    if (state.ownsFamily) {
                        if (state.showSubscriptionNotice) Spacer(Modifier.height(8.dp))
                        Text(
                            stringResource(R.string.delete_account_family),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                    if (state.showSubscriptionNotice) {
                        Spacer(Modifier.height(12.dp))
                        SecondaryButton(
                            text = stringResource(R.string.delete_account_manage_subscription),
                            onClick = onManageSubscription,
                            enabled = !state.working,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
            Spacer(Modifier.height(24.dp))
            val confirmLabel = stringResource(R.string.delete_account_confirm_label)
            OutlinedTextField(
                value = state.confirmText,
                onValueChange = onConfirmTextChange,
                modifier = Modifier.fillMaxWidth(),
                label = { Text(confirmLabel) },
                singleLine = true,
                enabled = !state.working,
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.Characters,
                    autoCorrectEnabled = false,
                    imeAction = ImeAction.Done,
                ),
            )
            state.problem?.let { problem ->
                Spacer(Modifier.height(12.dp))
                Text(
                    stringResource(
                        when (problem) {
                            DeleteAccountProblem.OFFLINE -> R.string.delete_account_offline
                            DeleteAccountProblem.FAILED -> R.string.delete_account_failed
                        },
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
            Spacer(Modifier.height(16.dp))
            DeleteButton(state, confirmLabel, onDelete)
            Spacer(Modifier.height(24.dp))
        }
    }
    if (state.confirming) {
        DestructiveConfirmDialog(
            title = stringResource(R.string.delete_account_dialog_title),
            message = stringResource(R.string.delete_account_dialog_message),
            confirmLabel = stringResource(R.string.delete_account_dialog_confirm),
            onConfirm = onDialogConfirm,
            onDismiss = onDialogDismiss,
        )
    }
}

/** The destructive button: error colour, progress while the request runs, the typing hint while disabled. */
@Composable
private fun DeleteButton(state: DeleteAccountUiState, disabledHint: String, onDelete: () -> Unit) {
    val working = stringResource(R.string.delete_account_working)
    Button(
        onClick = onDelete,
        enabled = state.canDelete,
        shape = CircleShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = MaterialTheme.colorScheme.error,
            contentColor = MaterialTheme.colorScheme.onError,
        ),
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 52.dp)
            .semantics {
                when {
                    state.working -> {
                        stateDescription = working
                        liveRegion = LiveRegionMode.Polite
                    }
                    !state.canDelete -> stateDescription = disabledHint
                }
            },
    ) {
        if (state.working) {
            CircularProgressIndicator(
                modifier = Modifier.size(18.dp),
                strokeWidth = 2.dp,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.width(10.dp))
            Text(working, style = MaterialTheme.typography.labelLarge)
        } else {
            Text(stringResource(R.string.delete_account_action), style = MaterialTheme.typography.labelLarge)
        }
    }
}

private fun openSubscriptions(context: Context) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(PLAY_SUBSCRIPTIONS_URL)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        // No browser and no Play Store: nothing to open.
    }
}

@Preview(showBackground = true)
@Composable
private fun DeleteAccountPreview() {
    FlyTrackTheme {
        DeleteAccountScreen(
            state = DeleteAccountUiState(confirmText = "DELETE", showSubscriptionNotice = true, ownsFamily = true),
            onBack = {},
            onConfirmTextChange = {},
            onDelete = {},
            onDialogConfirm = {},
            onDialogDismiss = {},
            onManageSubscription = {},
        )
    }
}
