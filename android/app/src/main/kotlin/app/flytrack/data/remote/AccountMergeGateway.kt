package app.flytrack.data.remote

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStoreFile
import app.flytrack.di.IoDispatcher
import app.flytrack.feature.account.AccountMergeGateway
import app.flytrack.feature.account.AccountSwitchEffects
import app.flytrack.feature.account.BeginMergeAnswer
import app.flytrack.feature.account.LiveAccountSwitchEffects
import app.flytrack.feature.account.MergeAnswer
import app.flytrack.feature.account.MergeSummary
import app.flytrack.feature.account.PendingMerge
import app.flytrack.feature.account.PendingMergeStore
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import java.io.IOException
import javax.inject.Singleton
import kotlin.time.Instant

// The account merge backend (docs/ACCOUNTS_RELEASE_SPEC.md A.4.1, A.4.4, A.5.2, A.6).

/** `begin_guest_merge()` answer; only these fields are read. */
@Serializable
data class BeginMergeWire(
    val ticket: String,
    @SerialName("expires_at") val expiresAt: String,
    val flights: Int = 0,
    @SerialName("has_data") val hasData: Boolean = true,
)

@Serializable
data class MergeRequestWire(val ticket: String, val action: String = "merge", val platform: String = "android")

@Serializable
data class MergeResultWire(
    @SerialName("flights_moved") val flightsMoved: Int = 0,
    @SerialName("plan_upgraded") val planUpgraded: Boolean = false,
    @SerialName("restore_purchases") val restorePurchases: Boolean = false,
    @SerialName("forwarding_address_changed") val forwardingAddressChanged: Boolean = false,
    @SerialName("calendar_link_changed") val calendarLinkChanged: Boolean = false,
)

@Serializable
data class MergeResponseWire(val ok: Boolean = false, val replay: Boolean = false, val result: MergeResultWire = MergeResultWire())

/** The RPC `begin_guest_merge` as raw JSON text; throws [BackendException]. */
fun interface BeginGuestMergeRpc {
    suspend fun call(): String
}

/** A ticket is 43 base64url characters (A.6); anything else is not ours and is never stored or sent. */
private val TICKET = Regex("^[A-Za-z0-9_-]{43}$")

/** Maps the RPC answer; pure, so the wire contract is unit-tested. */
fun parseBeginMerge(json: Json, text: String): BeginMergeAnswer {
    val wire = try {
        json.decodeFromString(BeginMergeWire.serializer(), text)
    } catch (_: SerializationException) {
        return BeginMergeAnswer.Failed
    } catch (_: IllegalArgumentException) {
        return BeginMergeAnswer.Failed
    }
    if (!TICKET.matches(wire.ticket)) return BeginMergeAnswer.Failed
    val expires = runCatching { Instant.parse(wire.expiresAt) }.getOrNull() ?: return BeginMergeAnswer.Failed
    return BeginMergeAnswer.Ticket(
        PendingMerge(
            ticket = wire.ticket,
            expiresAtMillis = expires.toEpochMilliseconds(),
            flights = wire.flights.coerceAtLeast(0),
            hasData = wire.hasData,
        ),
    )
}

/** RPC failure: `not_a_guest` (raised with errcode P0001) is the only one with a meaning of its own. */
fun beginMergeFailure(e: BackendException): BeginMergeAnswer = when (e) {
    is BackendException.Network -> BeginMergeAnswer.Offline
    is BackendException.Http ->
        if (listOfNotNull(e.code, e.message).any { it.contains(NOT_A_GUEST) }) BeginMergeAnswer.NotGuest else BeginMergeAnswer.Failed
    is BackendException.NotConfigured, is BackendException.Malformed -> BeginMergeAnswer.Failed
}

/** A 200 is a merge whatever its body says; an unreadable body only loses the summary details. */
fun parseMerge(json: Json, text: String): MergeAnswer {
    val result = try {
        json.decodeFromString(MergeResponseWire.serializer(), text).result
    } catch (_: SerializationException) {
        MergeResultWire()
    } catch (_: IllegalArgumentException) {
        MergeResultWire()
    }
    return MergeAnswer.Merged(
        MergeSummary(
            flightsMoved = result.flightsMoved,
            planUpgraded = result.planUpgraded,
            restorePurchases = result.restorePurchases,
            forwardingAddressChanged = result.forwardingAddressChanged,
            calendarLinkChanged = result.calendarLinkChanged,
        ),
    )
}

/** `merge-guest` failure (A.6 table). */
fun mergeFailure(e: BackendException): MergeAnswer = when (e) {
    is BackendException.Network -> MergeAnswer.Offline
    is BackendException.Http -> when {
        // Only the function's own codes: a bare 404 from the gateway (function not deployed yet) keeps the ticket.
        e.status == 404 && e.code == "ticket_not_found" -> MergeAnswer.TicketGone
        e.status == 409 && (e.code == "same_account" || e.code == "guest_not_anonymous") -> MergeAnswer.TicketGone
        // Same as iOS: a ticket the server cannot read will never work, so forget it instead of retrying for 7 days.
        e.status == 400 && e.code == "bad_input" -> MergeAnswer.TicketGone
        else -> MergeAnswer.Failed
    }
    is BackendException.NotConfigured, is BackendException.Malformed -> MergeAnswer.Failed
}

private const val NOT_A_GUEST = "not_a_guest"
private const val MERGE_FUNCTION = "merge-guest"

class SupabaseAccountMergeGateway(
    private val rpc: BeginGuestMergeRpc,
    private val api: BackendApi,
    private val json: Json,
) : AccountMergeGateway {

    override suspend fun beginGuestMerge(): BeginMergeAnswer = try {
        parseBeginMerge(json, rpc.call())
    } catch (e: CancellationException) {
        throw e
    } catch (e: BackendException) {
        beginMergeFailure(e)
    }

    override suspend fun merge(ticket: String): MergeAnswer {
        if (!TICKET.matches(ticket)) return MergeAnswer.TicketGone
        val body = json.encodeToString(MergeRequestWire.serializer(), MergeRequestWire(ticket))
        return try {
            parseMerge(json, api.invokeFunction(MERGE_FUNCTION, body))
        } catch (e: CancellationException) {
            throw e
        } catch (e: BackendException) {
            mergeFailure(e)
        }
    }
}

/** Stored form of [PendingMerge]. */
@Serializable
private data class PendingMergeWire(
    val ticket: String,
    @SerialName("expires_at_millis") val expiresAtMillis: Long,
    val flights: Int,
    @SerialName("has_data") val hasData: Boolean,
)

/**
 * [PendingMergeStore] in its OWN DataStore file (`account_merge`), so neither the user-data wipe nor
 * `SettingsStore.clearUserPreferences` touches it. An unreadable value counts as none.
 */
class DataStorePendingMergeStore(
    private val dataStore: DataStore<Preferences>,
    private val json: Json,
) : PendingMergeStore {

    override val pending: Flow<PendingMerge?> = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { decode(it[KEY]) }
        .distinctUntilChanged()

    override suspend fun load(): PendingMerge? = pending.first()

    override suspend fun save(merge: PendingMerge) {
        val wire = PendingMergeWire(merge.ticket, merge.expiresAtMillis, merge.flights, merge.hasData)
        dataStore.edit { it[KEY] = json.encodeToString(PendingMergeWire.serializer(), wire) }
    }

    override suspend fun clear() {
        dataStore.edit { it.remove(KEY) }
    }

    private fun decode(text: String?): PendingMerge? {
        if (text == null) return null
        val wire = try {
            json.decodeFromString(PendingMergeWire.serializer(), text)
        } catch (_: SerializationException) {
            return null
        } catch (_: IllegalArgumentException) {
            return null
        }
        return PendingMerge(wire.ticket, wire.expiresAtMillis, wire.flights, wire.hasData)
    }

    private companion object {
        val KEY = stringPreferencesKey("pending_guest_merge")
    }
}

@Module
@InstallIn(SingletonComponent::class)
object AccountMergeModule {
    @Provides
    @Singleton
    fun provideAccountMergeGateway(provider: SupabaseClientProvider, api: BackendApi, json: Json): AccountMergeGateway {
        val rest = SupabaseBackendApi(provider, json)
        return SupabaseAccountMergeGateway(rpc = { rest.rpcWithoutArguments("begin_guest_merge") }, api = api, json = json)
    }

    @Provides
    @Singleton
    fun providePendingMergeStore(
        @ApplicationContext context: Context,
        @IoDispatcher io: CoroutineDispatcher,
        json: Json,
    ): PendingMergeStore = DataStorePendingMergeStore(
        PreferenceDataStoreFactory.create(
            scope = CoroutineScope(io + SupervisorJob()),
            produceFile = { context.preferencesDataStoreFile("account_merge") },
        ),
        json,
    )

    @Provides
    fun provideAccountSwitchEffects(impl: LiveAccountSwitchEffects): AccountSwitchEffects = impl
}
