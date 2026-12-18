package app.flytrack.feature.social

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Exercises the production preference keys and legacy migration on a real temporary DataStore. */
@OptIn(ExperimentalCoroutinesApi::class)
class DataStoreSocialStoreTest {
    @get:Rule val folder = TemporaryFolder()
    private val scope = TestScope()

    private fun preferences(): DataStore<Preferences> = PreferenceDataStoreFactory.create(
        scope = CoroutineScope(scope.backgroundScope.coroutineContext + UnconfinedTestDispatcher(scope.testScheduler)),
    ) { File(folder.root, "social.preferences_pb") }

    @Test fun writesAndClearsAreIsolatedByAccount() = scope.runTest {
        val store = DataStoreSocialStore(preferences())
        val b = FamilyGrant("b", "B family")
        store.setFamilyGrant("a", FamilyGrant("a", "A family"))
        store.setFamilyGrant("b", b)
        store.setFamilyGrant("a", null)
        assertNull(store.familyGrants.first()["a"])
        assertEquals(b, store.familyGrants.first()["b"])
        store.setFamilyGrant("a", FamilyGrant("a", "Late A family"))
        assertEquals(b, store.familyGrants.first()["b"])
    }

    @Test fun legacyOtherAccountsSlotSurvivesLateWritesAndClears() = scope.runTest {
        val data = preferences()
        data.edit {
            it[stringPreferencesKey("p3_family_grant_user")] = "b"
            it[stringPreferencesKey("p3_family_grant_owner_name")] = "Legacy B family"
        }
        val store = DataStoreSocialStore(data)
        val b = FamilyGrant("b", "Legacy B family")
        assertEquals(b, store.familyGrants.first()["b"])
        store.setFamilyGrant("a", FamilyGrant("a", null))
        store.setFamilyGrant("a", null)
        assertEquals(b, store.familyGrants.first()["b"])
        store.setFamilyGrant("b", null)
        assertFalse(store.familyGrants.first().containsKey("b"))
        assertNull(data.data.first()[stringPreferencesKey("p3_family_grant_user")])
    }

    @Test fun legacyCurrentAccountMigratesWithoutLosingAnonymousOwnerName() = scope.runTest {
        val data = preferences()
        data.edit { it[stringPreferencesKey("p3_family_grant_user")] = "a" }
        val store = DataStoreSocialStore(data)
        assertEquals(FamilyGrant("a", null), store.familyGrants.first()["a"])
        store.setFamilyGrant("a", FamilyGrant("a", null))
        assertEquals(FamilyGrant("a", null), DataStoreSocialStore(data).familyGrants.first()["a"])
        assertNull(data.data.first()[stringPreferencesKey("p3_family_grant_user")])
    }
}
