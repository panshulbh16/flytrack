package app.flytrack.feature.account

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendConfig
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.DataStorePendingMergeStore
import app.flytrack.data.remote.FlyTrackJson
import app.flytrack.data.remote.SupabaseAccountMergeGateway
import app.flytrack.data.remote.beginMergeFailure
import app.flytrack.data.remote.mergeFailure
import app.flytrack.data.remote.parseBeginMerge
import app.flytrack.data.remote.parseMerge
import app.flytrack.data.repo.SessionState
import app.flytrack.feature.settings.AccountUi
import app.flytrack.feature.settings.GoogleSignInAttempt
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeBackendApi
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeFlightRepository
import app.flytrack.testing.FakeSettingsStore
import app.flytrack.testing.MainDispatcherRule
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException
import kotlin.time.Duration.Companion.days
import kotlin.time.Duration.Companion.hours

/** docs/ACCOUNTS_RELEASE_SPEC.md A.3.3 table (Google only on Android), A.4, A.10. */
@OptIn(ExperimentalCoroutinesApi::class)
class SaveAccountTest {
    @get:Rule val main = MainDispatcherRule()
    @get:Rule val folder = TemporaryFolder()

    private val now = 1_800_000_000_000L
    private val ticket = "A".repeat(43)
    private val withData = PendingMerge(ticket, expiresAtMillis = now + 7.days.inWholeMilliseconds, flights = 3, hasData = true)
    private val empty = withData.copy(flights = 0, hasData = false)

    private val auth = FakeAuthRepository()
    private val merges = FakeMerges()
    private val store = InMemoryPendingMergeStore()
    private val effects = FakeEffects()
    private var googleConfigured = true

    private val machine = SaveAccountMachine(auth, merges, store, effects, { googleConfigured }, { now })

    private val phase get() = machine.state.value.phase
    private val message get() = machine.state.value.message

    private suspend fun tapAndGetToken(token: String = "id-token") {
        assertTrue(machine.begin())
        assertEquals(SaveAccountPhase.Authorizing, phase)
        machine.onAttempt(GoogleSignInAttempt.Token(token))
    }

    // ---- authorizing ---------------------------------------------------------------------------------------

    @Test
    fun `cancel is quiet and the other Credential Manager answers have their message`() = runTest {
        assertTrue(machine.begin())
        machine.onAttempt(GoogleSignInAttempt.Cancelled)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertNull(message)

        machine.begin()
        machine.onAttempt(GoogleSignInAttempt.NoCredential)
        assertEquals(SaveAccountMessage.NoCredential, message)

        machine.begin()
        assertNull("a new attempt clears the last message", message)
        machine.onAttempt(GoogleSignInAttempt.Failed("boom"))
        assertEquals(SaveAccountMessage.Failed, message)

        machine.begin()
        machine.onAttempt(GoogleSignInAttempt.NotConfigured)
        assertEquals(SaveAccountMessage.NotConfigured, message)
        assertEquals(emptyList<String>(), auth.linkedIdTokens)
    }

    @Test
    fun `without Google sign-in in the build nothing opens`() {
        googleConfigured = false
        assertFalse(machine.begin())
        assertEquals(SaveAccountPhase.Idle, phase)
        assertEquals(SaveAccountMessage.NotConfigured, message)
    }

    @Test
    fun `a second tap while busy does nothing and stray events are ignored`() = runTest {
        assertTrue(machine.begin())
        assertFalse(machine.begin())
        machine.acceptMerge()
        machine.notNow()
        assertEquals(SaveAccountPhase.Authorizing, phase)

        machine.onAttempt(GoogleSignInAttempt.Cancelled)
        machine.onAttempt(GoogleSignInAttempt.Token("late"))
        assertEquals("a token outside Authorizing is ignored", emptyList<String>(), auth.linkedIdTokens)
    }

    // ---- linking -------------------------------------------------------------------------------------------

    @Test
    fun `linking keeps the guest's user and says saved`() = runTest {
        tapAndGetToken()
        assertEquals(listOf("id-token"), auth.linkedIdTokens)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertEquals(SaveAccountMessage.Saved, message)
        assertEquals(TestData.USER_ID, auth.currentUserId)
        assertEquals(0, merges.begins)
        assertTrue(auth.signedInIdTokens.isEmpty())
    }

    @Test
    fun `link failures end idle with their message`() = runTest {
        for ((result, expected) in listOf(
            AuthResult.Offline to SaveAccountMessage.Offline,
            AuthResult.NotConfigured to SaveAccountMessage.NotConfigured,
            AuthResult.Failed("x") to SaveAccountMessage.Failed,
        )) {
            auth.linkResult = result
            tapAndGetToken()
            assertEquals(SaveAccountPhase.Idle, phase)
            assertEquals(expected, message)
        }
        assertEquals(0, merges.begins)
    }

    // ---- identity in use: ticket, switch, merge ---------------------------------------------------------------

    @Test
    fun `identity in use mints a ticket as the guest, then signs in with the same token and offers the merge`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        merges.beginAnswer = BeginMergeAnswer.Ticket(withData)
        merges.userAtBegin = { auth.currentUserId }

        tapAndGetToken("tok")

        assertEquals("the ticket is minted while still the guest", TestData.USER_ID, merges.beginUser)
        assertEquals(listOf("tok"), auth.signedInIdTokens)
        assertEquals("google-user", auth.currentUserId)
        assertEquals(withData, store.load())
        assertEquals(SaveAccountPhase.OfferMerge(withData), phase)
        assertEquals(1, effects.switches)
        assertEquals(0, merges.mergedTickets.size)
    }

    @Test
    fun `accepting the offer merges, clears the ticket and reports the summary`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        merges.beginAnswer = BeginMergeAnswer.Ticket(withData)
        val summary = MergeSummary(flightsMoved = 3, restorePurchases = true, forwardingAddressChanged = true)
        merges.mergeAnswer = MergeAnswer.Merged(summary)
        tapAndGetToken()

        machine.acceptMerge()

        assertEquals(listOf(ticket), merges.mergedTickets)
        assertNull(store.load())
        assertEquals(listOf(summary), effects.merges)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertEquals(SaveAccountMessage.Merged(summary), message)
    }

    @Test
    fun `a guest with nothing merges silently with no message`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        merges.beginAnswer = BeginMergeAnswer.Ticket(empty)
        tapAndGetToken()

        assertEquals(listOf(ticket), merges.mergedTickets)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertNull(message)
        assertNull(store.load())
    }

    @Test
    fun `a failing silent merge keeps the ticket and says nothing`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        merges.beginAnswer = BeginMergeAnswer.Ticket(empty)
        merges.mergeAnswer = MergeAnswer.Failed
        tapAndGetToken()

        assertNull(message)
        assertEquals(empty, store.load())
    }

    @Test
    fun `minting offline never signs in and the phone stays the guest`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        for ((answer, expected) in listOf(
            BeginMergeAnswer.Offline to SaveAccountMessage.Offline,
            BeginMergeAnswer.Failed to SaveAccountMessage.Failed,
            BeginMergeAnswer.NotGuest to SaveAccountMessage.IdentityInUse,
        )) {
            merges.beginAnswer = answer
            tapAndGetToken()
            assertEquals(expected, message)
            assertEquals(SaveAccountPhase.Idle, phase)
        }
        assertTrue("no sign-in without a ticket", auth.signedInIdTokens.isEmpty())
        assertEquals(TestData.USER_ID, auth.currentUserId)
        assertNull(store.load())
    }

    @Test
    fun `a failed sign-in clears the ticket and stays the guest`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        merges.beginAnswer = BeginMergeAnswer.Ticket(withData)
        auth.signInResult = AuthResult.Offline
        tapAndGetToken()

        assertNull(store.load())
        assertEquals(SaveAccountMessage.Offline, message)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertEquals(TestData.USER_ID, auth.currentUserId)
        assertEquals(0, effects.switches)
    }

    @Test
    fun `not now keeps the ticket and resume merges it later`() = runTest {
        auth.linkResult = AuthResult.IdentityInUse
        merges.beginAnswer = BeginMergeAnswer.Ticket(withData)
        tapAndGetToken()

        machine.notNow()
        assertEquals(SaveAccountMessage.MergeLater, message)
        assertEquals(withData, store.load())
        assertTrue(pendingMergeVisible(store.load(), now))

        merges.mergeAnswer = MergeAnswer.Offline
        machine.resumePendingMerge()
        assertEquals(SaveAccountMessage.MergeFailed, message)
        assertEquals("offline: the ticket stays", withData, store.load())

        merges.mergeAnswer = MergeAnswer.TicketGone
        machine.resumePendingMerge()
        assertEquals(SaveAccountMessage.MergeGone, message)
        assertNull(store.load())
    }

    @Test
    fun `resume with an expired ticket clears it without calling the server`() = runTest {
        store.save(withData.copy(expiresAtMillis = now - 1))
        machine.resumePendingMerge()
        assertNull(store.load())
        assertEquals(SaveAccountMessage.MergeGone, message)
        assertTrue(merges.mergedTickets.isEmpty())
    }

    @Test
    fun `messageShown clears only the message`() = runTest {
        tapAndGetToken()
        machine.messageShown()
        assertNull(message)
        assertEquals(SaveAccountPhase.Idle, phase)
    }

    // ---- pure helpers --------------------------------------------------------------------------------------

    @Test
    fun `linked means not anonymous or an apple or google identity`() {
        assertFalse(isLinked(isAnonymous = true, providers = emptySet()))
        assertFalse(isLinked(isAnonymous = true, providers = setOf("email")))
        assertTrue(isLinked(isAnonymous = true, providers = setOf("google")))
        assertTrue(isLinked(isAnonymous = true, providers = setOf("apple")))
        assertTrue(isLinked(isAnonymous = false, providers = emptySet()))
        assertTrue(isLinked(SessionState.SignedIn("u", isAnonymous = true, email = null, providers = setOf("google"))))
    }

    @Test
    fun `only saved accounts may sign out`() {
        assertFalse(signOutAllowed(AccountUi.Anonymous("u")))
        assertFalse(signOutAllowed(AccountUi.Loading))
        assertFalse(signOutAllowed(AccountUi.SignedOut))
        assertTrue(signOutAllowed(AccountUi.Google("a@b.c", "u")))
        assertTrue(signOutAllowed(AccountUi.SignedInOther("u")))
    }

    @Test
    fun `the save card is for guests with a flight, and not now hides it for 14 days`() {
        val guest = AccountUi.Anonymous("u")
        assertTrue(showsSaveCard(guest, trackedCount = 1, dismissedAtMillis = null, nowMillis = now))
        assertFalse(showsSaveCard(guest, trackedCount = 0, dismissedAtMillis = null, nowMillis = now))
        assertFalse(showsSaveCard(AccountUi.Google(null, "u"), trackedCount = 5, dismissedAtMillis = null, nowMillis = now))
        assertFalse(showsSaveCard(guest, 1, dismissedAtMillis = now - 13.days.inWholeMilliseconds, nowMillis = now))
        assertFalse(showsSaveCard(guest, 1, dismissedAtMillis = now - 14.days.inWholeMilliseconds, nowMillis = now))
        assertTrue(showsSaveCard(guest, 1, dismissedAtMillis = now - 14.days.inWholeMilliseconds - 1, nowMillis = now))
    }

    @Test
    fun `the pending row shows only for a ticket that has not expired`() {
        assertFalse(pendingMergeVisible(null, now))
        assertTrue(pendingMergeVisible(withData, now))
        assertFalse(pendingMergeVisible(withData.copy(expiresAtMillis = now), now))
    }

    // ---- wire ----------------------------------------------------------------------------------------------

    @Test
    fun `begin_guest_merge answers are read and checked`() {
        val ok = parseBeginMerge(
            FlyTrackJson,
            """{"ticket":"$ticket","expires_at":"2027-01-01T10:00:00.123456+00:00","flights":3,"logbook_legs":1,"friends":0,"pro":false,"has_data":true}""",
        )
        assertEquals(
            BeginMergeAnswer.Ticket(PendingMerge(ticket, kotlin.time.Instant.parse("2027-01-01T10:00:00.123456Z").toEpochMilliseconds(), 3, true)),
            ok,
        )
        assertEquals(BeginMergeAnswer.Failed, parseBeginMerge(FlyTrackJson, """{"ticket":"short","expires_at":"2027-01-01T10:00:00Z"}"""))
        assertEquals(BeginMergeAnswer.Failed, parseBeginMerge(FlyTrackJson, """{"ticket":"$ticket","expires_at":"soon"}"""))
        assertEquals(BeginMergeAnswer.Failed, parseBeginMerge(FlyTrackJson, "nope"))

        assertEquals(BeginMergeAnswer.Offline, beginMergeFailure(BackendException.Network(IOException("x"))))
        assertEquals(BeginMergeAnswer.NotGuest, beginMergeFailure(BackendException.Http(400, "P0001", "not_a_guest")))
        assertEquals(BeginMergeAnswer.Failed, beginMergeFailure(BackendException.Http(400, "P0001", "not_authenticated")))
    }

    @Test
    fun `merge-guest answers map to the A6 table`() {
        val merged = parseMerge(
            FlyTrackJson,
            """{"ok":true,"status":"done","replay":false,"result":{"flights_moved":2,"plan_upgraded":true,"restore_purchases":false,"forwarding_address_changed":false,"calendar_link_changed":true}}""",
        )
        assertEquals(MergeAnswer.Merged(MergeSummary(flightsMoved = 2, planUpgraded = true, calendarLinkChanged = true)), merged)
        assertEquals("a 200 is a merge even when unreadable", MergeAnswer.Merged(MergeSummary()), parseMerge(FlyTrackJson, "?"))

        assertEquals(MergeAnswer.TicketGone, mergeFailure(BackendException.Http(404, "ticket_not_found", null)))
        assertEquals(MergeAnswer.TicketGone, mergeFailure(BackendException.Http(409, "same_account", null)))
        assertEquals(MergeAnswer.TicketGone, mergeFailure(BackendException.Http(409, "guest_not_anonymous", null)))
        assertEquals(MergeAnswer.Failed, mergeFailure(BackendException.Http(500, "merge_failed", null)))
        assertEquals(MergeAnswer.Failed, mergeFailure(BackendException.Http(403, "target_is_guest", null)))
        assertEquals(MergeAnswer.TicketGone, mergeFailure(BackendException.Http(400, "bad_input", null)))
        assertEquals("gateway 404 (function not deployed) keeps the ticket", MergeAnswer.Failed, mergeFailure(BackendException.Http(404, null, "Requested function was not found")))
        assertEquals(MergeAnswer.Offline, mergeFailure(BackendException.Network(IOException("x"))))
    }

    @Test
    fun `the live gateway posts the ticket to merge-guest and never sends a malformed one`() = runTest {
        val api = FakeBackendApi()
        val bodies = mutableListOf<String>()
        api.functionHandlers["merge-guest"] = { body ->
            bodies += body
            """{"ok":true,"status":"done","replay":true,"result":{"flights_moved":1}}"""
        }
        val gateway = SupabaseAccountMergeGateway(
            rpc = { """{"ticket":"$ticket","expires_at":"2027-01-01T00:00:00Z","flights":1,"has_data":true}""" },
            api = api,
            json = FlyTrackJson,
        )
        assertTrue(gateway.beginGuestMerge() is BeginMergeAnswer.Ticket)
        assertEquals(MergeAnswer.Merged(MergeSummary(flightsMoved = 1)), gateway.merge(ticket))
        assertEquals(listOf("""{"ticket":"$ticket","action":"merge","platform":"android"}"""), bodies)

        assertEquals(MergeAnswer.TicketGone, gateway.merge("not-a-ticket"))
        assertEquals(1, bodies.size)

        val failing = SupabaseAccountMergeGateway(
            rpc = { throw BackendException.Network(IOException("offline")) },
            api = api,
            json = FlyTrackJson,
        )
        assertEquals(BeginMergeAnswer.Offline, failing.beginGuestMerge())
    }

    @Test
    fun `the pending ticket survives in its own DataStore file`() {
        val scope = TestScope()
        scope.runTest {
            val file = java.io.File(folder.root, "account_merge.preferences_pb")
            fun open() = DataStorePendingMergeStore(
                PreferenceDataStoreFactory.create(
                    scope = kotlinx.coroutines.CoroutineScope(backgroundScope.coroutineContext + UnconfinedTestDispatcher(testScheduler)),
                ) { file },
                FlyTrackJson,
            )
            val stored = open()
            assertNull(stored.load())
            stored.save(withData)
            assertEquals(withData, stored.load())
            assertEquals(withData, stored.pending.first())
            stored.clear()
            assertNull(stored.load())
        }
    }

    // ---- ViewModel -----------------------------------------------------------------------------------------

    @Test
    fun `the card shows for a guest with a flight and hides after not now`() = runTest {
        val settings = FakeSettingsStore()
        val flights = FakeFlightRepository()
        val clock = FakeClock()
        val controller = SaveAccountController(
            auth = auth,
            merges = merges,
            pendingMerges = store,
            effects = effects,
            config = BackendConfig("https://example.supabase.co", "anon", "web"),
            clock = clock,
            scope = backgroundScope,
        )
        val vm = SaveAccountViewModel(controller, auth, flights, settings, clock)
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) { vm.saveCard.collect {} }
        runCurrent()
        assertFalse("no flight yet", vm.saveCard.value.visible)

        flights.tracked.value = listOf(TestData.tracked())
        runCurrent()
        assertTrue(vm.saveCard.value.visible)

        vm.dismissCard()
        runCurrent()
        assertEquals(clock.now().toEpochMilliseconds(), settings.saveCardDismissedAt.value)
        assertFalse(vm.saveCard.value.visible)

        // A saved account never sees it.
        settings.saveCardDismissedAt.value = null
        auth.setSession(SessionState.SignedIn("u", isAnonymous = false, email = null, providers = setOf("google")))
        runCurrent()
        assertFalse(vm.saveCard.value.visible)
        clock.advance(1.hours)
    }

    // ---- review fixes --------------------------------------------------------------------------------------

    @Test
    fun `the pending merge row is for saved accounts only`() {
        val guest = AccountUi.Anonymous("g")
        val saved = AccountUi.Google("a@b.c", "u")
        assertFalse("a guest's own ticket (crash mid-switch) cannot be merged", showsPendingMergeRow(guest, withData, now))
        assertTrue(showsPendingMergeRow(saved, withData, now))
        assertTrue(showsPendingMergeRow(AccountUi.SignedInOther("u"), withData, now))
        assertFalse(showsPendingMergeRow(saved, null, now))
        assertFalse(showsPendingMergeRow(saved, withData.copy(expiresAtMillis = now), now))
    }

    @Test
    fun `Credential Manager cancelled by the UI going away does not leave the machine authorizing`() = runTest {
        assertTrue(machine.begin())
        var reported: GoogleSignInAttempt? = null
        val job = launch(UnconfinedTestDispatcher(testScheduler)) {
            requestGoogleAttempt({ kotlinx.coroutines.awaitCancellation() }) { reported = it }
        }
        job.cancel()
        runCurrent()
        assertEquals(GoogleSignInAttempt.Cancelled, reported)
        // The app reports into the application scope (SaveAccountController.onAttempt), which outlives the screen.
        machine.onAttempt(reported!!)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertTrue("the next tap works", machine.begin())
    }

    @Test
    fun `an exception from Credential Manager becomes a failed attempt`() = runTest {
        assertTrue(machine.begin())
        var reported: GoogleSignInAttempt? = null
        requestGoogleAttempt({ throw IllegalStateException("bad token data") }) { reported = it }
        assertTrue(reported is GoogleSignInAttempt.Failed)
        machine.onAttempt(reported!!)
        assertEquals(SaveAccountPhase.Idle, phase)
        assertEquals(SaveAccountMessage.Failed, message)
    }

    @Test
    fun `an unexpected exception while linking or merging returns to idle and keeps the ticket`() = runTest {
        val throwing = object : AccountMergeGateway {
            override suspend fun beginGuestMerge(): BeginMergeAnswer = throw IllegalStateException("boom")
            override suspend fun merge(ticket: String): MergeAnswer = throw IllegalStateException("boom")
        }
        val m = SaveAccountMachine(auth, throwing, store, effects, { true }, { now })
        auth.linkResult = AuthResult.IdentityInUse
        assertTrue(m.begin())
        m.onAttempt(GoogleSignInAttempt.Token("t"))
        assertEquals(SaveAccountPhase.Idle, m.state.value.phase)
        assertEquals(SaveAccountMessage.Failed, m.state.value.message)

        store.save(withData)
        m.resumePendingMerge()
        assertEquals(SaveAccountPhase.Idle, m.state.value.phase)
        assertEquals(SaveAccountMessage.Failed, m.state.value.message)
        assertEquals("a retry stays possible", withData, store.load())
    }

    // ---- fakes ---------------------------------------------------------------------------------------------

    private class FakeMerges : AccountMergeGateway {
        var beginAnswer: BeginMergeAnswer = BeginMergeAnswer.Failed
        var mergeAnswer: MergeAnswer = MergeAnswer.Merged(MergeSummary())
        var begins = 0
        var userAtBegin: () -> String? = { null }
        var beginUser: String? = null
        val mergedTickets = mutableListOf<String>()

        override suspend fun beginGuestMerge(): BeginMergeAnswer {
            begins++
            beginUser = userAtBegin()
            return beginAnswer
        }

        override suspend fun merge(ticket: String): MergeAnswer {
            mergedTickets += ticket
            return mergeAnswer
        }
    }

    private class FakeEffects : AccountSwitchEffects {
        var switches = 0
        val merges = mutableListOf<MergeSummary>()
        override suspend fun afterSwitch() {
            switches++
        }

        override suspend fun afterMerge(summary: MergeSummary) {
            merges += summary
        }
    }
}
