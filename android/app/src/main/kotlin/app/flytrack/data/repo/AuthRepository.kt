package app.flytrack.data.repo

import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.AuthGateway
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.RemoteAuthState
import app.flytrack.di.ApplicationScope
import app.flytrack.di.IoDispatcher
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.IOException
import javax.inject.Inject

sealed interface SessionState {
    /** The stored session is still being read. */
    data object Loading : SessionState

    /** The build has no backend keys: show the "backend not configured" state. */
    data object NotConfigured : SessionState

    /** No session yet (first launch offline) or the user was signed out. */
    data object SignedOut : SessionState

    data class SignedIn(
        val userId: String,
        /** GoTrue's `is_anonymous`. Whether the account counts as saved is [isLinked] (accounts spec A.2). */
        val isAnonymous: Boolean,
        val email: String?,
        /** Identity providers of the user (`google`, `apple`, ...); empty for a guest. */
        val providers: Set<String> = emptySet(),
    ) : SessionState
}

interface AuthRepository {
    val session: StateFlow<SessionState>

    /** The signed-in user's id, null when signed out or not configured. */
    val currentUserId: String?

    /**
     * Makes sure there is a usable session: signs in anonymously on first launch, and renews an
     * expired access token (returns [AuthResult.Offline] when that needs a connection that is not
     * there; the user stays signed in). Cheap when already signed in; safe to call concurrently
     * and before every network operation.
     */
    suspend fun ensureSignedIn(): AuthResult

    /**
     * Attaches the Google account behind [idToken] (from Credential Manager) to the current
     * anonymous user, keeping the user id and all tracked flights.
     * Never wipes anything. Returns [AuthResult.IdentityInUse] when that Google account already owns another
     * FlightNudge user (the save-account flow then mints a merge ticket and calls [signInWithGoogle]), and
     * [AuthResult.NotConfigured] when the server has manual linking switched off.
     */
    suspend fun linkGoogle(idToken: String, nonce: String? = null): AuthResult

    /** Switches to the user owning the Google account. Local data of the previous user is wiped. */
    suspend fun signInWithGoogle(idToken: String, nonce: String? = null): AuthResult

    /**
     * Signs out, wipes all locally cached user data and starts a fresh anonymous session, so the
     * app always has a user. Unregister the device token (DeviceRepository) BEFORE calling this.
     */
    suspend fun signOut(): AuthResult

    /**
     * Account deletion (launch core B.5): asks the server whether the stored session can still be renewed.
     * True = the account still exists; false = the server refuses the session (the user is gone);
     * null = cannot tell right now (offline, server trouble). Never creates a user.
     */
    suspend fun sessionStillValid(): Boolean?

    /**
     * The server has deleted this account. Drops the stored session without calling the server, wipes all
     * locally cached user data exactly as [signOut] does, and starts a fresh guest session. The wipe always
     * happens; the result only says whether the new guest session could be started (it is started later by
     * [ensureSignedIn] otherwise).
     */
    suspend fun resetAfterAccountDeletion(): AuthResult
}

/** Wipes everything cached for the signed-in user (tracked flights, profile, flight cache, Gmail import state). */
fun interface LocalUserData {
    suspend fun clear()
}

class AuthRepositoryImpl @Inject constructor(
    private val gateway: AuthGateway,
    private val localUserData: LocalUserData,
    @ApplicationScope scope: CoroutineScope,
    @IoDispatcher private val io: CoroutineDispatcher,
) : AuthRepository {

    // Serialises sign-in so two callers at app start cannot create two anonymous users.
    private val mutex = Mutex()

    override val session: StateFlow<SessionState> =
        if (!gateway.isConfigured) {
            MutableStateFlow(SessionState.NotConfigured)
        } else {
            gateway.state.map { state ->
                when (state) {
                    RemoteAuthState.Initializing -> SessionState.Loading
                    RemoteAuthState.SignedOut -> SessionState.SignedOut
                    // Also while a token refresh is pending: the user and the cached data are still theirs.
                    is RemoteAuthState.SignedIn ->
                        SessionState.SignedIn(
                            userId = state.session.userId,
                            isAnonymous = state.session.isAnonymous,
                            email = state.session.email,
                            providers = state.session.providers,
                        )
                }
            }.stateIn(scope, SharingStarted.Eagerly, SessionState.Loading)
        }

    override val currentUserId: String? get() = gateway.currentSession()?.userId

    override suspend fun ensureSignedIn(): AuthResult = command {
        mutex.withLock {
            when (val state = gateway.awaitState()) {
                // A new anonymous user is created ONLY when there is certainly no session. Doing it while a
                // stored session merely fails to refresh would silently replace the user's account.
                RemoteAuthState.SignedOut -> {
                    // A rejected refresh can clear the SDK session while Room still belongs to
                    // the previous user. Finish that wipe before publishing any replacement guest.
                    try {
                        localUserData.clear()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        throw LocalAccountResetFailed()
                    }
                    gateway.signInAnonymously()
                }
                is RemoteAuthState.SignedIn -> if (state.refreshPending) gateway.refreshSession()
                RemoteAuthState.Initializing -> throw BackendException.Network(IOException("session not loaded"))
            }
        }
    }

    override suspend fun linkGoogle(idToken: String, nonce: String?): AuthResult = command {
        gateway.linkGoogleIdToken(idToken, nonce)
    }

    override suspend fun signInWithGoogle(idToken: String, nonce: String?): AuthResult = command {
        mutex.withLock {
            val previousUser = gateway.currentSession()?.userId
            gateway.signInWithGoogleIdToken(idToken, nonce)
            if (gateway.currentSession()?.userId != previousUser) localUserData.clear()
        }
    }

    override suspend fun signOut(): AuthResult = command {
        mutex.withLock {
            gateway.signOut()
            localUserData.clear()
            gateway.signInAnonymously()
        }
    }

    override suspend fun sessionStillValid(): Boolean? {
        if (!gateway.isConfigured) return null
        return withContext(io) {
            mutex.withLock {
                try {
                    when (gateway.awaitState()) {
                        is RemoteAuthState.SignedIn -> {
                            gateway.refreshSession()
                            true
                        }
                        // No session on this phone at all: there is nothing left that could be an account.
                        RemoteAuthState.SignedOut -> false
                        RemoteAuthState.Initializing -> null
                    }
                } catch (e: BackendException) {
                    // Only a clear refusal of the session counts as "gone". A busy or broken server does not.
                    if (e is BackendException.Http && e.status in 400..499 && e.status != 408 && e.status != 429) false else null
                }
            }
        }
    }

    override suspend fun resetAfterAccountDeletion(): AuthResult {
        if (!gateway.isConfigured) return AuthResult.NotConfigured
        return withContext(io) {
            mutex.withLock {
                try {
                    gateway.clearLocalSession()
                } catch (_: BackendException) {
                    // The local wipe below must still happen.
                }
                try {
                    localUserData.clear()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // A failing part of the wipe (Gmail revoke, say) must not leave the phone without a session.
                }
                try {
                    gateway.signInAnonymously()
                    AuthResult.Success
                } catch (e: BackendException) {
                    e.toAuthResult()
                }
            }
        }
    }

    private suspend fun command(block: suspend () -> Unit): AuthResult {
        if (!gateway.isConfigured) return AuthResult.NotConfigured
        return withContext(io) {
            try {
                block()
                AuthResult.Success
            } catch (e: BackendException) {
                e.toAuthResult()
            } catch (_: LocalAccountResetFailed) {
                AuthResult.Failed("Local account reset failed")
            }
        }
    }

    private fun BackendException.toAuthResult(): AuthResult = when (this) {
        is BackendException.NotConfigured -> AuthResult.NotConfigured
        is BackendException.Network -> AuthResult.Offline
        is BackendException.Http -> when (code) {
            AuthGateway.CODE_IDENTITY_ALREADY_EXISTS -> AuthResult.IdentityInUse
            AuthGateway.CODE_MANUAL_LINKING_DISABLED -> AuthResult.NotConfigured
            else -> AuthResult.Failed(message)
        }
        is BackendException.Malformed -> AuthResult.Failed(message)
    }

    private class LocalAccountResetFailed : Exception()
}
