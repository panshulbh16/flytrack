package app.flytrack.feature.profile

import app.flytrack.data.remote.AuthGateway
import app.flytrack.data.remote.RemoteAuthState
import app.flytrack.data.remote.RemoteSession
import kotlinx.coroutines.flow.combine
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.result.ActionResult
import app.flytrack.data.repo.ProfileRepository
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject

data class EditProfileUiState(
    /** The field as typed. */
    val text: String = "",
    /** The name saved on the server, cleaned; "" for none. */
    val stored: String = "",
    val saving: Boolean = false,
    /** The last save failed: an inline notice, the typed text stays. */
    val failed: Boolean = false,
    /** The save went through: the screen closes and says "Saved". */
    val saved: Boolean = false,
) {
    /** What would be saved. */
    val cleaned: String get() = cleanDisplayName(text)
    val tooLong: Boolean get() = !isDisplayNameValid(text)

    /** Save is offered only for a valid name that differs from the stored one. */
    val canSave: Boolean get() = !saving && !tooLong && cleaned != stored
}

/** Edit profile: one field, the display name friends see (docs/AIR_TIME_SPEC.md section 7). */
@HiltViewModel
class EditProfileViewModel @Inject constructor(
    private val profiles: ProfileRepository,
    auth: AuthGateway,
) : ViewModel() {

    private val _uiState = MutableStateFlow(EditProfileUiState())
    val uiState: StateFlow<EditProfileUiState> = _uiState.asStateFlow()

    private var edited = false

    init {
        viewModelScope.launch {
            // The cached profile fills the field at once; a row that is not cached yet is fetched.
            val cached = profiles.observeProfile().first()
            if (cached == null) profiles.refresh()
            val profile = cached ?: profiles.observeProfile().filterNotNull().first()
            val name = cleanDisplayName(profile.displayName.orEmpty())
            val initial = name.ifEmpty { auth.currentSession().prefillFor(profile.id).orEmpty() }
            _uiState.update { if (edited) it.copy(stored = name) else it.copy(text = initial, stored = name) }
        }
    }

    fun onTextChange(text: String) {
        edited = true
        _uiState.update { it.copy(text = text, failed = false) }
    }

    fun save() {
        val state = _uiState.value
        if (!state.canSave) return
        val name = state.cleaned
        _uiState.update { it.copy(saving = true, failed = false) }
        viewModelScope.launch {
            // An empty name is stored as null: the name is cleared.
            val result = profiles.updateDisplayName(name.ifEmpty { null })
            _uiState.update {
                if (result == ActionResult.Success) {
                    it.copy(saving = false, stored = name, saved = true)
                } else {
                    it.copy(saving = false, failed = true)
                }
            }
        }
    }
}

/** The signed-in user's display name for the profile button on the tab roots; null for none. */
@HiltViewModel
class ProfileBadgeViewModel @Inject constructor(profiles: ProfileRepository, auth: AuthGateway) : ViewModel() {
    val displayName: StateFlow<String?> = profiles.observeProfile()
        .combine(auth.state) { profile, state ->
            val session = (state as? RemoteAuthState.SignedIn)?.session
            if (profile == null || profile.id != session?.userId) null
            else profile.displayName?.let(::cleanDisplayName)?.ifEmpty { null } ?: session.prefillFor(profile.id)
        }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)
}

internal fun RemoteSession?.prefillFor(id: String): String? =
    this?.takeIf { !it.isAnonymous && it.userId == id }?.suggestedName?.let(::cleanDisplayName)
        ?.takeIf { it.isNotEmpty() && '@' !in it && isDisplayNameValid(it) }
