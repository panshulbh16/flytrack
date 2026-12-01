package app.flytrack.feature.terminalmap

import android.content.Context
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.io.IOException
import javax.inject.Inject

/** One airport in the download cache. */
data class CachedTerminalMap(
    val iata: String,
    /** True: OpenStreetMap has no terminal data (no file). */
    val empty: Boolean,
    /** The FeatureCollection's text; null for [empty]. */
    val geojson: String?,
    /** The server's ETag (bare hex), sent back as If-None-Match. */
    val etag: String?,
    /** When the server last confirmed this copy (epoch ms). Freshness counts from here. */
    val checkedAtMs: Long,
    /** `file://` URL of the GeoJSON for MapLibre; null for [empty]. */
    val dataUrl: String?,
) {
    fun isFresh(nowMs: Long): Boolean {
        val age = nowMs - checkedAtMs
        val ttl = if (empty) TerminalMapContract.EMPTY_TTL_MS else TerminalMapContract.CACHE_TTL_MS
        return age in 0 until ttl
    }
}

/** The on-device copy of downloaded maps. An interface so the repository is tested without Android. */
interface TerminalMapCache {
    fun read(iata: String): CachedTerminalMap?
    fun saveMap(iata: String, geojson: String, etag: String?, checkedAtMs: Long)
    fun saveEmpty(iata: String, checkedAtMs: Long)

    /** A 304: the copy is current again. */
    fun touch(iata: String, checkedAtMs: Long)
}

/**
 * `{root}/{IATA}.geojson` (the map, as the server sent it) next to `{root}/{IATA}.meta.json` (etag, when it was
 * last confirmed, or "empty"). On Android [root] is `filesDir/terminal-maps`. Writes go through a temp file and a
 * rename, so a crash never leaves half a map. Keeps at most [maxAirports] airports (least recently confirmed go).
 */
class FileTerminalMapCache(private val root: File, private val maxAirports: Int = MAX_AIRPORTS) : TerminalMapCache {

    @Inject constructor(@ApplicationContext context: Context) : this(File(context.filesDir, TerminalMapContract.CACHE_DIR))

    @Serializable
    private data class Meta(
        val status: String,
        val etag: String? = null,
        val checked_at_ms: Long = 0,
    )

    private val json = Json { ignoreUnknownKeys = true }

    private fun code(iata: String) = iata.trim().uppercase().also { require(VALID.matches(it)) { "bad IATA: $iata" } }
    private fun mapFile(code: String) = File(root, "$code.geojson")
    private fun metaFile(code: String) = File(root, "$code.meta.json")

    @Synchronized
    override fun read(iata: String): CachedTerminalMap? {
        val code = runCatching { code(iata) }.getOrNull() ?: return null
        val meta = readMeta(code) ?: return null
        return when (meta.status) {
            STATUS_EMPTY -> CachedTerminalMap(code, empty = true, geojson = null, etag = null, checkedAtMs = meta.checked_at_ms, dataUrl = null)
            STATUS_OK -> {
                val file = mapFile(code)
                val text = try {
                    file.takeIf { it.isFile }?.readText()
                } catch (e: IOException) {
                    null
                } ?: return null
                CachedTerminalMap(code, empty = false, geojson = text, etag = meta.etag, checkedAtMs = meta.checked_at_ms, dataUrl = "file://${file.absolutePath}")
            }
            else -> null
        }
    }

    @Synchronized
    override fun saveMap(iata: String, geojson: String, etag: String?, checkedAtMs: Long) {
        val code = code(iata)
        ensureRoot()
        writeAtomically(mapFile(code), geojson)
        writeMeta(code, Meta(STATUS_OK, etag, checkedAtMs))
        prune(keep = code)
    }

    @Synchronized
    override fun saveEmpty(iata: String, checkedAtMs: Long) {
        val code = code(iata)
        ensureRoot()
        writeMeta(code, Meta(STATUS_EMPTY, null, checkedAtMs))
        mapFile(code).delete()
        prune(keep = code)
    }

    @Synchronized
    override fun touch(iata: String, checkedAtMs: Long) {
        val code = code(iata)
        val meta = readMeta(code) ?: return
        writeMeta(code, meta.copy(checked_at_ms = checkedAtMs))
    }

    private fun readMeta(code: String): Meta? = try {
        metaFile(code).takeIf { it.isFile }?.readText()?.let { json.decodeFromString(Meta.serializer(), it) }
    } catch (e: IOException) {
        null
    } catch (e: IllegalArgumentException) {
        // kotlinx SerializationException is an IllegalArgumentException: a broken meta file is a cache miss.
        null
    }

    private fun writeMeta(code: String, meta: Meta) = writeAtomically(metaFile(code), json.encodeToString(Meta.serializer(), meta))

    private fun ensureRoot() {
        if (!root.isDirectory && !root.mkdirs() && !root.isDirectory) throw IOException("cannot create $root")
    }

    private fun writeAtomically(target: File, text: String) {
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(target)) {
            target.delete()
            if (!tmp.renameTo(target)) {
                tmp.delete()
                throw IOException("cannot write $target")
            }
        }
    }

    /**
     * Drops the least recently confirmed airports above [maxAirports]. Never [keep], the airport just written: a map the
     * server called stale is saved with a back-dated `checked_at_ms`, so it would otherwise often be the oldest.
     */
    private fun prune(keep: String) {
        val metas = root.listFiles { f -> f.name.endsWith(".meta.json") }.orEmpty()
        if (metas.size <= maxAirports) return
        metas.map { it.name.removeSuffix(".meta.json") }
            .filter { it != keep }
            .map { it to (readMeta(it)?.checked_at_ms ?: 0L) }
            .sortedBy { it.second }
            .take(metas.size - maxAirports)
            .forEach { (code, _) ->
                metaFile(code).delete()
                mapFile(code).delete()
            }
    }

    companion object {
        const val MAX_AIRPORTS = 40
        private const val STATUS_OK = "ok"
        private const val STATUS_EMPTY = "empty"
        private val VALID = Regex("^[A-Z0-9]{3}$")
    }
}
