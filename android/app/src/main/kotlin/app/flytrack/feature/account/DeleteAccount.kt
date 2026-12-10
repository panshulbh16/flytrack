package app.flytrack.feature.account

import android.app.NotificationManager
import android.content.Context
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendApi
import app.flytrack.data.remote.BackendException
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.SettingsStore
import app.flytrack.di.IoDispatcher
import app.flytrack.feature.billing.ProSource
import app.flytrack.feature.billing.ProState
import app.flytrack.feature.live.LiveDismissals
import app.flytrack.feature.live.LiveUpdates
import java.io.File
import dagger.Binds
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import javax.inject.Inject

// Account deletion (docs/LAUNCH_CORE_SPEC.md B.4 and B.5). The server does the deleting (Edge Function
// `delete-account`); the app asks, then resets this phone as a sign-out does, and a little more.

/** What the user is told after "Delete my account". */
enum class DeleteAccountOutcome {
    /** The account is gone on the server (or was already gone). This phone must be reset. */
    DELETED,

    /** No connection: nothing was changed. */
    OFFLINE,

    /** Anything else: nothing on this phone was changed; trying again is safe. */
    FAILED,
}

/** The word the user types. The app always sends exactly this. */
const val DELETE_CONFIRM_WORD = "DELETE"

/** The destructive button is enabled only when the trimmed text is the word, in any letter case. */
fun deleteConfirmMatches(input: String): Boolean = input.trim().equals(DELETE_CONFIRM_WORD, ignoreCase = true)

/**
 * Maps the answer of `delete-account` to an outcome.
 * @param status the HTTP status, or null when the request never got an answer (no connection, timeout)
 * @param errorCode the `error` field of the function's JSON body, when there is one
 *
 * 200 is success. 401 `unauthorized` is what a retry gets once the user no longer exists, so it also counts as
 * deleted. A 401 without the function's own code (an expired token refused before the function ran) does not.
 */
fun deleteAccountOutcome(status: Int?, errorCode: String?): DeleteAccountOutcome = when {
    status == null -> DeleteAccountOutcome.OFFLINE
    status in 200..299 -> DeleteAccountOutcome.DELETED
    status == 401 && errorCode == CODE_UNAUTHORIZED -> DeleteAccountOutcome.DELETED
    else -> DeleteAccountOutcome.FAILED
}

/**
 * The "cancel your subscription in Google Play first" notice: shown when Pro comes from a store subscription,
 * or when the app cannot tell where Pro comes from (the server says Pro; that may be a subscription).
 * Not shown for free users, a trip pass (nothing renews) or Pro through someone else's family.
 */
fun showsSubscriptionNotice(pro: ProState): Boolean =
    pro.subscriptionActive || (pro.isPro && (pro.source == ProSource.SUBSCRIPTION || pro.source == ProSource.SERVER))

private const val CODE_UNAUTHORIZED = "unauthorized"

/** Deletes the signed-in account and resets this phone. Never throws (cancellation aside). */
interface AccountDeletion {
    suspend fun delete(): DeleteAccountOutcome
}

/** Everything on this phone that belongs to the deleted account. */
fun interface AccountLocalReset {
    suspend fun run()
}

class BackendAccountDeletion @Inject constructor(
    private val api: BackendApi,
    private val auth: AuthRepository,
    private val reset: AccountLocalReset,
    @IoDispatcher private val io: CoroutineDispatcher,
) : AccountDeletion {

    // NonCancellable: once the request is out, leaving the screen (or the view model being cleared) must not
    // stop the answer from being read or the phone from being reset; a half-done reset leaves a dead session.
    override suspend fun delete(): DeleteAccountOutcome = withContext(io + NonCancellable) {
        // A fresh access token first, so a 401 below can only mean "this user no longer exists".
        when (auth.ensureSignedIn()) {
            AuthResult.Offline -> return@withContext DeleteAccountOutcome.OFFLINE
            AuthResult.NotConfigured -> return@withContext DeleteAccountOutcome.FAILED
            // Failed: the stored session may be refused because an earlier attempt already deleted the user.
            // The function's answer and the check below decide.
            AuthResult.Success, AuthResult.IdentityInUse, is AuthResult.Failed -> Unit
        }
        val answer = try {
            api.invokeFunction(FUNCTION, REQUEST_BODY)
            deleteAccountOutcome(200, null)
        } catch (e: BackendException) {
            when (e) {
                is BackendException.Network -> deleteAccountOutcome(null, null)
                // Any 401: the function's own `unauthorized` (the user is gone) and also the gateway's "Invalid
                // JWT" once the dead account's last access token has expired, which can never be renewed again.
                // Without this a phone whose first attempt deleted the account but missed the answer would
                // stay on a dead session for good. The session check decides, so a living account is never wiped.
                is BackendException.Http -> if (e.status == 401) confirmGone() else deleteAccountOutcome(e.status, e.code)
                is BackendException.NotConfigured, is BackendException.Malformed -> DeleteAccountOutcome.FAILED
            }
        }
        if (answer == DeleteAccountOutcome.DELETED) {
            try {
                reset.run()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // The account is gone either way; a part of the local clean-up failing must not hide that.
            }
        }
        answer
    }

    /**
     * A 401 may mean deleted. Wiping a phone is not undoable, and a guest account cannot be signed in
     * to again, so the app makes sure first: a session the server still renews belongs to a living account.
     */
    private suspend fun confirmGone(): DeleteAccountOutcome = when (auth.sessionStillValid()) {
        false -> deleteAccountOutcome(401, CODE_UNAUTHORIZED)
        true -> DeleteAccountOutcome.FAILED
        null -> DeleteAccountOutcome.OFFLINE
    }

    private companion object {
        const val FUNCTION = "delete-account"
        const val REQUEST_BODY = """{"confirm":"DELETE","platform":"android"}"""
    }
}

/**
 * The local reset of B.5: the sign-out wipe (Room, Gmail access and import state, calendar import state, the
 * stored push registration) plus what sign-out leaves behind: the user's preferences, swiped-away live
 * notifications, shared card images, every notification on screen, the
 * ongoing live notification, the widget and the watch.
 * Scheduled "time to leave" reminders stay queued: at fire time they find no tracked flight and send nothing.
 * The push token itself is not unregistered on the server: the server removed the device rows with the account.
 *
 * Every step runs even when an earlier one fails, and the user's preferences go BEFORE the fresh guest session
 * starts, so nothing the new guest stores (its push registration) is wiped and nothing of the old account is
 * read by it.
 */
class AndroidAccountLocalReset @Inject constructor(
    @ApplicationContext private val context: Context,
    private val auth: AuthRepository,
    private val settings: SettingsStore,
    private val dismissals: LiveDismissals,
    private val live: LiveUpdates,
    /** A guest-merge ticket of this phone (accounts spec A.4.4); its own file, so the wipe does not reach it. */
    private val pendingMerges: PendingMergeStore,
) : AccountLocalReset {
    override suspend fun run() {
        resetStep { settings.clearUserPreferences() }
        resetStep { pendingMerges.clear() }
        resetStep { dismissals.clear() }
        resetStep { File(context.cacheDir, SHARED_CARD_DIR).deleteRecursively() }
        // Drops the dead session without a server call, wipes like sign-out, starts a fresh guest session.
        resetStep { auth.resetAfterAccountDeletion() }
        resetStep { context.getSystemService(NotificationManager::class.java)?.cancelAll() }
        // Room is empty now: this ends the ongoing notification and blanks the widget and the watch.
        resetStep { live.refreshNow() }
    }

    private companion object {
        /** Where share images are written (PassportCardSharer, res/xml/passport_share_paths.xml). */
        const val SHARED_CARD_DIR = "shared_cards"
    }
}

/** Runs one clean-up step; a failure is swallowed so the next step still runs. Cancellation is not swallowed. */
internal suspend fun resetStep(block: suspend () -> Unit) {
    try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        // The other steps still run.
    }
}

@Module
@InstallIn(SingletonComponent::class)
abstract class AccountModule {
    @Binds abstract fun bindAccountDeletion(impl: BackendAccountDeletion): AccountDeletion

    @Binds abstract fun bindAccountLocalReset(impl: AndroidAccountLocalReset): AccountLocalReset
}
