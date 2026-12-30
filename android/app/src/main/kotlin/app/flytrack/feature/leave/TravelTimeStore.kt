package app.flytrack.feature.leave

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.intPreferencesKey
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.io.IOException
import javax.inject.Inject

/** Persist only a drive duration for this account and flight. Never store the user's coordinates. */
interface TravelTimeStore {
    fun travelMinutes(userId: String, flightId: String, iata: String): Flow<Int?>
    suspend fun setTravelMinutes(userId: String, flightId: String, iata: String, minutes: Int?)
}

class DataStoreTravelTimeStore @Inject constructor(
    private val dataStore: DataStore<Preferences>,
) : TravelTimeStore {

    private val preferences: Flow<Preferences> = dataStore.data.catch { e ->
        if (e is IOException) emit(emptyPreferences()) else throw e
    }

    override fun travelMinutes(userId: String, flightId: String, iata: String): Flow<Int?> {
        val key = keyFor(userId, flightId, iata)
        return preferences.map { prefs -> prefs[key]?.let(::clampTravelMinutes) }.distinctUntilChanged()
    }

    override suspend fun setTravelMinutes(userId: String, flightId: String, iata: String, minutes: Int?) {
        val key = keyFor(userId, flightId, iata)
        dataStore.edit { prefs ->
            if (minutes == null) prefs.remove(key) else prefs[key] = clampTravelMinutes(minutes)
        }
    }

    // A new key deliberately ignores the old manual, airport-wide travel setting.
    private fun keyFor(userId: String, flightId: String, iata: String) =
        intPreferencesKey("leave_drive_minutes_$userId:$flightId:" + iata.trim().uppercase())
}
