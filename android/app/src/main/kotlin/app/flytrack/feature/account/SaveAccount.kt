package app.flytrack.feature.account

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendConfig
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.data.repo.SettingsStore
import app.flytrack.di.ApplicationScope
import app.flytrack.feature.settings.AccountUi
import app.flytrack.feature.settings.GoogleSignInAttempt
import app.flytrack.feature.settings.accountUiOf
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration.Companion.days
import kotlin.time.Duration.Companion.minutes

// "Save your account" (docs/ACCOUNTS_RELEASE_SPEC.md A.2, A.3.3, A.4). A guest links Google to the CURRENT
// anonymous user (same user id, so flights, Pro and Air Time stay). When that Google account already owns another
// FlightNudge user, the guest first mints a merge ticket with its own session (the ownership proof), then the phone
// signs in to the existing account and offers to bring the guest's flights over. The server does the moving.

// ---- wire-free types ----------------------------------------------------------------------------------------

/**
 * A merge ticket minted by `begin_guest_merge()` as the guest. Kept in its own store that the user-data wipe does
 * not touch, so a crash between the switch and the merge loses nothing.
 */
data class PendingMerge(
    val ticket: String,
    val expiresAtMillis: Long,
    /** The guest's tracked flights (archived included), for "Flights from this phone: N". */
    val flights: Int,
    /** False: the guest has nothing worth asking about; the merge runs silently. */
    val hasData: Boolean,
)

sealed interface BeginMergeAnswer {
    data class Ticket(val merge: PendingMerge) : BeginMergeAnswer
    data object Offline : BeginMergeAnswer

    /** The server says the caller is not a guest. */
    data object NotGuest : BeginMergeAnswer
    data object Failed : BeginMergeAnswer
}

/** What `merge-guest` reports (A.6, 200). */
data class MergeSummary(
    val flightsMoved: Int = 0,
    val planUpgraded: Boolean = false,
    val restorePurchases: Boolean = false,
    val forwardingAddressChanged: Boolean = false,
    val calendarLinkChanged: Boolean = false,
)

sealed interface MergeAnswer {
    /** 200, also a replay of a finished merge. */
    data class Merged(val summary: MergeSummary) : MergeAnswer

    /** 404 ticket_not_found, 409 same_account / guest_not_anonymous: the ticket can never be used. */
    data object TicketGone : MergeAnswer
    data object Offline : MergeAnswer

    /** 5xx or anything else; retrying with the same ticket is safe. */
    data object Failed : MergeAnswer
}

/** The merge backend: RPC `begin_guest_merge` and Edge Function `merge-guest`. Never throws (cancellation aside). */
interface AccountMergeGateway {
    /** As the CURRENT (guest) user. */
    suspend fun beginGuestMerge(): BeginMergeAnswer

    /** As the CURRENT (signed-in) user. */
    suspend fun merge(ticket: String): MergeAnswer
}

/** The one pending merge ticket of this phone. NOT cleared by the user-data wipe; sign-out and deletion clear it. */
interface PendingMergeStore {
    val pending: Flow<PendingMerge?>
    suspend fun load(): PendingMerge?
    suspend fun save(merge: PendingMerge)
    suspend fun clear()
}

/** What the app does after the user changed or data moved in. Never throws. */
interface AccountSwitchEffects {
    /** The phone now belongs to another (signed-in) user: load their flights and profile. */
    suspend fun afterSwitch()

    /** Data moved into the signed-in user: reload, and hand store purchases over when [summary] says so. */
    suspend fun afterMerge(summary: MergeSummary)
}

// ---- state ----------------------------------------------------------------------------------------------------

sealed interface SaveAccountPhase {
    data object Idle : SaveAccountPhase

    /** Credential Manager is showing. */
    data object Authorizing : SaveAccountPhase
    data object Linking : SaveAccountPhase

    /** Minting the merge ticket as the guest. */
    data object PreparingSwitch : SaveAccountPhase

    /** Signing in to the account that owns the Google identity. */
    data object Switching : SaveAccountPhase

    /** Signed in; asking whether to bring the guest's flights over. */
    data class OfferMerge(val merge: PendingMerge) : SaveAccountPhase
    data class Merging(val silent: Boolean) : SaveAccountPhase
}

sealed interface SaveAccountMessage {
    data object Saved : SaveAccountMessage
    data object NoCredential : SaveAccountMessage
    data object NotConfigured : SaveAccountMessage
    data object Offline : SaveAccountMessage
    data object Failed : SaveAccountMessage
    data object IdentityInUse : SaveAccountMessage
    data object MergeLater : SaveAccountMessage
    data class Merged(val summary: MergeSummary) : SaveAccountMessage
    data object MergeGone : SaveAccountMessage
    data object MergeFailed : SaveAccountMessage
}

data class SaveAccountState(
    val phase: SaveAccountPhase = SaveAccountPhase.Idle,
    val message: SaveAccountMessage? = null,
) {
    /** Buttons are disabled and "Saving your account…" / "Bringing your flights over…" shows. */
    val isBusy: Boolean get() = phase != SaveAccountPhase.Idle && phase !is SaveAccountPhase.OfferMerge
}

// ---- pure helpers ---------------------------------------------------------------------------------------------

private val LINK_PROVIDERS = setOf("apple", "google")

/** A.2: saved = not anonymous, or holding an Apple or Google identity (whatever GoTrue did with `is_anonymous`). */
fun isLinked(isAnonymous: Boolean, providers: Set<String>): Boolean = !isAnonymous || providers.any { it in LINK_PROVIDERS }

fun isLinked(session: SessionState.SignedIn): Boolean = isLinked(session.isAnonymous, session.providers)

/** Sign out is offered only to saved accounts: a guest who signs out loses everything. */
fun signOutAllowed(account: AccountUi): Boolean = account is AccountUi.Google || account is AccountUi.SignedInOther

/** How long "Not now" on the save card hides it. */
val SAVE_CARD_SNOOZE = 14.days

/** The save card shows for a guest with at least one tracked flight, unless dismissed less than 14 days ago. */
fun showsSaveCard(account: AccountUi, trackedCount: Int, dismissedAtMillis: Long?, nowMillis: Long): Boolean =
    account is AccountUi.Anonymous &&
        trackedCount >= 1 &&
        (dismissedAtMillis == null || nowMillis - dismissedAtMillis > SAVE_CARD_SNOOZE.inWholeMilliseconds)

/** The "Bring over flights from this phone" row: a stored ticket that has not expired. */
fun pendingMergeVisible(merge: PendingMerge?, nowMillis: Long): Boolean = merge != null && merge.expiresAtMillis > nowMillis

/**
 * The row in Settings → Account & plan: only for a saved account. A guest can hold a ticket only after a crash
 * between minting it and switching (the ticket is then its own), and `merge-guest` refuses a guest caller (403),
 * so the row would fail on every tap until the ticket expired.
 */
fun showsPendingMergeRow(account: AccountUi, merge: PendingMerge?, nowMillis: Long): Boolean =
    signOutAllowed(account) && pendingMergeVisible(merge, nowMillis)

/**
 * Runs the Credential Manager [request] and always reports an outcome to [report], so the machine never stays in
 * `Authorizing`: when the UI scope is cancelled (the activity is recreated, say on rotation, while Credential
 * Manager shows) it reports [GoogleSignInAttempt.Cancelled] before rethrowing; an unexpected exception (a token
 * that cannot be parsed, say) becomes [GoogleSignInAttempt.Failed].
 */
suspend fun requestGoogleAttempt(request: suspend () -> GoogleSignInAttempt, report: (GoogleSignInAttempt) -> Unit) {
    val attempt = try {
        request()
    } catch (e: CancellationException) {
        report(GoogleSignInAttempt.Cancelled)
        throw e
    } catch (e: Exception) {
        GoogleSignInAttempt.Failed(e.message)
    }
    report(attempt)
}

// ---- the machine ----------------------------------------------------------------------------------------------

/**
 * The save/merge state machine (A.3.3 table, Google only on Android). No Android types. Every event that does not
 * fit the current phase is ignored, so a second tap while busy does nothing. Transitions are compare-and-set, so
 * it is safe to call from any thread.
 */
class SaveAccountMachine(
    private val auth: AuthRepository,
    private val merges: AccountMergeGateway,
    private val store: PendingMergeStore,
    private val effects: AccountSwitchEffects,
    private val googleConfigured: () -> Boolean,
    private val nowMillis: () -> Long,
) {
    private val _state = MutableStateFlow(SaveAccountState())
    val state: StateFlow<SaveAccountState> = _state.asStateFlow()

    /** The ID token of the current attempt: the link attempt's token is reused for the sign-in (A.2). */
    @Volatile private var idToken: String? = null

    /**
     * "Continue with Google". True = the caller opens Credential Manager now and reports back with [onAttempt].
     * False when busy, or when this build has no Google sign-in (the message says so).
     */
    fun begin(): Boolean {
        if (!googleConfigured()) {
            if (_state.value.phase == SaveAccountPhase.Idle) show(SaveAccountMessage.NotConfigured)
            return false
        }
        return move(SaveAccountPhase.Idle, SaveAccountPhase.Authorizing, message = null)
    }

    /** What Credential Manager returned. */
    suspend fun onAttempt(attempt: GoogleSignInAttempt) {
        if (_state.value.phase != SaveAccountPhase.Authorizing) return
        when (attempt) {
            GoogleSignInAttempt.Cancelled -> move(SaveAccountPhase.Authorizing, SaveAccountPhase.Idle)
            GoogleSignInAttempt.NoCredential -> move(SaveAccountPhase.Authorizing, SaveAccountPhase.Idle, SaveAccountMessage.NoCredential)
            GoogleSignInAttempt.NotConfigured -> move(SaveAccountPhase.Authorizing, SaveAccountPhase.Idle, SaveAccountMessage.NotConfigured)
            is GoogleSignInAttempt.Failed -> move(SaveAccountPhase.Authorizing, SaveAccountPhase.Idle, SaveAccountMessage.Failed)
            is GoogleSignInAttempt.Token -> if (move(SaveAccountPhase.Authorizing, SaveAccountPhase.Linking)) guarded { link(attempt.idToken) }
        }
    }

    private suspend fun link(token: String) {
        idToken = token
        when (val result = auth.linkGoogle(token)) {
            AuthResult.Success -> {
                effects.afterSwitch()
                finish(SaveAccountMessage.Saved)
            }
            AuthResult.IdentityInUse -> {
                _state.value = SaveAccountState(SaveAccountPhase.PreparingSwitch)
                prepareSwitch()
            }
            else -> finish(result.toMessage())
        }
    }

    private suspend fun prepareSwitch() {
        when (val answer = merges.beginGuestMerge()) {
            is BeginMergeAnswer.Ticket -> {
                store.save(answer.merge)
                _state.value = SaveAccountState(SaveAccountPhase.Switching)
                switchTo(answer.merge)
            }
            // A linked user hit "in use": only possible after the MVP line ("Add Google" on a saved account).
            BeginMergeAnswer.NotGuest -> finish(SaveAccountMessage.IdentityInUse)
            // No sign-in happens: the phone stays on the guest, nothing is lost.
            BeginMergeAnswer.Offline -> finish(SaveAccountMessage.Offline)
            BeginMergeAnswer.Failed -> finish(SaveAccountMessage.Failed)
        }
    }

    private suspend fun switchTo(merge: PendingMerge) {
        val token = idToken ?: return finish(SaveAccountMessage.Failed)
        val result = auth.signInWithGoogle(token)
        if (result != AuthResult.Success) {
            // Still the guest. The ticket is harmless (it expires) but useless without the switch.
            store.clear()
            return finish(result.toMessage())
        }
        idToken = null
        effects.afterSwitch()
        if (merge.hasData) {
            _state.value = SaveAccountState(SaveAccountPhase.OfferMerge(merge))
        } else {
            _state.value = SaveAccountState(SaveAccountPhase.Merging(silent = true))
            runMerge(merge.ticket, silent = true)
        }
    }

    /** "Bring them over" on the merge offer. */
    suspend fun acceptMerge() {
        val offer = _state.value.phase as? SaveAccountPhase.OfferMerge ?: return
        if (!move(offer, SaveAccountPhase.Merging(silent = false))) return
        guarded { runMerge(offer.merge.ticket, silent = false) }
    }

    /** "Not now" on the merge offer: the ticket stays for the Settings row. */
    fun notNow() {
        val offer = _state.value.phase as? SaveAccountPhase.OfferMerge ?: return
        move(offer, SaveAccountPhase.Idle, SaveAccountMessage.MergeLater)
    }

    /** "Bring over flights from this phone" in Settings → Account & plan. */
    suspend fun resumePendingMerge() {
        if (!move(SaveAccountPhase.Idle, SaveAccountPhase.Merging(silent = false), message = null)) return
        guarded {
            val merge = store.load()
            if (merge == null || merge.expiresAtMillis <= nowMillis()) {
                store.clear()
                finish(SaveAccountMessage.MergeGone)
            } else {
                runMerge(merge.ticket, silent = false)
            }
        }
    }

    /**
     * The gateways promise not to throw, but a busy phase that an unexpected exception skips past would leave the
     * one machine of the app busy for good (every later tap ignored). Back to idle with "failed"; a stored ticket
     * stays for the Settings row.
     */
    private suspend fun guarded(block: suspend () -> Unit) {
        try {
            block()
        } catch (e: CancellationException) {
            finish(null)
            throw e
        } catch (_: Exception) {
            finish(SaveAccountMessage.Failed)
        }
    }

    private suspend fun runMerge(ticket: String, silent: Boolean) {
        when (val answer = merges.merge(ticket)) {
            is MergeAnswer.Merged -> {
                store.clear()
                effects.afterMerge(answer.summary)
                finish(if (silent) null else SaveAccountMessage.Merged(answer.summary))
            }
            MergeAnswer.TicketGone -> {
                store.clear()
                finish(if (silent) null else SaveAccountMessage.MergeGone)
            }
            // The ticket stays: Settings offers the merge again.
            MergeAnswer.Offline, MergeAnswer.Failed -> finish(if (silent) null else SaveAccountMessage.MergeFailed)
        }
    }

    /** The message was shown (snackbar). */
    fun messageShown() {
        while (true) {
            val current = _state.value
            if (current.message == null || _state.compareAndSet(current, current.copy(message = null))) return
        }
    }

    private fun finish(message: SaveAccountMessage?) {
        idToken = null
        _state.value = SaveAccountState(SaveAccountPhase.Idle, message)
    }

    private fun show(message: SaveAccountMessage) {
        while (true) {
            val current = _state.value
            if (_state.compareAndSet(current, current.copy(message = message))) return
        }
    }

    /**
     * Moves from exactly [from] to [to] with [message] (null clears the last one); false, and nothing changes,
     * when the phase is something else.
     */
    private fun move(from: SaveAccountPhase, to: SaveAccountPhase, message: SaveAccountMessage? = null): Boolean {
        while (true) {
            val current = _state.value
            if (current.phase != from) return false
            if (_state.compareAndSet(current, SaveAccountState(to, message))) return true
        }
    }

    private fun AuthResult.toMessage(): SaveAccountMessage = when (this) {
        AuthResult.Success -> SaveAccountMessage.Saved
        AuthResult.Offline -> SaveAccountMessage.Offline
        AuthResult.NotConfigured -> SaveAccountMessage.NotConfigured
        AuthResult.IdentityInUse -> SaveAccountMessage.IdentityInUse
        is AuthResult.Failed -> SaveAccountMessage.Failed
    }
}

// ---- app wiring -----------------------------------------------------------------------------------------------

/**
 * The one machine of the app, so the card on My flights, the sheet and Settings share it, and a merge keeps
 * running when the user leaves the screen (application scope).
 */
@Singleton
class SaveAccountController @Inject constructor(
    auth: AuthRepository,
    merges: AccountMergeGateway,
    val pendingMerges: PendingMergeStore,
    effects: AccountSwitchEffects,
    config: BackendConfig,
    clock: Clock,
    @ApplicationScope private val scope: CoroutineScope,
) {
    val machine = SaveAccountMachine(
        auth = auth,
        merges = merges,
        store = pendingMerges,
        effects = effects,
        googleConfigured = { config.isGoogleSignInConfigured },
        nowMillis = { clock.now().toEpochMilliseconds() },
    )

    val state: StateFlow<SaveAccountState> get() = machine.state

    fun begin(): Boolean = machine.begin()
    fun onAttempt(attempt: GoogleSignInAttempt) { scope.launch { machine.onAttempt(attempt) } }
    fun acceptMerge() { scope.launch { machine.acceptMerge() } }
    fun notNow() = machine.notNow()
    fun resumePendingMerge() { scope.launch { machine.resumePendingMerge() } }
    fun messageShown() = machine.messageShown()
}

/** Reloads after a switch or merge, like the app shell after launch. */
class LiveAccountSwitchEffects @Inject constructor(
    private val flights: FlightRepository,
    private val profiles: app.flytrack.data.repo.ProfileRepository,
    private val billing: app.flytrack.feature.billing.BillingGateway,
    private val pro: dagger.Lazy<app.flytrack.feature.billing.ProRepository>,
) : AccountSwitchEffects {
    override suspend fun afterSwitch() {
        resetStep { flights.refresh() }
        resetStep { profiles.refresh() }
    }

    override suspend fun afterMerge(summary: MergeSummary) {
        resetStep { flights.refresh() }
        if (summary.restorePurchases) {
            // The guest's store purchases now belong to this user on the server; tell the store SDK too.
            resetStep { billing.syncPurchases() }
            resetStep { pro.get().syncEntitlement() }
        } else {
            resetStep { profiles.refresh() }
        }
    }
}

/** What My flights needs for the save card. */
data class SaveCardUi(val visible: Boolean = false)

/** Per-screen access to the shared [SaveAccountController], plus the save card rule for My flights. */
@HiltViewModel
class SaveAccountViewModel @Inject constructor(
    private val controller: SaveAccountController,
    auth: AuthRepository,
    flights: FlightRepository,
    private val settings: SettingsStore,
    private val clock: Clock,
) : ViewModel() {

    val state: StateFlow<SaveAccountState> = controller.state

    val pendingMerge: StateFlow<PendingMerge?> =
        controller.pendingMerges.pending.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    val saveCard: StateFlow<SaveCardUi> = combine(
        auth.session,
        flights.observeTrackedFlights().map { it.size },
        settings.saveCardDismissedAtMillis,
        minuteTicks(),
    ) { session, tracked, dismissedAt, now ->
        SaveCardUi(showsSaveCard(accountUiOf(session), tracked, dismissedAt, now))
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), SaveCardUi())

    fun begin(): Boolean = controller.begin()
    fun onAttempt(attempt: GoogleSignInAttempt) = controller.onAttempt(attempt)
    fun acceptMerge() = controller.acceptMerge()
    fun notNow() = controller.notNow()
    fun resumePendingMerge() = controller.resumePendingMerge()
    fun messageShown() = controller.messageShown()

    /** "Not now" on the save card. */
    fun dismissCard() {
        viewModelScope.launch { settings.setSaveCardDismissedAtMillis(clock.now().toEpochMilliseconds()) }
    }

    private fun minuteTicks(): Flow<Long> = flow {
        while (true) {
            emit(clock.now().toEpochMilliseconds())
            delay(1.minutes)
        }
    }
}

/** A [PendingMergeStore] in memory: the default where no merge can happen (previews, tests). */
class InMemoryPendingMergeStore(initial: PendingMerge? = null) : PendingMergeStore {
    private val value = MutableStateFlow(initial)
    override val pending: Flow<PendingMerge?> = value
    var clears = 0
        private set

    override suspend fun load(): PendingMerge? = value.value
    override suspend fun save(merge: PendingMerge) {
        value.value = merge
    }

    override suspend fun clear() {
        clears++
        value.value = null
    }
}
