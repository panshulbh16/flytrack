package app.flytrack.data.remote

import io.github.jan.supabase.auth.MemoryCodeVerifierCache
import io.github.jan.supabase.auth.MemorySessionManager
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.auth.user.UserSession
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test
import java.io.File
import java.net.HttpURLConnection
import java.net.URI

/** Opt-in integration test for the two synthetic identities issued by the loopback staging fixture. */
class LocalExchangePostgrestTest {
    private val gateway = "http://127.0.0.1:54391"

    private fun exchange(opaque: String): String {
        val request = URI("$gateway/functions/v1/local-token-exchange").toURL().openConnection() as HttpURLConnection
        try {
            request.instanceFollowRedirects = false
            request.connectTimeout = 5000
            request.readTimeout = 10000
            request.requestMethod = "POST"
            request.setRequestProperty("Authorization", "Bearer $opaque")
            request.doOutput = true
            request.outputStream.use { }
            assertEquals(200, request.responseCode)
            val body = request.inputStream.bufferedReader().use { it.readText() }
            return FlyTrackJson.parseToJsonElement(body).jsonObject.getValue("access_token").jsonPrimitive.content
        } finally {
            request.disconnect()
        }
    }

    @Test
    fun exchangedSessionsReadOnlyTheirOwnProfiles() {
        val path = System.getenv("FLYTRACK_ANDROID_EXCHANGE_FIXTURE")
        assumeNotNull(path)
        val fixture = FlyTrackJson.parseToJsonElement(File(requireNotNull(path)).readText()).jsonObject
        val accounts = fixture.getValue("accounts").jsonArray.map { it.jsonObject }
        val ids = accounts.map { it.getValue("userId").jsonPrimitive.content }
        assertEquals(2, accounts.size)
        assertEquals(2, ids.distinct().size)
        runBlocking {
            val provider = SupabaseClientProvider(
                BackendConfig(gateway, "local-staging-anon", ""), FlyTrackJson,
                configureAuth = {
                    sessionManager = MemorySessionManager()
                    codeVerifierCache = MemoryCodeVerifierCache()
                    enableLifecycleCallbacks = false
                },
            )
            val client = requireNotNull(provider.client)
            val api = SupabaseBackendApi(provider, FlyTrackJson)
            try {
                client.auth.awaitInitialization()
                accounts.forEachIndexed { i, account ->
                    val token = exchange(account.getValue("opaque").jsonPrimitive.content)
                    client.auth.importSession(UserSession(
                        accessToken = token, refreshToken = "", expiresIn = 60, tokenType = "bearer",
                        user = UserInfo(aud = "authenticated", id = ids[i]),
                    ), autoRefresh = false)
                    val own = api.profile(ids[i])
                    assertEquals(ids[i], own?.id)
                    assertTrue(!own?.displayName.isNullOrBlank())
                    assertNull(api.profile(ids[1 - i]))
                }
            } finally {
                client.close()
            }
        }
    }
}
