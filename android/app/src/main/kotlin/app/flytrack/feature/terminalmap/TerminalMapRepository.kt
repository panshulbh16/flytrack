package app.flytrack.feature.terminalmap

import android.content.Context
import android.util.Log
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.SupabaseClientProvider
import app.flytrack.data.repo.AuthRepository
import app.flytrack.di.IoDispatcher
import dagger.Binds
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock

/** Reads the bundled terminal-map files. An interface so the logic is tested without Android assets. */
interface TerminalMapSource {
    /** IATA codes that have a bundled file. */
    fun availableAirports(): Set<String>

    /** The file's text, or null when there is none. */
    fun read(iata: String): String?
}

class AssetTerminalMapSource @Inject constructor(
    @ApplicationContext private val context: Context,
) : TerminalMapSource {
    @Volatile private var cached: Set<String>? = null

    override fun availableAirports(): Set<String> = cached ?: run {
        val names = try {
            context.assets.list(TerminalMapContract.ASSET_DIR).orEmpty().toList()
        } catch (e: IOException) {
            emptyList()
        }
        names.filter { it.endsWith(".geojson") }.map { it.removeSuffix(".geojson").uppercase() }.toSet().also { cached = it }
    }

    override fun read(iata: String): String? {
        if (iata.uppercase() !in availableAirports()) return null
        return try {
            context.assets.open(TerminalMapContract.assetPath(iata)).bufferedReader().use { it.readText() }
        } catch (e: IOException) {
            null
        }
    }
}

/** Where a shown map came from. */
enum class TerminalMapOrigin { BUNDLED, CACHE, NETWORK }

sealed interface TerminalMapLoad {
    /**
     * A map to draw. [stale] is true when it is a saved copy past its 30 days that could not be refreshed
     * (offline, server busy): still shown, with a note.
     */
    data class Ready(val data: TerminalMapData, val origin: TerminalMapOrigin, val stale: Boolean = false) : TerminalMapLoad

    /** 202: the server is building the map from OpenStreetMap right now. */
    data class Building(val retryAfterS: Int) : TerminalMapLoad

    /** OpenStreetMap has no terminal data for this airport. */
    data object Empty : TerminalMapLoad

    /** 402: the server says the user is not Pro. */
    data object ProRequired : TerminalMapLoad

    /** No such airport (or no backend in this build): "Terminal map not available yet". */
    data object NotAvailable : TerminalMapLoad

    /** No connection and no saved copy. */
    data object Offline : TerminalMapLoad

    /** OpenStreetMap or the server failed (503, 5xx, an unreadable answer) and there is no saved copy. */
    data object Unavailable : TerminalMapLoad

    /** A bundled or saved file exists but could not be read (a broken build): shown like [NotAvailable], logged. */
    data object Broken : TerminalMapLoad
}

/**
 * Terminal maps for any airport (P4 section 4 + 4a), in this order:
 * 1. the bundled asset (DEL, BOM, ... when the data build shipped them; works offline from install);
 * 2. the downloaded copy in `filesDir/terminal-maps/` while it is fresh (30 days, 7 for "empty");
 * 3. `GET terminal-map?iata=XXX` (with If-None-Match for an older copy), saved, then drawn.
 * When the network fails, an older saved copy is still shown ([TerminalMapLoad.Ready.stale]).
 * Parsed maps are kept in memory for the process.
 */
@Singleton
class TerminalMapRepository @Inject constructor(
    private val source: TerminalMapSource,
    private val cache: TerminalMapCache,
    private val api: TerminalMapApi,
    private val auth: AuthRepository,
    private val clock: Clock,
    @IoDispatcher private val io: CoroutineDispatcher,
) {
    /** One lock per airport: a slow first build of one airport never blocks another. */
    private val locks = ConcurrentHashMap<String, Mutex>()
    private val parsed = ConcurrentHashMap<String, Parsed>()

    /** [etag] tells a re-downloaded map apart from the parsed one. */
    private data class Parsed(val data: TerminalMapData, val origin: TerminalMapOrigin, val etag: String?)

    fun isAvailable(iata: String): Boolean = iata.uppercase() in source.availableAirports()

    /** Worth offering a button: any airport can have a map now (bundled, or built on demand from OSM). */
    fun isOffered(iata: String): Boolean = isAvailable(iata) || TerminalMapContract.isValidIata(iata)

    /** For the screen. Never throws (cancellation aside). */
    suspend fun load(iata: String, flightId: String? = null): TerminalMapLoad = withContext(io) {
        val code = iata.trim().uppercase()
        if (!TerminalMapContract.isValidIata(code)) return@withContext TerminalMapLoad.NotAvailable
        locks.getOrPut(code) { Mutex() }.withLock { loadLocked(code, flightId) }
    }

    /**
     * Background prefetch (Pro, upcoming flights): one request when there is no fresh copy, never a wait for a
     * build. Returns what happened so the worker can come back for a [TerminalMapLoad.Building] airport.
     */
    suspend fun prefetch(iata: String): TerminalMapLoad = load(iata)

    private suspend fun loadLocked(code: String, flightId: String?): TerminalMapLoad {
        // A trial or pass must be authorized for this flight and airport before reading any shared copy.
        if (flightId == null) {
            // 1. Bundled.
            parsed[code]?.takeIf { it.origin == TerminalMapOrigin.BUNDLED }?.let { return TerminalMapLoad.Ready(it.data, it.origin) }
            source.read(code)?.let { text ->
                return parseOrBroken(code, text, TerminalMapContract.assetUrl(code))?.let { data ->
                    parsed[code] = Parsed(data, TerminalMapOrigin.BUNDLED, null)
                    TerminalMapLoad.Ready(data, TerminalMapOrigin.BUNDLED)
                } ?: TerminalMapLoad.Broken
            }
        }

        // 2. Saved copy.
        val now = clock.now().toEpochMilliseconds()
        val saved = if (flightId == null) cache.read(code) else null
        if (saved != null && saved.isFresh(now)) {
            if (saved.empty) return TerminalMapLoad.Empty
            readySaved(code, saved, stale = false)?.let { return it }
        }
        val fallback: () -> TerminalMapLoad? = {
            saved?.takeIf { !it.empty }?.let { readySaved(code, it, stale = true) }
        }
        // 3. Network.
        when (val signedIn = auth.ensureSignedIn()) {
            AuthResult.Success, AuthResult.IdentityInUse -> Unit
            AuthResult.NotConfigured -> return fallback() ?: TerminalMapLoad.NotAvailable
            AuthResult.Offline -> return fallback() ?: TerminalMapLoad.Offline
            is AuthResult.Failed -> return fallback() ?: TerminalMapLoad.Unavailable.also { logWarn(code, "sign-in failed: ${signedIn.message}") }
        }
        val etag = saved?.takeIf { !it.empty }?.etag
        val answer = try {
            TerminalMapAnswers.parse(api.get(code, etag, flightId))
        } catch (e: CancellationException) {
            throw e
        } catch (e: BackendException.NotConfigured) {
            return fallback() ?: TerminalMapLoad.NotAvailable
        } catch (e: BackendException) {
            return fallback() ?: TerminalMapLoad.Offline
        }
        return when (answer) {
            is TerminalMapAnswer.Map -> saveAndParse(code, answer, now)
            TerminalMapAnswer.NotModified -> {
                if (saved == null || saved.empty) {
                    TerminalMapLoad.Unavailable
                } else {
                    runCatching { cache.touch(code, now) }
                    readySaved(code, saved.copy(checkedAtMs = now), stale = false) ?: TerminalMapLoad.Broken
                }
            }
            TerminalMapAnswer.Empty -> {
                runCatching { cache.saveEmpty(code, now) }.onFailure { logWarn(code, "cache: ${it.message}") }
                parsed.remove(code)
                TerminalMapLoad.Empty
            }
            is TerminalMapAnswer.Building -> fallback() ?: TerminalMapLoad.Building(answer.retryAfterS)
            TerminalMapAnswer.ProRequired -> TerminalMapLoad.ProRequired
            TerminalMapAnswer.UnknownAirport -> TerminalMapLoad.NotAvailable
            is TerminalMapAnswer.Unavailable -> fallback() ?: TerminalMapLoad.Unavailable
            is TerminalMapAnswer.Failed -> {
                logWarn(code, answer.reason)
                fallback() ?: TerminalMapLoad.Unavailable
            }
        }
    }

    private fun saveAndParse(code: String, answer: TerminalMapAnswer.Map, now: Long): TerminalMapLoad {
        // Parse before saving: a body the app cannot read never replaces a good copy.
        val probe = parseOrBroken(code, answer.geojson, TerminalMapContract.assetUrl(code)) ?: return TerminalMapLoad.Broken
        val saved = try {
            // A map the server is refreshing (stale) is asked for again after a day, not 30.
            val checkedAt = if (answer.serverStale) now - TerminalMapContract.CACHE_TTL_MS + TerminalMapContract.STALE_RECHECK_MS else now
            cache.saveMap(code, answer.geojson, answer.etag, checkedAt)
            cache.read(code)
        } catch (e: IOException) {
            logWarn(code, "cache: ${e.message}")
            null
        } catch (e: IllegalArgumentException) {
            logWarn(code, "cache: ${e.message}")
            null
        }
        // MapLibre reads the map from the saved file; without one (disk full) there is nothing to draw.
        val dataUrl = saved?.dataUrl ?: return TerminalMapLoad.Unavailable
        val data = probe.copy(dataUrl = dataUrl)
        parsed[code] = Parsed(data, TerminalMapOrigin.NETWORK, answer.etag)
        return TerminalMapLoad.Ready(data, TerminalMapOrigin.NETWORK)
    }

    private fun readySaved(code: String, saved: CachedTerminalMap, stale: Boolean): TerminalMapLoad? {
        val text = saved.geojson ?: return null
        val dataUrl = saved.dataUrl ?: return null
        val known = parsed[code]?.takeIf { it.origin != TerminalMapOrigin.BUNDLED && it.etag == saved.etag && it.data.dataUrl == dataUrl }
        val data = known?.data ?: parseOrBroken(code, text, dataUrl)?.also {
            parsed[code] = Parsed(it, TerminalMapOrigin.CACHE, saved.etag)
        } ?: return null
        return TerminalMapLoad.Ready(data, TerminalMapOrigin.CACHE, stale)
    }

    private fun parseOrBroken(code: String, text: String, dataUrl: String): TerminalMapData? = try {
        TerminalMapParser.parse(text, code).copy(iata = code, dataUrl = dataUrl)
    } catch (e: SerializationException) {
        logWarn(code, "unreadable terminal map: ${e.message}")
        null
    } catch (e: IllegalArgumentException) {
        logWarn(code, "unreadable terminal map: ${e.message}")
        null
    }

    private fun logWarn(code: String, message: String) {
        runCatching { Log.w("TerminalMap", "$code: $message") }
    }
}

@Module
@InstallIn(SingletonComponent::class)
abstract class TerminalMapModule {
    @Binds
    abstract fun bindTerminalMapSource(impl: AssetTerminalMapSource): TerminalMapSource

    @Binds
    abstract fun bindTerminalMapCache(impl: FileTerminalMapCache): TerminalMapCache

    companion object {
        @Provides
        @Singleton
        fun provideTerminalMapApi(provider: SupabaseClientProvider): TerminalMapApi = SupabaseTerminalMapApi(provider)
    }
}
