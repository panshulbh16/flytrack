package app.flytrack.feature.settings

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.model.AlertType
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendConfig
import app.flytrack.data.repo.Appearance
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.ProfileRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.data.repo.SettingsStore
import app.flytrack.feature.account.InMemoryPendingMergeStore
import app.flytrack.feature.account.PendingMergeStore
import app.flytrack.feature.account.isLinked
import app.flytrack.feature.account.signOutAllowed
import app.flytrack.feature.flights.presentation.AlertGroup
import app.flytrack.feature.flights.presentation.AlertToggleUiModel
import app.flytrack.feature.gmailimport.GmailConnection
import app.flytrack.feature.gmailimport.GmailWorkScheduler
import app.flytrack.feature.social.FamilyGrant
import app.flytrack.feature.social.NoSocialStore
import app.flytrack.feature.social.SocialStore
import app.flytrack.push.NotificationHealth
import app.flytrack.push.NotificationHealthSource
import app.flytrack.push.PushAvailability
import app.flytrack.push.PushInitializer
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject
import kotlin.time.Clock

data class SettingsUiState(
    val account: AccountUi = AccountUi.Loading,
    /** Signing out: the account buttons are disabled. */
    val linking: Boolean = false,
    /** False: "Continue with Google" is disabled and the "not set up in this build" note shows. */
    val googleConfigured: Boolean = false,
    val alerts: List<AlertToggleUiModel> = emptyList(),
    val cloudConsent: Boolean = false,
    val health: NotificationHealth? = null,
    val push: PushAvailability = PushAvailability.Checking,
    val versionName: String = "",
    val message: SettingsMessage? = null,
    /** Null while Gmail is not connected: the Gmail section is hidden. */
    val gmail: GmailSettingsUi? = null,
)

data class GmailSettingsUi(val email: String, val autoCheck: Boolean, val needsReconnect: Boolean)

sealed interface AccountUi {
    data object Loading : AccountUi
    data object NotConfigured : AccountUi
    data object SignedOut : AccountUi
    data class Anonymous(val userId: String) : AccountUi
    /** Saved with Google. [userId] is shown as the account ID (a deletion request by email quotes it). */
    data class Google(val email: String?, val userId: String? = null) : AccountUi

    /** Saved, but not with Google (an Apple-only account made on iOS): "Signed in". */
    data class SignedInOther(val userId: String) : AccountUi
}

/** "Delete account" is offered to guests and signed-in accounts, and hidden when there is no backend or no session. */
fun showsDeleteAccount(account: AccountUi): Boolean =
    account is AccountUi.Anonymous || account is AccountUi.Google || account is AccountUi.SignedInOther

/** The account ID shown above "Delete account" (web /delete-account/ asks for it in an email request). */
fun accountIdOf(account: AccountUi): String? = when (account) {
    is AccountUi.Anonymous -> account.userId
    is AccountUi.Google -> account.userId
    is AccountUi.SignedInOther -> account.userId
    else -> null
}

/**
 * The account as Settings shows it (accounts spec A.2, A.4.3): a session counts as saved when it is not anonymous
 * or holds an Apple or Google identity; Google wins the label when present.
 */
fun accountUiOf(session: SessionState): AccountUi = when (session) {
    SessionState.Loading -> AccountUi.Loading
    SessionState.NotConfigured -> AccountUi.NotConfigured
    SessionState.SignedOut -> AccountUi.SignedOut
    is SessionState.SignedIn -> when {
        !isLinked(session) -> AccountUi.Anonymous(session.userId)
        "google" in session.providers || session.providers.isEmpty() -> AccountUi.Google(session.email, session.userId)
        else -> AccountUi.SignedInOther(session.userId)
    }
}

sealed interface SettingsMessage {
    data object Offline : SettingsMessage
    data object Failed : SettingsMessage
    data object SignedOut : SettingsMessage
}

@HiltViewModel
class SettingsViewModel @Inject constructor(
    private val auth: AuthRepository,
    private val profiles: ProfileRepository,
    private val settings: SettingsStore,
    private val defaultAlerts: DefaultAlertPreferences,
    private val healthSource: NotificationHealthSource,
    private val push: PushInitializer,
    private val config: BackendConfig,
    private val clock: Clock,
    private val gmailConnection: GmailConnection,
    private val gmailWork: GmailWorkScheduler,
    version: AppVersion,
    /** P3 B13: a family member is Pro on the server while their own `plan` stays free. */
    private val social: SocialStore = NoSocialStore,
    /** Sign-out drops a pending merge ticket (accounts spec A.4.4). */
    private val pendingMerges: PendingMergeStore = InMemoryPendingMergeStore(),
) : ViewModel() {

    private val health = MutableStateFlow(readHealth())
    private val linking = MutableStateFlow(false)
    private val message = MutableStateFlow<SettingsMessage?>(null)

    private data class Stored(
        val session: SessionState,
        val profile: app.flytrack.core.model.UserProfile?,
        val consent: Boolean,
        val muted: Set<AlertType>,
        val familyGrant: FamilyGrant?,
    )

    private data class Transient(
        val health: NotificationHealth?,
        val push: PushAvailability,
        val linking: Boolean,
        val message: SettingsMessage?,
    )

    private val stored = combine(
        auth.session,
        profiles.observeProfile(),
        settings.cloudTicketParsingConsent,
        defaultAlerts.muted,
        social.familyGrants,
    ) { session, profile, consent, muted, families ->
        Stored(session, profile, consent, muted, (session as? SessionState.SignedIn)?.userId?.let(families::get))
    }

    private val transient = combine(health, push.availability, linking, message) { healthNow, pushNow, isLinking, msg ->
        Transient(healthNow, pushNow, isLinking, msg)
    }

    private val gmail = combine(
        settings.gmailAccountEmail,
        settings.gmailAutoCheck,
        settings.gmailNeedsReconnect,
    ) { email, autoCheck, needsReconnect -> email?.let { GmailSettingsUi(it, autoCheck, needsReconnect) } }

    val uiState: StateFlow<SettingsUiState> = combine(stored, transient, gmail) { storedNow, transientNow, gmailNow ->
        // Own Pro, or Pro through a family (the cached my_family / sync-entitlement grant of this user).
        val signedInUser = (storedNow.session as? SessionState.SignedIn)?.userId
        val viaFamily = signedInUser != null && storedNow.familyGrant?.userId == signedInUser
        val isPro = storedNow.profile?.isPro(clock.now()) == true || viaFamily
        SettingsUiState(
            account = accountUiOf(storedNow.session),
            linking = transientNow.linking,
            googleConfigured = config.isGoogleSignInConfigured,
            alerts = alertToggles(storedNow.muted, isPro),
            cloudConsent = storedNow.consent,
            health = transientNow.health,
            push = transientNow.push,
            versionName = version.name,
            message = transientNow.message,
            gmail = gmailNow,
        )
    }.stateIn(viewModelScope, SharingStarted.Eagerly, SettingsUiState(versionName = version.name))

    init {
        viewModelScope.launch { profiles.refresh() }
    }

    private fun readHealth(): NotificationHealth? = try {
        healthSource.read()
    } catch (_: RuntimeException) { null }

    fun refreshHealth() {
        health.value = readHealth()
    }

    /** Only saved accounts may sign out (accounts spec A.8): a guest would lose everything. */
    fun signOut() {
        if (linking.value || !signOutAllowed(uiState.value.account)) return
        viewModelScope.launch {
            linking.value = true
            push.beforeSignOut()
            val result = auth.signOut()
            // Only once signed out: a sign-out that fails (offline) keeps the user here, and with them the
            // ticket that is the only way left to bring the guest's flights over.
            if (result.isSuccess) pendingMerges.clear()
            linking.value = false
            message.value = if (result.isSuccess) SettingsMessage.SignedOut else result.toMessage(SettingsMessage.SignedOut)
        }
    }

    fun setAlertGroup(group: AlertGroup, enabled: Boolean) {
        if (group.proOnly && uiState.value.alerts.firstOrNull { it.group == group }?.locked == true) return
        viewModelScope.launch { defaultAlerts.setMuted(group.types.toSet(), muted = !enabled) }
    }

    fun setCloudConsent(granted: Boolean) {
        viewModelScope.launch { settings.setCloudTicketParsingConsent(granted) }
    }

    /** Off cancels the background check; on schedules it again. */
    fun setGmailAutoCheck(enabled: Boolean) {
        viewModelScope.launch {
            settings.setGmailAutoCheck(enabled)
            if (enabled) gmailWork.schedule() else gmailWork.cancel()
        }
    }

    /** Revokes Gmail access; deletes suggestions, seen ids and Gmail settings; stops the check; removes notifications. */
    fun disconnectGmail() {
        viewModelScope.launch { gmailConnection.disconnect() }
    }

    val appearance: StateFlow<Appearance> =
        settings.appearance.stateIn(viewModelScope, SharingStarted.Eagerly, Appearance.SYSTEM)

    fun setAppearance(appearance: Appearance) {
        viewModelScope.launch { settings.setAppearance(appearance) }
    }

    fun messageShown() {
        message.value = null
    }

    fun openNotificationSettings() = healthSource.openNotificationSettings()

    fun openChannelSettings(channelId: String) = healthSource.openChannelSettings(channelId)

    fun openBatterySettings() = healthSource.openBatterySettings()
}

interface AppVersion {
    val name: String
}

class BuildAppVersion @Inject constructor() : AppVersion {
    override val name: String = app.flytrack.BuildConfig.VERSION_NAME
}

private fun AuthResult.toMessage(success: SettingsMessage): SettingsMessage = when (this) {
    AuthResult.Success -> success
    AuthResult.Offline -> SettingsMessage.Offline
    AuthResult.NotConfigured, AuthResult.IdentityInUse, is AuthResult.Failed -> SettingsMessage.Failed
}
