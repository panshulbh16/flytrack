package app.flytrack.staging

import android.os.SystemClock
import app.flytrack.core.result.ActionResult
import app.flytrack.data.repo.LocalUserData
import app.flytrack.data.repo.ProfileRepository
import app.flytrack.data.remote.FlyTrackJson
import app.flytrack.data.remote.SupabaseBackendApi
import app.flytrack.data.remote.SupabaseClientProvider
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import javax.inject.Inject
import javax.inject.Singleton
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.auth.user.UserSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.boolean
import java.net.HttpURLConnection
import java.net.URI

/** Local-staging composition for the app's shared SDK session, Room cache, and profile repository. */
@Singleton
class LocalExchangeProfile @Inject constructor(
    provider: SupabaseClientProvider,
    private val profiles: ProfileRepository,
    private val localData: LocalUserData,
) {
    private val gateway = "http://127.0.0.1:54391"
    private val client = requireNotNull(provider.client)
    private val api = SupabaseBackendApi(provider, FlyTrackJson)
    private val lock = Mutex()
    private var selected: String? = null
    private var renewal: Job? = null
    private var refreshAt = 0L
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    suspend fun load(userId: String, opaque: String, otherId: String): String = lock.withLock {
        client.auth.awaitInitialization()
        val changed = selected != userId || client.auth.currentUserOrNull()?.id != userId
        if (changed || SystemClock.elapsedRealtime() >= refreshAt) {
            // Exchange first so an unavailable issuer cannot wipe a working account.
            val session = exchange(userId, opaque)
            if (changed) localData.clear()
            client.auth.importSession(session, autoRefresh = false)
            renewal?.cancel()
            selected = userId
            renewal = scope.launch { renewWhileSelected(userId, opaque) }
        }
        check(profiles.refresh() == ActionResult.Success)
        check(api.profile(otherId) == null)
        withTimeout(10000) {
            requireNotNull(profiles.observeProfile().first { it?.id == userId }?.displayName)
        }
    }

    private suspend fun renewWhileSelected(userId: String, opaque: String) {
        while (currentCoroutineContext().isActive) {
            delay((refreshAt - SystemClock.elapsedRealtime()).coerceAtLeast(1000))
            try {
                lock.withLock {
                    if (selected != userId || client.auth.currentUserOrNull()?.id != userId) return
                    val session = exchange(userId, opaque)
                    ensureActiveSession(userId)
                    client.auth.importSession(session, autoRefresh = false)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                delay(5000)
            }
        }
    }

    private fun ensureActiveSession(userId: String) {
        check(client.auth.currentUserOrNull()?.id == userId)
    }

    private suspend fun exchange(userId: String, opaque: String): UserSession {
        val requestedAt = SystemClock.elapsedRealtime()
        val result = withContext(Dispatchers.IO) {
            val request = URI("$gateway/functions/v1/local-token-exchange").toURL().openConnection() as HttpURLConnection
            try {
                request.instanceFollowRedirects = false
                request.connectTimeout = 5000
                request.readTimeout = 10000
                request.requestMethod = "POST"
                request.setRequestProperty("Authorization", "Bearer $opaque")
                request.doOutput = true
                request.outputStream.use { }
                check(request.responseCode == 200)
                val body = request.inputStream.bufferedReader().use { it.readText() }
                FlyTrackJson.parseToJsonElement(body).jsonObject
            } finally {
                request.disconnect()
            }
        }
        val ttl = result.getValue("expires_in").jsonPrimitive.long
        require(ttl in 1..60)
        val token = result.getValue("access_token").jsonPrimitive.content
        val parts = token.split('.')
        require(parts.size == 3)
        val payload = android.util.Base64.decode(parts[1], android.util.Base64.URL_SAFE)
        val claims = FlyTrackJson.parseToJsonElement(payload.decodeToString()).jsonObject
        require(claims.getValue("sub").jsonPrimitive.content == userId)
        refreshAt = requestedAt + (ttl - 1) * 1000
        return UserSession(
            accessToken = token,
            refreshToken = "", expiresIn = ttl, tokenType = "bearer",
            user = UserInfo(aud = "authenticated", id = userId, isAnonymous = claims.getValue("is_anonymous").jsonPrimitive.boolean),
        )
    }

}
