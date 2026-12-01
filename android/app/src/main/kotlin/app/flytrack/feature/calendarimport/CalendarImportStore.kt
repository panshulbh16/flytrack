package app.flytrack.feature.calendarimport

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.datetime.DatePeriod
import kotlinx.datetime.LocalDate
import kotlinx.datetime.minus
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import java.io.IOException

// The local, per-device store of auto-pickup (contract section 6.1). Parsed fields only, never event text.
// It is never synced and is wiped on sign-out or a user switch.

const val MAX_SEEN = 2_000
const val MAX_DISMISSED = 2_000
const val MAX_PENDING = 20

/** A find the app has already shown or the user dismissed. [key] is its n-key (or r-key / id for unnumbered finds). */
@Serializable
data class PickupEntry(val id: String, val key: String, val date: LocalDate)

/** A new upcoming flight waiting on the Flights banner. Always numbered. */
@Serializable
data class PendingFind(
    val id: String,
    val key: String,
    val flight: String,
    val carrier: String,
    val number: String,
    val fromIata: String? = null,
    val toIata: String? = null,
    val date: LocalDate,
    val departTime: String? = null,
) {
    val entry: PickupEntry get() = PickupEntry(id, key, date)
    fun toUpcomingRow(): UpcomingRow = UpcomingRow(id, flight, date, fromIata, toIata)
}

@Serializable
data class CalendarPickupState(
    val autoPickup: Boolean = true,
    val lastAutoScanAt: Long? = null,
    val lastScanAt: Long? = null,
    val promoDone: Boolean = false,
    val seen: List<PickupEntry> = emptyList(),
    val dismissed: List<PickupEntry> = emptyList(),
    val pending: List<PendingFind> = emptyList(),
) {
    /** Drops entries older than today − 2 days and keeps the newest [MAX_SEEN] / [MAX_DISMISSED] / [MAX_PENDING]. */
    fun pruned(today: LocalDate): CalendarPickupState {
        val oldest = today.minus(DatePeriod(days = 2))
        fun List<PickupEntry>.trim(max: Int) =
            filter { it.date >= oldest }.distinctBy { it.id to it.key }.sortedByDescending { it.date }.take(max)
        return copy(
            seen = seen.trim(MAX_SEEN),
            dismissed = dismissed.trim(MAX_DISMISSED),
            // Pending finds are upcoming flights: keep the soonest, drop the furthest away.
            pending = pending.filter { it.date >= oldest }.distinctBy { it.key }.sortedBy { it.date }.take(MAX_PENDING)
                .sortedWith(compareBy({ it.date }, { it.departTime ?: "99:99" }, { it.id })),
        )
    }
}

/** The `calendar_import` store. Every write prunes ([CalendarPickupState.pruned]). */
interface CalendarImportStore {
    val state: Flow<CalendarPickupState>

    suspend fun update(today: LocalDate, transform: (CalendarPickupState) -> CalendarPickupState)

    /** Sign-out or a user switch: everything goes, back to the defaults. */
    suspend fun clear()
}

/** In memory: tests and previews. */
class InMemoryCalendarImportStore(initial: CalendarPickupState = CalendarPickupState()) : CalendarImportStore {
    private val flow = MutableStateFlow(initial)
    override val state: Flow<CalendarPickupState> = flow
    val current: CalendarPickupState get() = flow.value

    override suspend fun update(today: LocalDate, transform: (CalendarPickupState) -> CalendarPickupState) {
        flow.update { transform(it).pruned(today) }
    }

    override suspend fun clear() {
        flow.value = CalendarPickupState()
    }
}

/** Its own DataStore file (`calendar_import`), not the shared settings file. The state is one JSON value. */
class DataStoreCalendarImportStore(private val dataStore: DataStore<Preferences>) : CalendarImportStore {

    override val state: Flow<CalendarPickupState> = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { p -> decode(p[STATE]) }
        .distinctUntilChanged()

    override suspend fun update(today: LocalDate, transform: (CalendarPickupState) -> CalendarPickupState) {
        dataStore.edit { p -> p[STATE] = JSON.encodeToString(CalendarPickupState.serializer(), transform(decode(p[STATE])).pruned(today)) }
    }

    override suspend fun clear() {
        dataStore.edit { it.clear() }
    }

    private fun decode(raw: String?): CalendarPickupState {
        if (raw == null) return CalendarPickupState()
        return try {
            JSON.decodeFromString(CalendarPickupState.serializer(), raw)
        } catch (e: SerializationException) {
            CalendarPickupState()
        } catch (e: IllegalArgumentException) {
            CalendarPickupState()
        }
    }

    private companion object {
        val STATE = stringPreferencesKey("state")
        val JSON = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
        }
    }
}
