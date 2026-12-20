package app.flytrack.feature.airports

import android.content.Context
import app.flytrack.data.remote.SupabaseClientProvider
import app.flytrack.di.IoDispatcher
import dagger.hilt.android.qualifiers.ApplicationContext
import io.github.jan.supabase.postgrest.postgrest
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

@Serializable
data class ArrivalEntry(val name: String? = null, val url: String? = null, val note: String? = null)

@Serializable
private data class OverrideRow(val country: String, val name: String?, val url: String?, val note: String? = null)

@Singleton
class ArrivalDirectory @Inject constructor(
    @ApplicationContext private val context: Context,
    private val provider: SupabaseClientProvider,
    @IoDispatcher private val io: CoroutineDispatcher,
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val cache = context.getSharedPreferences("arrival-directory", Context.MODE_PRIVATE)

    private fun overrides(raw: String): Map<String, ArrivalEntry> =
        json.decodeFromString<List<OverrideRow>>(raw).associate {
            it.country to ArrivalEntry(it.name, it.url, it.note)
        }

    // Download the same small public directory for everyone. No itinerary leaves the phone.
    fun entries() = flow {
        val bundled = runCatching {
            context.assets.open("arrival-forms.json").bufferedReader().use {
                json.decodeFromString<Map<String, ArrivalEntry>>(it.readText())
            }
        }.getOrDefault(emptyMap())
        val cached = runCatching { overrides(cache.getString("rows", null) ?: "[]") }.getOrDefault(emptyMap())
        emit(bundled + cached)
        if (System.currentTimeMillis() - cache.getLong("checked", 0) in 1L..3_600_000L) return@flow
        val fresh = try {
            val raw = provider.client?.postgrest?.from("arrival_overrides")?.select()?.data ?: return@flow
            overrides(raw).also {
                cache.edit().putString("rows", raw).putLong("checked", System.currentTimeMillis()).apply()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            return@flow
        }
        emit(bundled + fresh)
    }.flowOn(io)
}
