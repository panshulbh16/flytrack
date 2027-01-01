package app.flytrack.push

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.compose.currentStateAsState
import app.flytrack.R
import app.flytrack.data.remote.SupabaseClientProvider
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.data.repo.SettingsStore
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import dagger.hilt.android.lifecycle.HiltViewModel
import io.github.jan.supabase.auth.auth
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.launch
import javax.inject.Inject

internal fun isNotificationPermissionGranted(context: android.content.Context): Boolean =
    Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
        PackageManager.PERMISSION_GRANTED

// A missing local key, a recent sign-up and a false OS rationale are all ambiguous.
// No current app signal proves a pristine permission history. Keep Settings available.
internal enum class PermissionHistory { UNKNOWN, PRIOR_CHOICE, VERIFIED_FRESH }

/** Kept only in the NavHost composition. No route argument, SavedStateHandle or deep link. */
internal class FirstOffer(val generation: Any, val seen: Deferred<Boolean>, val row: String, val flight: String,
    private val history: PermissionHistory = PermissionHistory.UNKNOWN,
) {
    private enum class Stage { WAITING, RESERVING, SHOWN, COMMITTING, DONE }
    private var stage = Stage.WAITING
    fun close() { stage = Stage.DONE }
    fun active() = stage == Stage.SHOWN

    private suspend fun checked(block: suspend () -> Boolean): Boolean = try {
        block()
    } catch (cancel: CancellationException) {
        close()
        throw cancel
    } catch (_: Exception) { false }

    // Main-thread transitions. Reserve before rendering, so dismissal, leaving and death cannot re-offer.
    suspend fun present(stable: () -> Boolean, reserve: suspend () -> Boolean): Boolean {
        if (history != PermissionHistory.VERIFIED_FRESH || stage != Stage.WAITING || !stable()) return false
        stage = Stage.RESERVING
        val ready = checked { seen.await() && stable() && reserve() }
        stage = if (ready && stage == Stage.RESERVING && stable()) Stage.SHOWN else Stage.DONE
        return active()
    }

    suspend fun enable(stable: () -> Boolean, consume: suspend () -> Boolean, launch: () -> Unit) {
        if (!active()) return
        stage = Stage.COMMITTING
        val allowed = stable() && checked(consume) && stage == Stage.COMMITTING && stable()
        close()
        if (allowed) launch()
    }
}

internal val LocalFirstOffer = staticCompositionLocalOf<FirstOffer?> { null }

@HiltViewModel
class NotificationPermissionViewModel @Inject constructor(
    val settings: SettingsStore,
    val auth: AuthRepository,
    private val provider: SupabaseClientProvider,
) : ViewModel() {
    // Read only the existing SDK session. Old or uncertain accounts keep normal Settings access.
    fun current(generation: Any): Boolean {
        if (auth.session.value !== generation || generation !is SessionState.SignedIn ||
            auth.currentUserId != generation.userId || Build.VERSION.SDK_INT < 33) return false
        val user = provider.client?.auth?.currentUserOrNull() ?: return false
        val created = user.createdAt?.toEpochMilliseconds() ?: return false
        val now = System.currentTimeMillis()
        val age = android.os.SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime()
        return user.id == generation.userId && created in (now - age)..now
    }
}

@Composable
internal fun FirstAlertChoice(row: String?, owner: String?, flight: String, ready: Boolean, blocked: Boolean) {
    val offer = LocalFirstOffer.current ?: return
    val model: NotificationPermissionViewModel = hiltViewModel()
    val session by model.auth.session.collectAsStateWithLifecycle()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val phase by lifecycle.currentStateAsState()
    val window = LocalWindowInfo.current
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    val stable = phase == Lifecycle.State.RESUMED && window.isWindowFocused && ready &&
        owner == model.auth.currentUserId && offer.row == row && offer.flight == flight
    InlineFirstOffer(
        offer = offer,
        stable = stable,
        invalid = session !== offer.generation || blocked || (row != null && row != offer.row) ||
            (flight.isNotBlank() && flight != offer.flight),
        eligible = {
            lifecycle.currentState == Lifecycle.State.RESUMED && window.isWindowFocused &&
                owner == model.auth.currentUserId && model.current(offer.generation) &&
                !isNotificationPermissionGranted(context)
        },
        reserve = model.settings::reserveFirstOffer,
        consume = model.settings::consumeFirstOffer,
        request = { launcher.launch(Manifest.permission.POST_NOTIFICATIONS) },
    )
}

@Composable
internal fun InlineFirstOffer(
    offer: FirstOffer, stable: Boolean, invalid: Boolean,
    eligible: () -> Boolean, reserve: suspend () -> Boolean,
    consume: suspend () -> Boolean, request: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var shown by remember(offer) { mutableStateOf(false) }
    val valid by rememberUpdatedState { stable && !invalid && eligible() }
    DisposableEffect(offer) { onDispose { offer.close() } }
    LaunchedEffect(offer, stable, invalid) {
        if (invalid || (shown && !valid())) {
            offer.close()
            shown = false
        } else if (!shown && valid()) {
            shown = offer.present({ valid() }, reserve)
        }
    }
    if (shown && valid() && offer.active()) {
        Column(Modifier.fillMaxWidth().heightIn(max = 192.dp).verticalScroll(rememberScrollState()).padding(12.dp)) {
            Text(stringResource(R.string.tour_offer_alerts), Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            PrimaryButton(text = stringResource(R.string.tour_enable_alerts), onClick = {
                shown = false
                scope.launch {
                    offer.enable({ valid() }, consume, request)
                }
            }, modifier = Modifier.fillMaxWidth())
            SecondaryButton(text = stringResource(R.string.push_permission_later), onClick = {
                offer.close()
                shown = false
            }, modifier = Modifier.fillMaxWidth())
        }
    }
}
