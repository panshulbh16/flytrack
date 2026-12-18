package app.flytrack.staging

import android.util.Base64
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.flytrack.BuildConfig
import app.flytrack.MainActivity
import app.flytrack.core.result.AuthResult
import app.flytrack.data.repo.SessionState
import dagger.hilt.android.EntryPointAccessors
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.net.HttpURLConnection
import java.net.URI

/** Actual SDK timers/default retry policy and real GoTrue. Never mutates clocks or Auth settings. */
@RunWith(AndroidJUnit4::class)
class LocalAuthExpiryTest {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val result get() = java.io.File(context.filesDir, "auth-expiry-result.json")
    private val signal get() = java.io.File(context.filesDir, "auth-expiry-signal.json")
    private val disconnectedAck get() = java.io.File(context.filesDir, "auth-expiry-disconnected")
    private val reconnectedAck get() = java.io.File(context.filesDir, "auth-expiry-reconnected")
    private var scenario: ActivityScenario<MainActivity>? = null

    @Before
    fun launchRealLocalApp() {
        check(context.packageName == "com.flightnudge.app.localstaging")
        check(BuildConfig.SUPABASE_URL == "http://127.0.0.1:54391")
        val health = URI(BuildConfig.SUPABASE_URL + "/auth/v1/health").toURL().openConnection() as HttpURLConnection
        try {
            health.connectTimeout = 5000; health.readTimeout = 5000
            check(health.responseCode == 200)
            check(Json.parseToJsonElement(health.inputStream.bufferedReader().readText()).jsonObject["version"]?.jsonPrimitive?.content == "v2.199.0")
        } finally { health.disconnect() }
        scenario = ActivityScenario.launch(MainActivity::class.java)
    }

    @After
    fun closeActivity() { scenario?.close() }

    @Test
    fun scheduledRefreshSurvivesOriginalExpiry() = runBlocking {
        check(InstrumentationRegistry.getArguments().getString("authPhase") == "expiry-online")
        val entry = EntryPointAccessors.fromApplication(context.applicationContext, LocalAuthEntryPoint::class.java)
        val repository = entry.authRepository()
        val client = requireNotNull(entry.clientProvider().client)
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        val initial = requireNotNull(client.auth.currentSessionOrNull())
        val original = claims(initial.accessToken)
        val user = requireNotNull(repository.currentUserId)
        val expiry = original.getValue("exp").jsonPrimitive.long * 1000
        assertEquals(60L, original.getValue("exp").jsonPrimitive.long - original.getValue("iat").jsonPrimitive.long)
        assertFalse(result.exists())
        // Polling getters has no network effect. No manual refresh/repository auth call follows.
        awaitUntil(expiry + 20_000) {
            client.auth.currentSessionOrNull()?.let { it.refreshToken != initial.refreshToken } == true
        }
        val rotatedAt = System.currentTimeMillis()
        val renewed = requireNotNull(client.auth.currentSessionOrNull())
        assertTrue("SDK scheduled refresh should precede the original expiry", rotatedAt < expiry)
        assertTrue("Automatic refresh must renew the access token", renewed.accessToken != initial.accessToken)
        assertEquals(user, claims(renewed.accessToken)["sub"]?.jsonPrimitive?.content)
        assertEquals(original["session_id"], claims(renewed.accessToken)["session_id"])
        awaitUntil(expiry + 5_000) { System.currentTimeMillis() > expiry + 1_000 }
        assertTrue(claims(requireNotNull(client.auth.currentSessionOrNull()).accessToken).getValue("exp").jsonPrimitive.long * 1000 > System.currentTimeMillis())
        assertEquals("false", client.postgrest.rpc("current_user_is_pro").data)
        result.writeText(buildJsonObject {
            put("user", user); put("session_id", original.getValue("session_id"))
            put("online_original_expiry_ms", expiry); put("online_rotated_at_ms", rotatedAt)
            put("online_after_expiry_checked_at_ms", System.currentTimeMillis())
            put("online_automatic_refresh", true)
        }.toString())
    }

    @Test
    fun expiredSessionRecoversAutomaticallyAfterTransportReturns() = runBlocking {
        check(InstrumentationRegistry.getArguments().getString("authPhase") == "expiry-offline")
        val prior = Json.parseToJsonElement(result.readText()).jsonObject
        val entry = EntryPointAccessors.fromApplication(context.applicationContext, LocalAuthEntryPoint::class.java)
        val repository = entry.authRepository()
        val client = requireNotNull(entry.clientProvider().client)
        assertEquals(AuthResult.Success, repository.ensureSignedIn())
        val initial = requireNotNull(client.auth.currentSessionOrNull())
        val original = claims(initial.accessToken)
        val user = requireNotNull(repository.currentUserId)
        assertEquals(prior["user"]?.jsonPrimitive?.content, user)
        val expiry = original.getValue("exp").jsonPrimitive.long * 1000
        assertTrue("Need time to disconnect before the SDK's scheduled refresh", expiry - System.currentTimeMillis() > 15_000)
        disconnectedAck.delete(); reconnectedAck.delete()
        signal.writeText(buildJsonObject { put("phase", "disconnect"); put("expiry_ms", expiry) }.toString())
        awaitUntil(System.currentTimeMillis() + 15_000) { disconnectedAck.exists() }
        val disconnectedAt = System.currentTimeMillis()
        // Stay foreground while the real token expires and default SDK refresh attempts fail.
        awaitUntil(expiry + 30_000) { System.currentTimeMillis() > expiry + 1_000 && client.auth.sessionStatus.value is SessionStatus.RefreshFailure }
        val failureAt = System.currentTimeMillis()
        assertEquals(user, repository.currentUserId)
        val retained = repository.session.value
        assertTrue("Offline expiry must retain the anonymous account", retained is SessionState.SignedIn && retained.userId == user)
        signal.writeText(buildJsonObject { put("phase", "reconnect"); put("expired_at_ms", expiry); put("failure_at_ms", failureAt) }.toString())
        awaitUntil(System.currentTimeMillis() + 15_000) { reconnectedAck.exists() }
        val reconnectedAt = System.currentTimeMillis()
        // Keep the same foreground Activity. No ensureSignedIn, refreshSession, lifecycle reset,
        // authenticated request or user action is allowed to trigger the recovery here.
        awaitUntil(System.currentTimeMillis() + 35_000) {
            client.auth.currentSessionOrNull()?.let { it.refreshToken != initial.refreshToken } == true
        }
        val recoveredAt = System.currentTimeMillis()
        val recovered = requireNotNull(client.auth.currentSessionOrNull())
        assertEquals(user, repository.currentUserId)
        assertEquals(original["session_id"], claims(recovered.accessToken)["session_id"])
        assertTrue(claims(recovered.accessToken).getValue("exp").jsonPrimitive.long * 1000 > recoveredAt)
        assertEquals("false", client.postgrest.rpc("current_user_is_pro").data)
        result.writeText(buildJsonObject {
            prior.forEach { (k,v) -> put(k,v) }
            put("offline_original_expiry_ms", expiry); put("disconnected_at_ms", disconnectedAt)
            put("refresh_failure_at_ms", failureAt); put("reconnected_at_ms", reconnectedAt)
            put("automatically_recovered_at_ms", recoveredAt)
            put("offline_pid", android.os.Process.myPid())
            put("offline_identity_retained", true); put("offline_automatic_recovery", true)
            put("status", "passed")
        }.toString())
        signal.writeText("{\"phase\":\"complete\"}")
    }

    private suspend fun awaitUntil(deadline: Long, condition: () -> Boolean) {
        while (System.currentTimeMillis() <= deadline) {
            if (condition()) return
            delay(250)
        }
        error("Timed out waiting for expiry/automatic SDK state transition")
    }

    private fun claims(token: String) = Json.parseToJsonElement(
        String(Base64.decode(token.split('.')[1], Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)),
    ).jsonObject
}
