package app.flytrack.staging

import android.util.Base64
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.flytrack.BuildConfig
import app.flytrack.MainActivity
import app.flytrack.core.result.AuthResult
import dagger.hilt.android.EntryPointAccessors
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.*
import org.junit.Before
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import java.net.HttpURLConnection
import java.net.URI
import java.security.MessageDigest

/** No mock Auth, transport or repository. Run only against the owned real GoTrue service. */
@RunWith(AndroidJUnit4::class)
class LocalRealAuthTest {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val evidence get() = java.io.File(context.filesDir, "real-auth-e2e.json")
    private var scenario: ActivityScenario<MainActivity>? = null

    @Before
    fun requireIsolatedLocalBuild() {
        check(context.packageName == "com.flightnudge.app.localstaging")
        check(BuildConfig.BUILD_TYPE == "localStaging")
        check(BuildConfig.SUPABASE_URL == "http://127.0.0.1:54391")
        // Runtime identity check prevents silently accepting the previous synthetic auth fixture.
        val health = URI(BuildConfig.SUPABASE_URL + "/auth/v1/health").toURL().openConnection() as HttpURLConnection
        try {
            health.connectTimeout = 5000; health.readTimeout = 5000
            check(health.responseCode == 200)
            val version = Json.parseToJsonElement(health.inputStream.bufferedReader().readText()).jsonObject
            check(version["version"]?.jsonPrimitive?.content == "v2.199.0")
        } finally { health.disconnect() }
        // Auth's Android lifecycle must be foregrounded exactly as it is during normal app launch.
        scenario = ActivityScenario.launch(MainActivity::class.java)
    }

    @After
    fun closeActivity() { scenario?.close() }

    @Test
    fun anonymousLoginRefreshLogoutAndNewGuest() = runBlocking {
        check(InstrumentationRegistry.getArguments().getString("authPhase") == "flow")
        val entry = EntryPointAccessors.fromApplication(context.applicationContext, LocalAuthEntryPoint::class.java)
        val repository = entry.authRepository()
        val client = requireNotNull(entry.clientProvider().client)
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        val original = requireNotNull(client.auth.currentSessionOrNull())
        val userA = requireNotNull(repository.currentUserId)
        assertTrue(original.user?.isAnonymous == true)
        assertEquals(userA, claims(original.accessToken)["sub"]?.jsonPrimitive?.content)
        val sessionA = requireNotNull(claims(original.accessToken)["session_id"]?.jsonPrimitive?.content)
        assertFalse(evidence.exists())
        // Make renewed issued-at observably different without waiting for a production token expiry.
        delay(1100)
        assertEquals(true, repository.sessionStillValid())
        val refreshed = requireNotNull(client.auth.currentSessionOrNull())
        assertEquals(userA, repository.currentUserId)
        assertEquals(sessionA, claims(refreshed.accessToken)["session_id"]?.jsonPrimitive?.content)
        assertTrue("Refresh token must rotate", original.refreshToken != refreshed.refreshToken)
        assertTrue("Access token must renew", original.accessToken != refreshed.accessToken)
        assertFalse(Json.parseToJsonElement(client.postgrest.rpc("current_user_is_pro").data).jsonPrimitive.content.toBoolean())

        assertEquals(AuthResult.Success, repository.signOut())
        val replacement = requireNotNull(client.auth.currentSessionOrNull())
        val userB = requireNotNull(repository.currentUserId)
        assertNotEquals(userA, userB)
        assertTrue(replacement.user?.isAnonymous == true)
        assertEquals(userB, claims(replacement.accessToken)["sub"]?.jsonPrimitive?.content)
        val sessionB = requireNotNull(claims(replacement.accessToken)["session_id"]?.jsonPrimitive?.content)

        // Server-side logout must invalidate A's latest refresh token. Existing access JWTs
        // can remain valid until expiry and are deliberately not used as a revocation oracle.
        val replay = URI(BuildConfig.SUPABASE_URL + "/auth/v1/token?grant_type=refresh_token").toURL().openConnection() as HttpURLConnection
        val replayStatus: Int
        val replayCode: String
        try {
            replay.requestMethod = "POST"; replay.doOutput = true
            replay.connectTimeout = 5000; replay.readTimeout = 5000
            replay.setRequestProperty("Content-Type", "application/json")
            replay.setRequestProperty("apikey", BuildConfig.SUPABASE_ANON_KEY)
            replay.outputStream.use { it.write(buildJsonObject { put("refresh_token", refreshed.refreshToken) }.toString().toByteArray()) }
            replayStatus = replay.responseCode
            assertTrue("Logged-out refresh token must be refused", replayStatus == 400 || replayStatus == 401)
            val refusal = Json.parseToJsonElement(requireNotNull(replay.errorStream).bufferedReader().use { it.readText() }).jsonObject
            replayCode = requireNotNull(refusal["error_code"]?.jsonPrimitive?.content)
            assertTrue("Expected a refresh/session revocation error", replayCode in setOf("refresh_token_not_found", "refresh_token_already_used", "session_not_found"))
        } finally { replay.disconnect() }
        assertEquals(true, repository.sessionStillValid())
        assertEquals(userB, repository.currentUserId)
        assertEquals("false", client.postgrest.rpc("current_user_is_pro").data)
        // Identifiers/fingerprints only; never persist or print access/refresh token values.
        evidence.writeText(buildJsonObject {
            put("status", "passed"); put("user_a", userA); put("user_b", userB)
            put("session_a", sessionA); put("session_b", sessionB)
            put("original_refresh_sha256", hash(original.refreshToken))
            put("rotated_refresh_sha256", hash(refreshed.refreshToken))
            put("revoked_refresh_status", replayStatus)
            put("revoked_refresh_code", replayCode)
            put("new_guest_refresh", true)
            put("flow_pid", android.os.Process.myPid())
        }.toString())
    }

    @Test
    fun restoresReplacementGuestAfterProcessRestart() = runBlocking {
        check(InstrumentationRegistry.getArguments().getString("authPhase") == "restore")
        val prior = Json.parseToJsonElement(evidence.readText()).jsonObject
        assertNotEquals(prior["flow_pid"]?.jsonPrimitive?.content, android.os.Process.myPid().toString())
        val entry = EntryPointAccessors.fromApplication(context.applicationContext, LocalAuthEntryPoint::class.java)
        val repository = entry.authRepository()
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        assertEquals(prior["user_b"]?.jsonPrimitive?.content, repository.currentUserId)
        val client = requireNotNull(entry.clientProvider().client)
        assertTrue(client.auth.currentSessionOrNull()?.user?.isAnonymous == true)
        assertEquals("false", client.postgrest.rpc("current_user_is_pro").data)
        evidence.writeText(buildJsonObject {
            prior.forEach { (k,v) -> put(k,v) }
            put("process_restart_restored", true)
            put("restore_pid", android.os.Process.myPid())
        }.toString())
    }

    private fun claims(token: String) = Json.parseToJsonElement(
        String(Base64.decode(token.split('.')[1], Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)),
    ).jsonObject

    private fun hash(token: String) = MessageDigest.getInstance("SHA-256").digest(token.toByteArray())
        .joinToString("") { "%02x".format(it) }
}
