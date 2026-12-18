package app.flytrack.data.repo

import app.cash.turbine.test
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.testing.FakeAuthGateway
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.IOException

@OptIn(ExperimentalCoroutinesApi::class)
class AuthRepositoryImplTest {
    private val scope = TestScope()
    private var localDataWipes = 0

    private var wipeFails = false

    private fun repo(gateway: FakeAuthGateway) = AuthRepositoryImpl(
        gateway = gateway,
        localUserData = {
            localDataWipes++
            if (wipeFails) error("gmail revoke failed")
        },
        scope = scope.backgroundScope,
        io = UnconfinedTestDispatcher(scope.testScheduler),
    )

    @Test
    fun `definite signed out clears previous account cache before a new guest is published`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        var cachedPreviousAccount = true
        val repository = AuthRepositoryImpl(gateway, {
            assertEquals("wipe must precede creating a replacement identity", 0, gateway.anonymousSignIns)
            cachedPreviousAccount = false
        }, scope.backgroundScope, UnconfinedTestDispatcher(testScheduler))
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        gateway.signOut() // SDK invalid-refresh has established that there is no usable local session.
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        assertEquals(false, cachedPreviousAccount)
        assertEquals("anon-1", repository.currentUserId)
    }

    @Test
    fun `failed cache reset cannot publish a replacement guest and can be retried`() = scope.runTest {
        val gateway = FakeAuthGateway()
        val repository = repo(gateway)
        wipeFails = true
        assertEquals(AuthResult.Failed("Local account reset failed"), repository.ensureSignedIn())
        assertEquals(0, gateway.anonymousSignIns)
        assertNull(repository.currentUserId)
        wipeFails = false
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        assertEquals(2, localDataWipes)
    }

    @Test
    fun `first launch signs in anonymously exactly once`() = scope.runTest {
        val gateway = FakeAuthGateway()
        val repo = repo(gateway)
        assertNull(repo.currentUserId)

        val results = List(3) { async { repo.ensureSignedIn() } }.awaitAll()

        assertEquals(List(3) { AuthResult.Success }, results)
        assertEquals(1, gateway.anonymousSignIns)
        assertEquals("anon-1", repo.currentUserId)
    }

    @Test
    fun `an existing session is reused`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)

        assertEquals(AuthResult.Success, repo.ensureSignedIn())
        assertEquals(0, gateway.anonymousSignIns)
        assertEquals(TestData.USER_ID, repo.currentUserId)
    }

    @Test
    fun `an expired session that cannot be refreshed offline is never replaced by a new anonymous user`() = scope.runTest {
        // The usual offline start: the access token expired while the app was closed.
        val gateway = FakeAuthGateway().signedIn(refreshPending = true)
        gateway.failure = BackendException.Network(IOException("offline"))
        val repo = repo(gateway)

        assertEquals(AuthResult.Offline, repo.ensureSignedIn())

        assertEquals("creating a new user here would orphan every tracked flight", 0, gateway.anonymousSignIns)
        assertEquals(TestData.USER_ID, repo.currentUserId)
        runCurrent() // let the session StateFlow pick up the gateway's state
        assertEquals(SessionState.SignedIn(TestData.USER_ID, isAnonymous = true, email = null), repo.session.value)
    }

    @Test
    fun `an expired session is refreshed once the network is back`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn(refreshPending = true)
        val repo = repo(gateway)

        assertEquals(AuthResult.Success, repo.ensureSignedIn())

        assertEquals(1, gateway.refreshes)
        assertEquals(0, gateway.anonymousSignIns)
        assertEquals(TestData.USER_ID, repo.currentUserId)

        assertEquals(AuthResult.Success, repo.ensureSignedIn())
        assertEquals("a valid session needs no further refresh", 1, gateway.refreshes)
    }

    @Test
    fun `a session that is still loading is reported as offline, not as signed out`() = scope.runTest {
        val gateway = FakeAuthGateway().apply { stillInitializing = true }
        val repo = repo(gateway)

        assertEquals(AuthResult.Offline, repo.ensureSignedIn())
        assertEquals(0, gateway.anonymousSignIns)
    }

    @Test
    fun `session state follows the gateway`() = scope.runTest {
        val gateway = FakeAuthGateway()
        val repo = repo(gateway)

        repo.session.test {
            // Loading is the initial value; the eager collector replaces it with the gateway's state.
            var state = awaitItem()
            if (state == SessionState.Loading) state = awaitItem()
            assertEquals(SessionState.SignedOut, state)

            repo.ensureSignedIn()
            assertEquals(SessionState.SignedIn("anon-1", isAnonymous = true, email = null), awaitItem())

            repo.linkGoogle("id-token")
            assertEquals(SessionState.SignedIn("anon-1", isAnonymous = false, email = "user@example.com", providers = setOf("google")), awaitItem())
        }
    }

    @Test
    fun `a build without backend keys reports NotConfigured and never touches the gateway`() = scope.runTest {
        val gateway = FakeAuthGateway(isConfigured = false)
        val repo = repo(gateway)

        assertEquals(SessionState.NotConfigured, repo.session.value)
        assertEquals(AuthResult.NotConfigured, repo.ensureSignedIn())
        assertEquals(AuthResult.NotConfigured, repo.linkGoogle("id-token"))
        assertEquals(AuthResult.NotConfigured, repo.signOut())
        assertEquals(0, gateway.anonymousSignIns)
        assertNull(repo.currentUserId)
    }

    @Test
    fun `network and server failures are typed`() = scope.runTest {
        val gateway = FakeAuthGateway()
        val repo = repo(gateway)

        gateway.failure = BackendException.Network(IOException("timeout"))
        assertEquals(AuthResult.Offline, repo.ensureSignedIn())

        gateway.failure = BackendException.Http(422, "anonymous_provider_disabled", "Anonymous sign-ins are disabled")
        assertEquals(AuthResult.Failed("Anonymous sign-ins are disabled"), repo.ensureSignedIn())
        assertNull(repo.currentUserId)

        gateway.failure = null
        assertEquals("a later attempt succeeds", AuthResult.Success, repo.ensureSignedIn())
    }

    @Test
    fun `linking Google keeps the user and reports an account that is already in use`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)

        assertEquals(AuthResult.Success, repo.linkGoogle("id-token", nonce = "n"))
        assertEquals(TestData.USER_ID, repo.currentUserId)
        assertEquals(0, localDataWipes)

        gateway.googleAccountInUse = true
        assertEquals(AuthResult.IdentityInUse, repo.linkGoogle("id-token"))
    }

    @Test
    fun `the session carries the identity providers and a server without manual linking is not configured`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) { repo.session.collect {} }
        runCurrent()
        assertEquals(emptySet<String>(), (repo.session.value as SessionState.SignedIn).providers)

        assertEquals(AuthResult.Success, repo.linkGoogle("id-token"))
        runCurrent()
        assertEquals(setOf("google"), (repo.session.value as SessionState.SignedIn).providers)

        val off = FakeAuthGateway().signedIn().apply { manualLinkingDisabled = true }
        assertEquals(AuthResult.NotConfigured, repo(off).linkGoogle("id-token"))
    }

    @Test
    fun `signing in with Google wipes local data only when the user changes`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)

        assertEquals(AuthResult.Success, repo.signInWithGoogle("id-token"))
        assertEquals("google-user", repo.currentUserId)
        assertEquals(1, localDataWipes)

        assertEquals(AuthResult.Success, repo.signInWithGoogle("id-token"))
        assertEquals("same user again: nothing to wipe", 1, localDataWipes)
    }

    @Test
    fun `sign out wipes local data and starts a fresh anonymous session`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)

        assertEquals(AuthResult.Success, repo.signOut())

        assertEquals(1, gateway.signOuts)
        assertEquals(1, localDataWipes)
        assertEquals("anon-1", repo.currentUserId)
    }

    // ---- account deletion (launch core B.5) -------------------------------------------------------

    @Test
    fun `after a deletion the dead session is dropped without a server sign-out and a guest session starts`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)

        assertEquals(AuthResult.Success, repo.resetAfterAccountDeletion())

        assertEquals("the server would only refuse a sign-out of a deleted user", 0, gateway.signOuts)
        assertEquals(1, gateway.localClears)
        assertEquals(1, localDataWipes)
        assertEquals("anon-1", repo.currentUserId)
    }

    @Test
    fun `the local wipe happens even when the new guest session cannot be started`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        gateway.failure = BackendException.Network(IOException("offline"))
        val repo = repo(gateway)

        assertEquals(AuthResult.Offline, repo.resetAfterAccountDeletion())

        assertEquals(1, localDataWipes)
        assertNull("the old user is gone from this phone", repo.currentUserId)
        // The next call that needs a session creates the guest.
        gateway.failure = null
        assertEquals(AuthResult.Success, repo.ensureSignedIn())
        assertEquals("anon-1", repo.currentUserId)
    }

    @Test
    fun `a session the server renews is alive, one it refuses is gone, and offline cannot tell`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)
        assertEquals(true, repo.sessionStillValid())
        assertEquals(1, gateway.refreshes)

        gateway.sessionRevoked = true
        assertEquals(false, repo.sessionStillValid())

        gateway.sessionRevoked = false
        gateway.failure = BackendException.Network(IOException("offline"))
        assertNull(repo.sessionStillValid())
        gateway.failure = BackendException.Http(503, null, "busy")
        assertNull("a busy server is not a refusal", repo.sessionStillValid())
        gateway.failure = BackendException.Http(429, null, "slow down")
        assertNull(repo.sessionStillValid())
        assertEquals("checking never creates a user", 0, gateway.anonymousSignIns)
        assertEquals(TestData.USER_ID, repo.currentUserId)
    }

    @Test
    fun `no session on the phone means there is no account left to protect`() = scope.runTest {
        val gateway = FakeAuthGateway()
        assertEquals(false, repo(gateway).sessionStillValid())
        assertEquals(0, gateway.anonymousSignIns)
    }

    @Test
    fun `a failing part of the wipe still leaves the phone with a fresh guest session`() = scope.runTest {
        val gateway = FakeAuthGateway().signedIn()
        val repo = repo(gateway)
        wipeFails = true

        assertEquals(AuthResult.Success, repo.resetAfterAccountDeletion())

        assertEquals(1, localDataWipes)
        assertEquals("anon-1", repo.currentUserId)
    }
}
