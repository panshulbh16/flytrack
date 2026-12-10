package app.flytrack.feature.account

import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.feature.billing.ProSource
import app.flytrack.feature.billing.ProState
import app.flytrack.feature.family.FamilyInfo
import app.flytrack.feature.family.FamilyRepository
import app.flytrack.feature.family.FamilyResult
import app.flytrack.feature.family.FamilyRole
import app.flytrack.feature.family.JoinedFamily
import app.flytrack.feature.settings.AccountUi
import app.flytrack.feature.settings.accountIdOf
import app.flytrack.feature.settings.showsDeleteAccount
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeBackendApi
import app.flytrack.testing.MainDispatcherRule
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.IOException

/** Account deletion (docs/LAUNCH_CORE_SPEC.md B.5 and B.7): the two pure functions, the request, the three outcomes. */
class DeleteAccountTest {
    @get:Rule val main = MainDispatcherRule()

    // ---- pure functions ---------------------------------------------------------------------------

    @Test
    fun `the confirm word matches trimmed and in any letter case, and nothing else`() {
        listOf("DELETE", "delete", " Delete  ", "dElEtE\n").forEach { assertTrue(it, deleteConfirmMatches(it)) }
        listOf("", " ", "DELET", "DELETE!", "DELETE ME", "D E L E T E", "REMOVE", "DELETE DELETE").forEach {
            assertFalse(it, deleteConfirmMatches(it))
        }
    }

    @Test
    fun `the answer of the function maps to the three outcomes`() {
        assertEquals(DeleteAccountOutcome.DELETED, deleteAccountOutcome(200, null))
        assertEquals("a retry after the user is gone", DeleteAccountOutcome.DELETED, deleteAccountOutcome(401, "unauthorized"))
        assertEquals(DeleteAccountOutcome.OFFLINE, deleteAccountOutcome(null, null))
        assertEquals("an expired token refused before the function ran", DeleteAccountOutcome.FAILED, deleteAccountOutcome(401, null))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(401, "invalid_jwt"))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(400, "confirm_required"))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(400, "bad_input"))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(405, "method"))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(500, "delete_failed"))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(503, "not_configured"))
        assertEquals(DeleteAccountOutcome.FAILED, deleteAccountOutcome(404, null))
    }

    @Test
    fun `the subscription notice shows for a store subscription or when the app cannot tell`() {
        fun pro(source: ProSource, subscription: Boolean = false) =
            ProState(isPro = true, proUntil = null, source = source, confirmedByServer = true, trialFlightId = null, subscriptionActive = subscription)
        assertTrue(showsSubscriptionNotice(pro(ProSource.SUBSCRIPTION, subscription = true)))
        assertTrue("the server says Pro: that may be a subscription", showsSubscriptionNotice(pro(ProSource.SERVER)))
        assertTrue(showsSubscriptionNotice(pro(ProSource.TRIP_PASS, subscription = true)))
        assertFalse(showsSubscriptionNotice(ProState.Free))
        assertFalse("nothing renews", showsSubscriptionNotice(pro(ProSource.TRIP_PASS)))
        assertFalse("someone else's plan", showsSubscriptionNotice(pro(ProSource.FAMILY)))
    }

    @Test
    fun `the settings row is for guests and signed-in accounts only`() {
        assertTrue(showsDeleteAccount(AccountUi.Anonymous("u1")))
        assertTrue(showsDeleteAccount(AccountUi.Google("a@example.com")))
        assertFalse("no backend", showsDeleteAccount(AccountUi.NotConfigured))
        assertFalse(showsDeleteAccount(AccountUi.Loading))
        assertFalse(showsDeleteAccount(AccountUi.SignedOut))
    }

    @Test
    fun `the account ID shown above Delete account is the session user id`() {
        assertEquals("u1", accountIdOf(AccountUi.Anonymous("u1")))
        assertEquals("u2", accountIdOf(AccountUi.Google("a@example.com", "u2")))
        assertEquals(null, accountIdOf(AccountUi.NotConfigured))
        assertEquals(null, accountIdOf(AccountUi.SignedOut))
    }

    // ---- the request ------------------------------------------------------------------------------

    private val api = FakeBackendApi()
    private val auth = FakeAuthRepository()
    private var resets = 0

    private fun deletion() = BackendAccountDeletion(api, auth, { resets++ }, UnconfinedTestDispatcher())

    private fun answer(block: (String) -> String) {
        api.functionHandlers["delete-account"] = block
    }

    @Test
    fun `a 200 deletes, sends exactly the confirm word and the platform, and resets this phone`() = runTest {
        var body: String? = null
        answer {
            body = it
            """{"ok":true,"deleted":true}"""
        }
        assertEquals(DeleteAccountOutcome.DELETED, deletion().delete())
        val sent = Json.parseToJsonElement(body!!).jsonObject
        assertEquals("DELETE", sent["confirm"]!!.jsonPrimitive.content)
        assertEquals("android", sent["platform"]!!.jsonPrimitive.content)
        assertEquals(setOf("confirm", "platform"), sent.keys)
        assertEquals(1, resets)
        assertEquals("a fresh token first", 1, auth.ensureSignedInCalls)
        assertEquals("a 200 needs no second opinion", 0, auth.sessionChecks)
    }

    @Test
    fun `401 unauthorized counts as deleted only when the server also refuses the session`() = runTest {
        answer { throw BackendException.Http(401, "unauthorized", null) }
        auth.sessionValid = false
        assertEquals(DeleteAccountOutcome.DELETED, deletion().delete())
        assertEquals(1, resets)

        // The session can still be renewed: the account is alive, so this phone must not be wiped.
        auth.sessionValid = true
        assertEquals(DeleteAccountOutcome.FAILED, deletion().delete())
        // Cannot tell (offline while checking): nothing changes, try again.
        auth.sessionValid = null
        assertEquals(DeleteAccountOutcome.OFFLINE, deletion().delete())
        assertEquals("no further reset", 1, resets)
    }

    @Test
    fun `a retry with a session the server already refuses still ends as deleted`() = runTest {
        // The first attempt deleted the user but its answer was lost; now even the token refresh is refused.
        auth.nextResult = AuthResult.Failed("refresh refused")
        auth.sessionValid = false
        answer { throw BackendException.Http(401, "unauthorized", null) }
        assertEquals(DeleteAccountOutcome.DELETED, deletion().delete())
        assertEquals(1, resets)
    }

    @Test
    fun `offline changes nothing`() = runTest {
        answer { throw BackendException.Network(IOException("no route")) }
        assertEquals(DeleteAccountOutcome.OFFLINE, deletion().delete())
        // Offline before the request: it is not even sent.
        auth.nextResult = AuthResult.Offline
        var called = false
        answer {
            called = true
            "{}"
        }
        assertEquals(DeleteAccountOutcome.OFFLINE, deletion().delete())
        assertFalse(called)
        assertEquals(0, resets)
    }

    @Test
    fun `every other answer is a failure that changes nothing`() = runTest {
        listOf(
            BackendException.Http(500, "delete_failed", null),
            BackendException.Http(503, "not_configured", null),
            BackendException.Http(400, "confirm_required", null),
            BackendException.Http(401, null, "Invalid JWT"),
            BackendException.Http(404, null, "Requested function was not found"),
        ).forEach { error ->
            answer { throw error }
            assertEquals(error.message, DeleteAccountOutcome.FAILED, deletion().delete())
        }
        assertEquals(0, resets)
        assertEquals("only a 401 asks about the session (here it is still renewed)", 1, auth.sessionChecks)
    }

    @Test
    fun `a 401 from the gateway after the dead account's token expired still ends as deleted`() = runTest {
        // The first attempt deleted the user but its answer was lost. An hour later the access token has expired,
        // the refresh is refused, and the gateway answers "Invalid JWT" before the function runs.
        auth.nextResult = AuthResult.Failed("refresh refused")
        auth.sessionValid = false
        answer { throw BackendException.Http(401, null, "Invalid JWT") }
        assertEquals(DeleteAccountOutcome.DELETED, deletion().delete())
        assertEquals(1, resets)
    }

    @Test
    fun `every clean-up step runs even when an earlier one throws`() = runTest {
        val ran = mutableListOf<Int>()
        resetStep { ran += 1; error("first fails") }
        resetStep { ran += 2 }
        assertEquals(listOf(1, 2), ran)
    }

    @Test
    fun `a saved Google account is deleted exactly like a guest (the server revokes provider tokens)`() = runTest {
        auth.setSession(app.flytrack.data.repo.SessionState.SignedIn("google-user", isAnonymous = false, email = "a@b.c", providers = setOf("google")))
        answer { """{"ok":true,"deleted":true}""" }
        assertEquals(DeleteAccountOutcome.DELETED, deletion().delete())
        assertEquals(1, resets)
        assertTrue(showsDeleteAccount(AccountUi.Google("a@b.c", "google-user")))
        assertTrue(showsDeleteAccount(AccountUi.SignedInOther("apple-user")))
    }

    @Test
    fun `a clean-up step that throws does not hide that the account is gone`() = runTest {
        answer { """{"ok":true,"deleted":true}""" }
        val deletion = BackendAccountDeletion(api, auth, { error("widget update failed") }, UnconfinedTestDispatcher())
        assertEquals(DeleteAccountOutcome.DELETED, deletion.delete())
    }

    // ---- the screen -------------------------------------------------------------------------------

    private class FakeDeletion(var outcome: DeleteAccountOutcome) : AccountDeletion {
        var calls = 0
        var gate: CompletableDeferred<Unit>? = null

        override suspend fun delete(): DeleteAccountOutcome {
            calls++
            gate?.await()
            return outcome
        }
    }

    private class Families(private val family: FamilyInfo?, private val fails: Boolean = false) : FamilyRepository {
        override suspend fun myFamily(): FamilyResult<FamilyInfo?> = if (fails) FamilyResult.Offline else FamilyResult.Ok(family)
        override suspend fun createInvite(): FamilyResult<String> = FamilyResult.Offline
        override suspend fun acceptInvite(code: String): FamilyResult<JoinedFamily> = FamilyResult.Offline
        override suspend fun leave(): FamilyResult<Unit> = FamilyResult.Offline
        override suspend fun removeMember(userId: String): FamilyResult<Unit> = FamilyResult.Offline
    }

    private fun family(role: FamilyRole) = FamilyInfo(
        familyId = "fam1",
        role = role,
        ownerId = "o1",
        ownerName = "Asha",
        ownerPro = true,
        proViaFamily = role == FamilyRole.MEMBER,
        members = emptyList(),
        maxMembers = 5,
        canInvite = false,
        invite = null,
    )

    private fun viewModel(deletion: AccountDeletion, family: FamilyInfo? = null) = DeleteAccountViewModel(deletion, Families(family))

    @Test
    fun `the button needs the word, then the dialog, then deletes`() = runTest {
        val deletion = FakeDeletion(DeleteAccountOutcome.DELETED)
        val vm = viewModel(deletion)
        assertFalse(vm.uiState.value.canDelete)
        vm.onDeleteTapped()
        assertFalse("no dialog before the word is typed", vm.uiState.value.confirming)
        vm.onDeleteConfirmed()
        assertEquals(0, deletion.calls)

        vm.onConfirmTextChange("delete ")
        assertTrue(vm.uiState.value.canDelete)
        vm.onDeleteTapped()
        assertTrue(vm.uiState.value.confirming)
        assertEquals("the dialog is the second step: nothing sent yet", 0, deletion.calls)
        vm.onDialogDismissed()
        assertFalse(vm.uiState.value.confirming)
        assertEquals(0, deletion.calls)

        vm.onDeleteTapped()
        vm.onDeleteConfirmed()
        assertEquals(1, deletion.calls)
        val state = vm.uiState.value
        assertTrue(state.deleted)
        assertFalse(state.working)
        assertNull(state.problem)
        assertEquals("", state.confirmText)
        vm.onDeletedHandled()
        assertFalse(vm.uiState.value.deleted)
    }

    @Test
    fun `while the request runs the button is busy and a second tap sends nothing`() = runTest {
        val deletion = FakeDeletion(DeleteAccountOutcome.DELETED).apply { gate = CompletableDeferred() }
        val vm = viewModel(deletion)
        vm.onConfirmTextChange("DELETE")
        vm.onDeleteTapped()
        vm.onDeleteConfirmed()
        assertTrue(vm.uiState.value.working)
        assertFalse(vm.uiState.value.canDelete)
        vm.onConfirmTextChange("x")
        assertEquals("the field is frozen", "DELETE", vm.uiState.value.confirmText)
        vm.onDeleteTapped()
        vm.onDeleteConfirmed()
        assertEquals(1, deletion.calls)
        deletion.gate!!.complete(Unit)
        assertTrue(vm.uiState.value.deleted)
    }

    @Test
    fun `offline says so and leaves the button ready`() = runTest {
        val deletion = FakeDeletion(DeleteAccountOutcome.OFFLINE)
        val vm = viewModel(deletion)
        vm.onConfirmTextChange("DELETE")
        vm.onDeleteTapped()
        vm.onDeleteConfirmed()
        val state = vm.uiState.value
        assertEquals(DeleteAccountProblem.OFFLINE, state.problem)
        assertFalse(state.deleted)
        assertTrue("try again without retyping", state.canDelete)
    }

    @Test
    fun `a failure says so, enables the button again, and a retry can succeed`() = runTest {
        val deletion = FakeDeletion(DeleteAccountOutcome.FAILED)
        val vm = viewModel(deletion)
        vm.onConfirmTextChange("DELETE")
        vm.onDeleteTapped()
        vm.onDeleteConfirmed()
        assertEquals(DeleteAccountProblem.FAILED, vm.uiState.value.problem)
        assertTrue(vm.uiState.value.canDelete)

        deletion.outcome = DeleteAccountOutcome.DELETED
        vm.onDeleteTapped()
        assertNull("the old message goes when the user tries again", vm.uiState.value.problem)
        vm.onDeleteConfirmed()
        assertTrue(vm.uiState.value.deleted)
        assertEquals(2, deletion.calls)
    }

    @Test
    fun `the family line is for the owner, and the subscription notice follows the plan`() = runTest {
        assertTrue(viewModel(FakeDeletion(DeleteAccountOutcome.FAILED), family(FamilyRole.OWNER)).uiState.value.ownsFamily)
        assertFalse(viewModel(FakeDeletion(DeleteAccountOutcome.FAILED), family(FamilyRole.MEMBER)).uiState.value.ownsFamily)
        assertFalse(viewModel(FakeDeletion(DeleteAccountOutcome.FAILED)).uiState.value.ownsFamily)
        val unknown = DeleteAccountViewModel(FakeDeletion(DeleteAccountOutcome.FAILED), Families(null, fails = true))
        assertFalse("a failed read only hides the line", unknown.uiState.value.ownsFamily)

        val vm = viewModel(FakeDeletion(DeleteAccountOutcome.FAILED))
        assertFalse(vm.uiState.value.showSubscriptionNotice)
        vm.setPro(ProState(isPro = true, proUntil = null, source = ProSource.SUBSCRIPTION, confirmedByServer = true, trialFlightId = null, subscriptionActive = true))
        assertTrue(vm.uiState.value.showSubscriptionNotice)
        vm.setPro(ProState.Free)
        assertFalse(vm.uiState.value.showSubscriptionNotice)
    }
}
