package app.flytrack.feature.profile

import app.flytrack.core.result.ActionResult
import app.flytrack.testing.FakeProfileRepository
import app.flytrack.testing.FakeAuthGateway
import app.flytrack.data.remote.RemoteSession
import app.flytrack.testing.MainDispatcherRule
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/** Edit profile (docs/AIR_TIME_SPEC.md 7 and 11.2, W4). */
@OptIn(ExperimentalCoroutinesApi::class)
class EditProfileViewModelTest {
    @get:Rule val main = MainDispatcherRule()

    private val auth = FakeAuthGateway().signedIn(anonymous = false)

    @Test
    fun providerNameOnlyForMatchingAccount() {
        val session = RemoteSession("a", false, null, suggestedName = " Ana  Ray ")
        assertEquals("Ana Ray", session.prefillFor("a"))
        assertNull(session.prefillFor("b"))
        assertNull(session.copy(isAnonymous = true).prefillFor("a"))
        assertNull(session.copy(suggestedName = "a@example.org").prefillFor("a"))
    }

    private val profiles = FakeProfileRepository(TestData.profile(displayName = "Asha Iyer"))

    @Test
    fun `the field is filled from the cached profile and Save is off while nothing changed`() = runTest {
        val vm = EditProfileViewModel(profiles, auth)
        val state = vm.uiState.value
        assertEquals("Asha Iyer", state.text)
        assertEquals("Asha Iyer", state.stored)
        assertFalse("W4 Save disabled when unchanged", state.canSave)

        // Spaces around the same name are still the same name.
        vm.onTextChange("  Asha   Iyer ")
        assertFalse(vm.uiState.value.canSave)
        vm.onTextChange("Asha I")
        assertTrue(vm.uiState.value.canSave)
        vm.onTextChange("Asha Iyer")
        assertFalse(vm.uiState.value.canSave)
    }

    @Test
    fun `saving sends the cleaned name and the profile everyone observes follows`() = runTest {
        val vm = EditProfileViewModel(profiles, auth)
        vm.onTextChange("  Asha‮   Rao ")
        vm.save()
        assertEquals(listOf<String?>("Asha Rao"), profiles.savedNames)
        val state = vm.uiState.value
        assertTrue(state.saved)
        assertFalse(state.saving)
        assertEquals("Asha Rao", state.stored)
        assertEquals("the avatar on every tab updates", "Asha Rao", profiles.observeProfile().first()?.displayName)
        assertEquals("AR", initials(profiles.observeProfile().first()?.displayName))
    }

    @Test
    fun `W4 a failed save keeps the typed text and says so`() = runTest {
        profiles.updateNameResult = ActionResult.Offline
        val vm = EditProfileViewModel(profiles, auth)
        vm.onTextChange("Asha Rao")
        vm.save()
        val state = vm.uiState.value
        assertTrue(state.failed)
        assertFalse(state.saved)
        assertEquals("Asha Rao", state.text)
        assertEquals("Asha Iyer", state.stored)
        assertTrue("it can be tried again", state.canSave)

        // Typing again clears the notice; the next save goes through.
        vm.onTextChange("Asha Rao.")
        assertFalse(vm.uiState.value.failed)
        profiles.updateNameResult = ActionResult.Success
        vm.save()
        assertTrue(vm.uiState.value.saved)
    }

    @Test
    fun `a name over 40 characters cannot be saved`() = runTest {
        val vm = EditProfileViewModel(profiles, auth)
        vm.onTextChange("x".repeat(41))
        assertTrue(vm.uiState.value.tooLong)
        assertFalse(vm.uiState.value.canSave)
        vm.save()
        assertTrue(profiles.savedNames.isEmpty())
        vm.onTextChange("x".repeat(40))
        assertFalse(vm.uiState.value.tooLong)
        assertTrue(vm.uiState.value.canSave)
    }

    @Test
    fun `a required name cannot be cleared`() = runTest {
        val vm = EditProfileViewModel(profiles, auth)
        for (invalid in listOf("", "   ", "\u200B")) {
            vm.onTextChange(invalid)
            assertFalse(vm.uiState.value.canSave)
            vm.save()
        }
        assertTrue(profiles.savedNames.isEmpty())
        assertEquals("Asha Iyer", profiles.observeProfile().first()?.displayName)
        assertEquals("Asha Iyer", vm.uiState.value.stored)
    }

    @Test
    fun `an account without a name starts empty with nothing to save`() = runTest {
        val vm = EditProfileViewModel(FakeProfileRepository(TestData.profile()), auth)
        assertEquals("", vm.uiState.value.text)
        assertFalse(vm.uiState.value.canSave)
    }

    @Test
    fun `a profile that is not cached yet is fetched without overwriting what was typed`() = runTest {
        val late = FakeProfileRepository(initial = null)
        val vm = EditProfileViewModel(late, auth)
        assertEquals(1, late.refreshCalls)
        vm.onTextChange("New Name")
        late.profile.value = TestData.profile(displayName = "Old Name")
        assertEquals("New Name", vm.uiState.value.text)
        assertEquals("Old Name", vm.uiState.value.stored)
        assertTrue(vm.uiState.value.canSave)
    }
}
