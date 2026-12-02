package app.flytrack.feature.status

import app.flytrack.data.remote.BackendException
import app.flytrack.feature.friends.FakeWave2Api
import app.flytrack.feature.friends.caller
import app.flytrack.testing.FakeClock
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant

/** The "live updates are slower / paused" notice (docs/LAUNCH_CORE_SPEC.md A.9, after the MVP line). */
@OptIn(ExperimentalCoroutinesApi::class)
class ProviderStatusTest {

    private fun status(state: String) = Json.parseToJsonElement("""{ "state": "$state", "search": "ok", "retry_after_s": null }""")

    @Test
    fun `the three states, and everything unknown is ok`() {
        assertEquals(ProviderState.OK, parseProviderState(status("ok")))
        assertEquals(ProviderState.LIMITED, parseProviderState(status("limited")))
        assertEquals(ProviderState.PAUSED, parseProviderState(status("paused")))
        assertEquals("a state of a newer server shows nothing", ProviderState.OK, parseProviderState(status("degraded")))
        assertEquals(ProviderState.OK, parseProviderState(JsonNull))
        assertEquals(ProviderState.OK, parseProviderState(null))
        assertEquals(ProviderState.OK, parseProviderState(JsonPrimitive("paused")))
        assertEquals(ProviderState.OK, parseProviderState(Json.parseToJsonElement("""{ "state": 3 }""")))
        assertEquals(ProviderState.OK, parseProviderState(Json.parseToJsonElement("""{ "search": "unavailable" }""")))
    }

    @Test
    fun `a check is due at first and then every ten minutes`() {
        val t0 = Instant.parse("2026-12-05T10:00:00Z")
        assertTrue(providerStatusDue(null, t0))
        assertFalse(providerStatusDue(t0, t0))
        assertFalse(providerStatusDue(t0, t0 + 9.minutes + 59.seconds))
        assertTrue(providerStatusDue(t0, t0 + 10.minutes))
        assertTrue("a phone clock that jumped back does not block it for good", providerStatusDue(t0, t0 - 1.minutes))
    }

    @Test
    fun `the server is asked at most once per ten minutes and a failure changes nothing`() = runTest {
        val api = FakeWave2Api().apply { answers["provider_status"] = status("limited") }
        val clock = FakeClock()
        val monitor = ProviderStatusMonitor(caller(api), clock, backgroundScope)
        assertEquals(ProviderState.OK, monitor.state.value)

        monitor.checkIfDue()
        runCurrent()
        assertEquals(ProviderState.LIMITED, monitor.state.value)
        repeat(5) { monitor.checkIfDue() }
        runCurrent()
        assertEquals("My flights refresh and detail opens within ten minutes", 1, api.calls.size)

        // A failing call keeps the last answer and is not repeated before the next ten minutes either.
        clock.advance(10.minutes)
        api.answers["provider_status"] = BackendException.Network(IOException())
        monitor.checkIfDue()
        monitor.checkIfDue()
        runCurrent()
        assertEquals(2, api.calls.size)
        assertEquals(ProviderState.LIMITED, monitor.state.value)

        clock.advance(10.minutes)
        api.answers["provider_status"] = status("paused")
        monitor.checkIfDue()
        runCurrent()
        assertEquals(ProviderState.PAUSED, monitor.state.value)

        clock.advance(10.minutes)
        api.answers["provider_status"] = status("ok")
        monitor.checkIfDue()
        runCurrent()
        assertEquals("back to normal: the notice goes", ProviderState.OK, monitor.state.value)
        assertEquals(4, api.calls.size)
        assertTrue(api.calls.all { it.first == "provider_status" && it.second.isEmpty() })
    }

    @Test
    fun `a server without the RPC shows nothing`() = runTest {
        val api = FakeWave2Api().apply { answers["provider_status"] = BackendException.Http(404, "PGRST202", "Could not find the function") }
        val monitor = ProviderStatusMonitor(caller(api), FakeClock(), backgroundScope)
        monitor.checkIfDue()
        runCurrent()
        assertEquals(ProviderState.OK, monitor.state.value)
    }

    @Test
    fun `budget copy never offers a plan and never says limit`() {
        val names = listOf("addflight_budget_title", "addflight_budget_message", "import_budget_notice", "state_budget_limited", "state_budget_paused")
        val files = listOf("strings.xml", "strings_search.xml", "strings_import.xml").map { File("src/main/res/values/$it").readText() }
        names.forEach { name ->
            val text = files.firstNotNullOfOrNull { Regex("""<string name="$name">(.*?)</string>""").find(it)?.groupValues?.get(1) }
            assertTrue("$name is missing", text != null)
            listOf("limit", "Pro", "upgrade", "plan", "quota", "budget").forEach { word ->
                assertFalse("$name says \"$word\": $text", Regex("\\b$word", RegexOption.IGNORE_CASE).containsMatchIn(text!!))
            }
        }
    }
}
