package app.flytrack.data.remote

import io.github.jan.supabase.exceptions.HttpRequestException
import io.github.jan.supabase.postgrest.RpcMethod
import io.github.jan.supabase.annotations.SupabaseExperimental
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Count
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.HttpRequestData
import io.ktor.http.content.OutgoingContent
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.add
import kotlinx.serialization.json.JsonPrimitive
import io.ktor.http.HttpHeaders
import io.ktor.http.headersOf
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Executes the pinned real SDK, so its implicit empty Prefer header is covered at the wire boundary. */
@OptIn(SupabaseExperimental::class)
class InviteRpcPreferencesTest {
    @Test
    fun `plain SDK invite RPCs send no Prefer header while unrelated calls retain preferences`() = runTest {
        val requests = mutableListOf<HttpRequestData>()
        val engine = MockEngine { request ->
            requests += request
            respond("{}", headers = headersOf(HttpHeaders.ContentType, "application/json"))
        }
        val provider = SupabaseClientProvider(
            BackendConfig("https://demo.supabase.co", "anon-key", ""), FlyTrackJson,
            engineFactory = { engine }, installAuth = false,
        )
        val client = requireNotNull(provider.client)
        val args = buildJsonObject { put("p_code", "ABCD2345") }
        try {
            client.postgrest.rpc("accept_friend_invite", args)
            client.postgrest.rpc("accept_family_invite", args)
            assertNull(requests[0].headers["Prefer"])
            assertNull(requests[1].headers["Prefer"])
            // Optional local rehearsal artifact: actual pinned SDK request bytes, no credentials.
            System.getenv("FLYTRACK_ANDROID_REQUEST_FIXTURE")?.let { path ->
                require(java.io.File(path).isAbsolute)
                val artifact = buildJsonArray {
                    requests.take(2).forEach { request ->
                        add(buildJsonObject {
                            put("method", request.method.value)
                            put("path", request.url.encodedPath)
                            put("body", String((request.body as OutgoingContent.ByteArrayContent).bytes(), Charsets.UTF_8))
                            put("prefer", buildJsonArray {
                                request.headers.getAll("Prefer").orEmpty().forEach { add(JsonPrimitive(it)) }
                            })
                        })
                    }
                }
                java.io.File(path).writeText(artifact.toString())
            }
            for (preferences in listOf(listOf(""), listOf(" ", "\t"))) {
                client.postgrest.rpc("accept_friend_invite", args) {
                    preferences.forEach { headers.append("Prefer", it) }
                }
                assertNull(requests.last().headers["Prefer"])
            }
            client.postgrest.rpc("my_family") { count(Count.EXACT) }
            assertEquals("count=exact", requests.last().headers["Prefer"])
            // A read-only request is outside this POST-only transport policy.
            client.postgrest.rpc("accept_friend_invite", args) { method = RpcMethod.GET; count(Count.EXACT) }
            assertEquals("count=exact", requests.last().headers["Prefer"])
        } finally { client.close() }
    }

    @Test
    fun `explicit dry run or count on invite acceptance fails before network instead of becoming a real mutation`() = runTest {
        var sends = 0
        val engine = MockEngine {
            sends++
            respond("{}", headers = headersOf(HttpHeaders.ContentType, "application/json"))
        }
        val provider = SupabaseClientProvider(
            BackendConfig("https://demo.supabase.co", "anon-key", ""), FlyTrackJson,
            engineFactory = { engine }, installAuth = false,
        )
        val client = requireNotNull(provider.client)
        val args = buildJsonObject { put("p_code", "ABCD2345") }
        try {
            val dryRun = runCatching { client.postgrest.rpc("accept_friend_invite", args) { dryRun() } }
            assertTrue(dryRun.exceptionOrNull() is HttpRequestException)
            assertTrue(dryRun.exceptionOrNull()?.message.orEmpty().contains("Invite acceptance does not support request preferences"))
            assertEquals(0, sends)
            val count = runCatching { client.postgrest.rpc("accept_family_invite", args) { count(Count.EXACT) } }
            assertTrue(count.exceptionOrNull() is HttpRequestException)
            assertTrue(count.exceptionOrNull()?.message.orEmpty().contains("Invite acceptance does not support request preferences"))
            assertEquals(0, sends)
            for (preferences in listOf(listOf("", "tx=rollback"), listOf("tx=rollback", ""), listOf("return=representation"))) {
                val mixed = runCatching {
                    client.postgrest.rpc("accept_friend_invite", args) {
                        preferences.forEach { headers.append("Prefer", it) }
                    }
                }
                assertTrue(mixed.exceptionOrNull() is HttpRequestException)
                assertTrue(mixed.exceptionOrNull()?.message.orEmpty().contains("Invite acceptance does not support request preferences"))
                assertEquals(0, sends)
            }
            assertEquals(0, sends)
        } finally { client.close() }
    }
}
