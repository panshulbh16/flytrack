package app.flytrack.feature.social

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.io.IOException
import javax.inject.Inject

/**
 * The signed-in user is Pro through a family (P3 B13): the owner's name for "Pro via {name}'s family".
 * Tied to [userId] so a sign-in switch never shows another account's family Pro.
 */
data class FamilyGrant(val userId: String, val ownerName: String?)

/** `profiles.crew_mode` of [userId], cached so the app hides upsells and mutes reminders offline too (B12). */
data class CrewModeFlag(val userId: String, val enabled: Boolean)

/** Device-local cache of the P3 social flags. The server stays the truth; this only answers quickly and offline. */
interface SocialStore {
    /** Grants are keyed by stable internal account id; delayed writes cannot affect another account. */
    val familyGrants: Flow<Map<String, FamilyGrant>>
    suspend fun setFamilyGrant(userId: String, grant: FamilyGrant?)

    val crewMode: Flow<CrewModeFlag?>
    suspend fun setCrewMode(flag: CrewModeFlag?)
}

class DataStoreSocialStore @Inject constructor(
    private val dataStore: DataStore<Preferences>,
) : SocialStore {

    private val preferences: Flow<Preferences> = dataStore.data.catch { e ->
        if (e is IOException) emit(emptyPreferences()) else throw e
    }

    override val familyGrants: Flow<Map<String, FamilyGrant>> = preferences.map { p ->
        buildMap {
            // Read the old single slot until that account next writes; no user's cached access is lost.
            p[FAMILY_USER]?.let { user -> put(user, FamilyGrant(user, p[FAMILY_OWNER_NAME]?.ifEmpty { null })) }
            for ((key, value) in p.asMap()) {
                if (key.name.startsWith(FAMILY_PREFIX) && value is String) {
                    val user = key.name.removePrefix(FAMILY_PREFIX)
                    put(user, FamilyGrant(user, value.ifEmpty { null }))
                }
            }
        }
    }.distinctUntilChanged()

    override suspend fun setFamilyGrant(userId: String, grant: FamilyGrant?) {
        require(userId.isNotBlank() && (grant == null || grant.userId == userId))
        dataStore.edit { p ->
            val key = stringPreferencesKey(FAMILY_PREFIX + userId)
            if (grant == null) p.remove(key) else p[key] = grant.ownerName.orEmpty()
            // Migrate/clear only this account's legacy slot. A delayed A write never removes B's slot.
            if (p[FAMILY_USER] == userId) {
                p.remove(FAMILY_USER)
                p.remove(FAMILY_OWNER_NAME)
            }
        }
    }

    override val crewMode: Flow<CrewModeFlag?> = preferences.map { p ->
        p[CREW_USER]?.let { user -> CrewModeFlag(user, p[CREW_ENABLED] == true) }
    }.distinctUntilChanged()

    override suspend fun setCrewMode(flag: CrewModeFlag?) {
        dataStore.edit { p ->
            if (flag == null) {
                p.remove(CREW_USER)
                p.remove(CREW_ENABLED)
            } else {
                p[CREW_USER] = flag.userId
                p[CREW_ENABLED] = flag.enabled
            }
        }
    }

    private companion object {
        const val FAMILY_PREFIX = "p3_family_grant_by_user_"
        val FAMILY_USER = stringPreferencesKey("p3_family_grant_user")
        val FAMILY_OWNER_NAME = stringPreferencesKey("p3_family_grant_owner_name")
        val CREW_USER = stringPreferencesKey("p3_crew_mode_user")
        val CREW_ENABLED = booleanPreferencesKey("p3_crew_mode_enabled")
    }
}

/** Nothing cached and nothing kept (defaults of constructors used by older tests and previews). */
object NoSocialStore : SocialStore {
    override val familyGrants: Flow<Map<String, FamilyGrant>> = kotlinx.coroutines.flow.flowOf(emptyMap())
    override suspend fun setFamilyGrant(userId: String, grant: FamilyGrant?) = Unit
    override val crewMode: Flow<CrewModeFlag?> = kotlinx.coroutines.flow.flowOf(null)
    override suspend fun setCrewMode(flag: CrewModeFlag?) = Unit
}
