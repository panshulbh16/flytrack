package app.flytrack.feature.account

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.feature.billing.ProState
import app.flytrack.feature.family.FamilyRepository
import app.flytrack.feature.family.FamilyResult
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject

/** Why the last attempt did not delete the account. */
enum class DeleteAccountProblem { OFFLINE, FAILED }

data class DeleteAccountUiState(
    val confirmText: String = "",
    /** The request is running: the button shows progress and back is disabled. */
    val working: Boolean = false,
    val problem: DeleteAccountProblem? = null,
    /** "Cancel your subscription in Google Play first". */
    val showSubscriptionNotice: Boolean = false,
    /** The user owns a family group: its members lose Pro from this plan. */
    val ownsFamily: Boolean = false,
    /** Asks for the last confirm dialog. */
    val confirming: Boolean = false,
    /** The account is gone and this phone was reset: leave the screen. Consumed with [DeleteAccountViewModel.onDeletedHandled]. */
    val deleted: Boolean = false,
) {
    /** The destructive button. */
    val canDelete: Boolean get() = !working && !deleted && deleteConfirmMatches(confirmText)
}

@HiltViewModel
class DeleteAccountViewModel @Inject constructor(
    private val deletion: AccountDeletion,
    private val families: FamilyRepository,
) : ViewModel() {

    private val _uiState = MutableStateFlow(DeleteAccountUiState())
    val uiState: StateFlow<DeleteAccountUiState> = _uiState.asStateFlow()

    init {
        // One read of the user's own family; a failure only means the extra line is not shown.
        viewModelScope.launch {
            val family = (families.myFamily() as? FamilyResult.Ok)?.value
            if (family?.isOwner == true) _uiState.update { it.copy(ownsFamily = true) }
        }
    }

    /** The Pro state the app already holds (no extra call). */
    fun setPro(pro: ProState) {
        _uiState.update { it.copy(showSubscriptionNotice = showsSubscriptionNotice(pro)) }
    }

    fun onConfirmTextChange(text: String) {
        if (_uiState.value.working) return
        _uiState.update { it.copy(confirmText = text.take(MAX_CONFIRM_LENGTH), problem = null) }
    }

    /** "Delete my account": opens the last confirm dialog. */
    fun onDeleteTapped() {
        if (_uiState.value.canDelete) _uiState.update { it.copy(confirming = true, problem = null) }
    }

    fun onDialogDismissed() {
        _uiState.update { it.copy(confirming = false) }
    }

    /** "Delete" in the dialog. */
    fun onDeleteConfirmed() {
        val state = _uiState.value
        if (!state.canDelete) {
            _uiState.update { it.copy(confirming = false) }
            return
        }
        _uiState.update { it.copy(confirming = false, working = true, problem = null) }
        viewModelScope.launch {
            val outcome = deletion.delete()
            _uiState.update {
                when (outcome) {
                    DeleteAccountOutcome.DELETED -> it.copy(working = false, deleted = true, confirmText = "")
                    DeleteAccountOutcome.OFFLINE -> it.copy(working = false, problem = DeleteAccountProblem.OFFLINE)
                    DeleteAccountOutcome.FAILED -> it.copy(working = false, problem = DeleteAccountProblem.FAILED)
                }
            }
        }
    }

    fun onDeletedHandled() {
        _uiState.update { it.copy(deleted = false) }
    }

    private companion object {
        const val MAX_CONFIRM_LENGTH = 24
    }
}
