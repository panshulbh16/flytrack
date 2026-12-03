package app.flytrack.feature.account

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.settings.GoogleIdTokenRequester
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.theme.FlyTrackTheme
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.launch

// Screens of "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.4.5, A.8, A.9).

@EntryPoint
@InstallIn(SingletonComponent::class)
interface SaveAccountEntryPoint {
    fun googleSignIn(): GoogleIdTokenRequester
}

/** Starts "Continue with Google": opens Credential Manager when the machine accepts the tap. */
@Composable
fun rememberContinueWithGoogle(viewModel: SaveAccountViewModel): () -> Unit {
    val context = LocalContext.current
    val requester = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, SaveAccountEntryPoint::class.java).googleSignIn()
    }
    val scope = rememberCoroutineScope()
    return remember(viewModel, requester, context) {
        {
            val activity = context.findActivity()
            if (activity != null && viewModel.begin()) {
                scope.launch { requestGoogleAttempt({ requester.request(activity) }, viewModel::onAttempt) }
            }
        }
    }
}

private fun Context.findActivity(): Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is Activity) return current
        current = current.baseContext
    }
    return null
}

/** The card on My flights, below the hero: shown by [showsSaveCard]. Reads as one element plus its two buttons. */
@Composable
fun SaveAccountCard(onSave: () -> Unit, onDismiss: () -> Unit, modifier: Modifier = Modifier) {
    FlyCard(modifier = modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.Top) {
            Icon(
                painter = painterResource(R.drawable.ic_person),
                contentDescription = null,
                tint = FlyTrackTheme.accentText,
                modifier = Modifier.size(24.dp),
            )
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}) {
                Text(
                    text = stringResource(R.string.save_card_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.semantics { heading() },
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = stringResource(R.string.save_card_body),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            PrimaryButton(text = stringResource(R.string.save_card_action), onClick = onSave, modifier = Modifier.weight(1f))
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.save_card_dismiss)) }
        }
    }
}

/** Messages that close the sheet (the work is done); the others are shown inside it so the user can try again. */
private fun SaveAccountMessage.closesSheet(): Boolean = when (this) {
    SaveAccountMessage.Saved, is SaveAccountMessage.Merged, SaveAccountMessage.MergeLater,
    SaveAccountMessage.MergeGone, SaveAccountMessage.MergeFailed,
    -> true
    SaveAccountMessage.NoCredential, SaveAccountMessage.NotConfigured, SaveAccountMessage.Offline,
    SaveAccountMessage.Failed, SaveAccountMessage.IdentityInUse,
    -> false
}

/**
 * The sheet (save content, then the merge offer) and the messages as snackbars on [snackbars]. [sheetRequested]:
 * the user opened the sheet (card button); the merge offer opens it on its own, also over Settings.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SaveAccountHost(
    viewModel: SaveAccountViewModel,
    sheetRequested: Boolean,
    onSheetClosed: () -> Unit,
    snackbars: SnackbarHostState,
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val continueWithGoogle = rememberContinueWithGoogle(viewModel)
    val phase = state.phase
    val offering = phase is SaveAccountPhase.OfferMerge || phase == SaveAccountPhase.Merging(silent = false)
    val message = state.message
    // Signed in to the saved account and the guest had nothing to bring: the sheet's work is done.
    val switchedSilently = phase == SaveAccountPhase.Merging(silent = true)
    val visible = (sheetRequested || offering) && !switchedSilently && (message == null || !message.closesSheet())

    LaunchedEffect(sheetRequested, switchedSilently, message) {
        if (sheetRequested && (switchedSilently || message?.closesSheet() == true)) onSheetClosed()
    }

    val texts = SaveMessageTexts.current()
    LaunchedEffect(message, visible) {
        val shown = message ?: return@LaunchedEffect
        if (visible) return@LaunchedEffect // errors are shown inside the sheet
        snackbars.showSnackbar(texts.of(shown))
        if (shown is SaveAccountMessage.Merged && (shown.summary.forwardingAddressChanged || shown.summary.calendarLinkChanged)) {
            snackbars.showSnackbar(texts.addressChanged)
        }
        // Cleared only after showing: clearing first would change this effect's key and cancel the snackbar.
        viewModel.messageShown()
    }

    if (!visible) return
    // While saving or merging the sheet stays put: the answer decides what comes next.
    val busy by rememberUpdatedState(state.isBusy)
    val sheetState = rememberModalBottomSheetState(
        skipPartiallyExpanded = true,
        confirmValueChange = { it != SheetValue.Hidden || !busy },
    )
    ModalBottomSheet(
        onDismissRequest = {
            when {
                // Closing the offer is "Not now": the ticket stays for the Settings row (its message closes the sheet).
                phase is SaveAccountPhase.OfferMerge -> viewModel.notNow()
                !state.isBusy -> {
                    viewModel.messageShown()
                    onSheetClosed()
                }
            }
        },
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp).padding(bottom = 32.dp)) {
            if (offering) {
                MergeOfferContent(
                    flights = (phase as? SaveAccountPhase.OfferMerge)?.merge?.flights,
                    busy = state.isBusy,
                    onAccept = viewModel::acceptMerge,
                    onLater = viewModel::notNow,
                )
            } else {
                SaveContent(
                    busy = state.isBusy,
                    error = message?.takeIf { !it.closesSheet() }?.let { texts.of(it) },
                    onContinueWithGoogle = continueWithGoogle,
                )
            }
        }
    }
}

@Composable
private fun SaveContent(busy: Boolean, error: String?, onContinueWithGoogle: () -> Unit) {
    Text(
        text = stringResource(R.string.save_sheet_title),
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.semantics { heading() },
    )
    Spacer(Modifier.height(8.dp))
    Text(
        text = stringResource(R.string.save_sheet_body),
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    Spacer(Modifier.height(20.dp))
    PrimaryButton(
        text = stringResource(R.string.save_continue_google),
        onClick = onContinueWithGoogle,
        enabled = !busy,
        modifier = Modifier.fillMaxWidth(),
    )
    if (busy) BusyLine(stringResource(R.string.save_working))
    error?.let {
        Spacer(Modifier.height(12.dp))
        Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
    }
    Spacer(Modifier.height(16.dp))
    Text(
        text = stringResource(R.string.save_sheet_privacy),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun MergeOfferContent(flights: Int?, busy: Boolean, onAccept: () -> Unit, onLater: () -> Unit) {
    Text(
        text = stringResource(R.string.merge_offer_title),
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.semantics { heading() },
    )
    Spacer(Modifier.height(8.dp))
    Text(
        text = stringResource(R.string.merge_offer_body),
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    flights?.let {
        Spacer(Modifier.height(8.dp))
        Text(stringResource(R.string.merge_offer_count, it), style = MaterialTheme.typography.bodyLarge)
    }
    Spacer(Modifier.height(20.dp))
    PrimaryButton(
        text = stringResource(R.string.merge_offer_accept),
        onClick = onAccept,
        enabled = !busy,
        modifier = Modifier.fillMaxWidth(),
    )
    Spacer(Modifier.height(8.dp))
    SecondaryButton(
        text = stringResource(R.string.merge_offer_later),
        onClick = onLater,
        enabled = !busy,
        modifier = Modifier.fillMaxWidth(),
    )
    if (busy) BusyLine(stringResource(R.string.merge_working))
}

@Composable
private fun BusyLine(text: String) {
    Spacer(Modifier.height(12.dp))
    Row(verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Spacer(Modifier.width(12.dp))
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}

/** The English texts of the messages, read once in composition so effects can use them. */
private class SaveMessageTexts(
    val saved: String,
    val noCredential: String,
    val notConfigured: String,
    val offline: String,
    val failed: String,
    val identityInUse: String,
    val mergeLater: String,
    val merged: String,
    val mergeGone: String,
    val mergeFailed: String,
    val addressChanged: String,
) {
    fun of(message: SaveAccountMessage): String = when (message) {
        SaveAccountMessage.Saved -> saved
        SaveAccountMessage.NoCredential -> noCredential
        SaveAccountMessage.NotConfigured -> notConfigured
        SaveAccountMessage.Offline -> offline
        SaveAccountMessage.Failed -> failed
        SaveAccountMessage.IdentityInUse -> identityInUse
        SaveAccountMessage.MergeLater -> mergeLater
        is SaveAccountMessage.Merged -> merged
        SaveAccountMessage.MergeGone -> mergeGone
        SaveAccountMessage.MergeFailed -> mergeFailed
    }

    companion object {
        @Composable
        fun current() = SaveMessageTexts(
            saved = stringResource(R.string.save_done),
            noCredential = stringResource(R.string.save_no_credential),
            notConfigured = stringResource(R.string.save_not_configured),
            offline = stringResource(R.string.save_offline),
            failed = stringResource(R.string.save_failed),
            identityInUse = stringResource(R.string.save_identity_in_use),
            mergeLater = stringResource(R.string.merge_later),
            merged = stringResource(R.string.merge_done),
            mergeGone = stringResource(R.string.merge_gone),
            mergeFailed = stringResource(R.string.merge_failed),
            addressChanged = stringResource(R.string.merge_address_changed),
        )
    }
}
