package app.flytrack.feature.forwarding

import app.flytrack.data.remote.BackendException
import app.flytrack.feature.friends.FakeWave2Api
import app.flytrack.feature.friends.RemoteResult
import app.flytrack.feature.friends.caller
import app.flytrack.testing.MainDispatcherRule
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.io.IOException
import kotlin.time.Instant

/** Import by email, launch core C.9 and C.10: outcome table, status JSON, link-host guard, fallback, the screen's state. */
class ForwardingTest {
    @get:Rule val main = MainDispatcherRule()

    private val address = "trips+abcdefghjk@in.airbourne.voylark.com"

    /** The example of the contract (C.7), with fields this app version does not know. */
    private val full = """
        { "address": "$address",
          "is_pro": true,
          "future_field": { "anything": [1, 2, 3] },
          "confirmation": { "id": 12, "provider": "gmail", "code": "123456789",
                            "link": "https://mail-settings.google.com/mail/vf-%5BANGjdJ8example%5D-abc",
                            "account": "as•••@gmail.com",
                            "received_at": "2026-12-05T08:14:02Z", "expires_at": "2026-12-12T08:14:02Z",
                            "new_thing": true },
          "imports": [ { "id": 88, "received_at": "2026-12-05T09:00:11Z", "from_domain": "goindigo.in",
                         "status": "added", "flights_added": 2, "reason": null, "parser": "indigo" },
                       { "id": 87, "received_at": "2026-12-04T09:00:11Z", "from_domain": "example.com",
                         "status": "error", "flights_added": 0, "reason": "search_provider_budget" } ] }
    """.trimIndent()

    private fun parse(text: String) = parseForwardingStatus(Json.parseToJsonElement(text))

    // ---- outcome table ----------------------------------------------------------------------------

    @Test
    fun `the outcome table of the contract`() {
        assertEquals(ForwardingOutcome.Added(1), forwardingOutcome("added", null, 1))
        assertEquals(ForwardingOutcome.Added(3), forwardingOutcome("added", null, 3))
        assertEquals("flights win over the reason", ForwardingOutcome.Added(2), forwardingOutcome("added", "already_tracked", 2))
        assertEquals(ForwardingOutcome.AlreadyTracked, forwardingOutcome("added", "already_tracked", 0))
        assertEquals(ForwardingOutcome.NoFlights, forwardingOutcome("no_flights", null, 0))
        assertEquals(ForwardingOutcome.NotPro, forwardingOutcome("not_pro", null, 0))
        assertEquals(ForwardingOutcome.TrackingLimit, forwardingOutcome("error", "tracking_limit", 0))
        assertEquals(ForwardingOutcome.TooLarge, forwardingOutcome("error", "too_large", 0))
        listOf("search_provider_budget", "search_rate_limited", "search_provider_error", "sender_rate", "parse_failed", "parse_timeout", "internal", "something_new", null).forEach {
            assertEquals("error / $it", ForwardingOutcome.Retry, forwardingOutcome("error", it, 0))
        }
        assertEquals("an unknown status", ForwardingOutcome.Retry, forwardingOutcome("queued", null, 0))
        assertEquals(ForwardingOutcome.Retry, forwardingOutcome(null, null, 0))
    }

    @Test
    fun `paused flight lookups never read as a limit or a plan problem`() {
        val outcome = forwardingOutcome("error", "search_provider_budget", 0)
        assertEquals(ForwardingOutcome.Retry, outcome)
        assertFalse(outcome == ForwardingOutcome.TrackingLimit || outcome == ForwardingOutcome.NotPro)
    }

    // ---- JSON -------------------------------------------------------------------------------------

    @Test
    fun `timestamps in the shape Postgres writes into jsonb are read`() {
        // to_jsonb(timestamptz) gives microseconds and a +00:00 offset, not a Z.
        val status = parse(
            full.replace("2026-12-05T08:14:02Z", "2026-12-05T08:14:02.123456+00:00")
                .replace("2026-12-05T09:00:11Z", "2026-12-05T14:30:11.5+05:30"),
        )
        assertEquals(Instant.parse("2026-12-05T08:14:02.123456Z"), status.confirmation!!.receivedAt)
        assertEquals(Instant.parse("2026-12-05T09:00:11.5Z"), status.imports.first().receivedAt)
    }

    @Test
    fun `status with a confirmation and imports, unknown fields ignored`() {
        val status = parse(full)
        assertEquals(address, status.address)
        assertTrue(status.detailsAvailable)
        val c = status.confirmation!!
        assertEquals(12L, c.id)
        assertEquals("123456789", c.code)
        assertEquals("as•••@gmail.com", c.account)
        assertEquals(Instant.parse("2026-12-05T08:14:02Z"), c.receivedAt)
        assertEquals(Instant.parse("2026-12-12T08:14:02Z"), c.expiresAt)
        assertTrue(c.canOpenLink)
        assertEquals(2, status.imports.size)
        val first = status.imports[0]
        assertEquals(88L, first.id)
        assertEquals("goindigo.in", first.fromDomain)
        assertEquals(ForwardingOutcome.Added(2), first.outcome)
        assertEquals(Instant.parse("2026-12-05T09:00:11Z"), first.receivedAt)
        assertEquals(ForwardingOutcome.Retry, status.imports[1].outcome)
    }

    @Test
    fun `status without a confirmation and for a new user`() {
        val status = parse("""{ "address": "$address", "is_pro": true, "confirmation": null, "imports": [] }""")
        assertNull(status.confirmation)
        assertTrue(status.imports.isEmpty())
        // Keys missing altogether read the same.
        assertEquals(ForwardingStatus(address), parse("""{ "address": "$address" }"""))
    }

    @Test
    fun `rows the app cannot read are left out, not fatal`() {
        val status = parse(
            """{ "address": "$address",
                 "confirmation": { "provider": "gmail", "code": "123456" },
                 "imports": [ 7, { "status": "added" }, { "id": 5 }, { "id": 6, "status": "no_flights", "flights_added": "x" } ] }""",
        )
        assertNull("a confirmation without id and link is no confirmation", status.confirmation)
        assertEquals(listOf(6L), status.imports.map { it.id })
        assertEquals(0, status.imports.single().flightsAdded)
    }

    @Test
    fun `a code that is not 6 to 12 digits is dropped but the link stays usable`() {
        val c = parse("""{ "address": "$address", "confirmation": { "id": 1, "code": "12ab", "link": "https://mail.google.com/mail/vf-abcdefghij" } }""").confirmation!!
        assertNull(c.code)
        assertTrue(c.canOpenLink)
        assertNull(c.account)
    }

    @Test
    fun `at most ten imports are kept`() {
        val rows = (1..14).joinToString(",") { """{ "id": $it, "status": "no_flights" }""" }
        assertEquals((1L..10L).toList(), parse("""{ "address": "$address", "imports": [ $rows ] }""").imports.map { it.id })
    }

    @Test
    fun `no usable address is an error`() {
        assertThrows(IllegalArgumentException::class.java) { parse("""{ "imports": [] }""") }
        assertThrows(IllegalArgumentException::class.java) { parse("""{ "address": "not an address" }""") }
        assertThrows(IllegalArgumentException::class.java) { parseForwardingStatus(JsonNull) }
        assertThrows(IllegalArgumentException::class.java) { parseForwardingStatus(JsonPrimitive(address)) }
    }

    // ---- link-host guard --------------------------------------------------------------------------

    @Test
    fun `only Google's two mail hosts over https may be opened`() {
        listOf(
            "https://mail.google.com/mail/vf-abc",
            "https://mail-settings.google.com/mail/vf-%5Babc%5D-def",
            "https://mail.google.com/mail/uf-abc",
        ).forEach { assertTrue(it, isGmailConfirmLink(it)) }
        listOf(
            null,
            "",
            "http://mail.google.com/mail/vf-abc",
            "https://mail.google.com.evil.example/mail/vf-abc",
            "https://mail-settings.google.com.evil.example/mail/",
            "https://evil.example/https://mail.google.com/",
            "https://accounts.google.com/mail/vf-abc",
            "https://mail.google.com",
            "https://mail.google.com@evil.example/",
            "HTTPS://MAIL.GOOGLE.COM/mail/vf-abc",
            " https://mail.google.com/mail/vf-abc",
            "https://mail.google.com/mail/vf-abc\nhttps://evil.example",
            "javascript:alert(1)",
            "intent://mail.google.com/#Intent;scheme=https;end",
        ).forEach { assertFalse("$it", isGmailConfirmLink(it)) }
    }

    @Test
    fun `a confirmation with a link on another host is shown without a way to open it`() {
        val c = parse("""{ "address": "$address", "confirmation": { "id": 3, "code": "654321", "link": "https://evil.example/mail/vf-abc" } }""").confirmation!!
        assertFalse(c.canOpenLink)
        assertEquals("654321", c.code)
    }

    // ---- repository -------------------------------------------------------------------------------

    @Test
    fun `status is one call and needs no second one`() = runTest {
        val api = FakeWave2Api().apply { answers["my_forwarding_status"] = Json.parseToJsonElement(full) }
        val result = SupabaseForwardingRepository(caller(api)).status()
        assertEquals(12L, (result as RemoteResult.Ok).value.confirmation?.id)
        assertEquals(listOf("my_forwarding_status"), api.calls.map { it.first })
    }

    @Test
    fun `a server without the status RPC falls back to the address alone`() = runTest {
        listOf(BackendException.Http(404, "PGRST202", "Could not find the function public.my_forwarding_status"), BackendException.Http(404, null, "Not Found")).forEach { missing ->
            val api = FakeWave2Api().apply {
                answers["my_forwarding_status"] = missing
                answers["my_forwarding_address"] = JsonPrimitive(address)
            }
            val result = SupabaseForwardingRepository(caller(api)).status()
            assertEquals(ForwardingStatus(address, detailsAvailable = false), (result as RemoteResult.Ok).value)
            assertEquals(listOf("my_forwarding_status", "my_forwarding_address"), api.calls.map { it.first })
        }
        assertTrue(isMissingRpc(404, "PGRST202"))
        assertTrue(isMissingRpc(404, null))
        assertFalse(isMissingRpc(500, "XX000"))
        assertFalse(isMissingRpc(401, "42501"))
    }

    @Test
    fun `other failures are not a reason to fall back`() = runTest {
        val api = FakeWave2Api().apply {
            answers["my_forwarding_status"] = BackendException.Http(403, "42501", "not_authenticated")
            answers["my_forwarding_address"] = JsonPrimitive(address)
        }
        assertTrue(SupabaseForwardingRepository(caller(api)).status() is RemoteResult.Refused)
        assertEquals(1, api.calls.size)
        api.answers["my_forwarding_status"] = BackendException.Network(IOException())
        assertEquals(RemoteResult.Offline, SupabaseForwardingRepository(caller(api)).status())
    }

    @Test
    fun `dismiss sends the id`() = runTest {
        val api = FakeWave2Api()
        assertEquals(RemoteResult.Ok(Unit), SupabaseForwardingRepository(caller(api)).dismissConfirmation(12))
        val (name, args) = api.calls.single()
        assertEquals("dismiss_forwarding_confirmation", name)
        assertEquals(12L, args["p_id"]!!.jsonPrimitive.long)
        assertEquals(setOf("p_id"), args.keys)
    }

    // ---- the screen's state -----------------------------------------------------------------------

    private fun kotlinx.coroutines.test.TestScope.model(api: FakeWave2Api) = EmailForwardingViewModel(SupabaseForwardingRepository(caller(api)))

    @Test
    fun `a free user gets the teaser and no call at all`() = runTest {
        val api = FakeWave2Api().apply { answers["my_forwarding_status"] = Json.parseToJsonElement(full) }
        val vm = model(api)
        vm.setPro(false)
        assertEquals(ForwardingUiState.Locked, vm.uiState.value)
        vm.refresh()
        vm.confirmDone()
        assertTrue(api.calls.isEmpty())
    }

    @Test
    fun `opening loads once, I've confirmed removes the card`() = runTest {
        val api = FakeWave2Api().apply { answers["my_forwarding_status"] = Json.parseToJsonElement(full) }
        val vm = model(api)
        vm.setPro(true)
        val ready = vm.uiState.value as ForwardingUiState.Ready
        assertEquals(address, ready.address)
        assertEquals(12L, ready.confirmation?.id)
        assertEquals(2, ready.imports.size)
        vm.setPro(true)
        assertEquals("one call on open", 1, api.calls.size)

        vm.confirmDone()
        val after = vm.uiState.value as ForwardingUiState.Ready
        assertNull(after.confirmation)
        assertFalse(after.dismissing)
        assertEquals(2, after.imports.size)
        assertEquals("dismiss_forwarding_confirmation", api.calls.last().first)
        vm.confirmDone() // no card: nothing to send
        assertEquals(2, api.calls.size)
    }

    @Test
    fun `the card stays when the server could not be told`() = runTest {
        val api = FakeWave2Api().apply {
            answers["my_forwarding_status"] = Json.parseToJsonElement(full)
            answers["dismiss_forwarding_confirmation"] = BackendException.Network(IOException())
        }
        val vm = model(api)
        vm.setPro(true)
        vm.confirmDone()
        val state = vm.uiState.value as ForwardingUiState.Ready
        assertEquals(12L, state.confirmation?.id)
        assertFalse(state.dismissing)
    }

    @Test
    fun `refresh replaces what is shown and a failed refresh keeps it`() = runTest {
        val api = FakeWave2Api().apply { answers["my_forwarding_status"] = Json.parseToJsonElement("""{ "address": "$address" }""") }
        val vm = model(api)
        vm.setPro(true)
        assertNull((vm.uiState.value as ForwardingUiState.Ready).confirmation)

        api.answers["my_forwarding_status"] = Json.parseToJsonElement(full)
        vm.refresh()
        val refreshed = vm.uiState.value as ForwardingUiState.Ready
        assertEquals("the Gmail confirmation that arrived meanwhile", 12L, refreshed.confirmation?.id)
        assertFalse(refreshed.refreshing)

        api.answers["my_forwarding_status"] = BackendException.Network(IOException())
        vm.refresh()
        val kept = vm.uiState.value as ForwardingUiState.Ready
        assertEquals(12L, kept.confirmation?.id)
        assertEquals(2, kept.imports.size)
        assertFalse(kept.refreshing)
        assertEquals(3, api.calls.size)
    }

    // ---- copy -------------------------------------------------------------------------------------

    @Test
    fun `forwarding copy is global and never promises what the app cannot do`() {
        val text = File("src/main/res/values/strings_forwarding.xml").readText()
        listOf("IndiGo", "Air India", "MakeMyTrip", "Vistara", "SpiceJet", "Cleartrip", "Yatra").forEach {
            assertFalse("a brand of one country in forwarding copy: $it", text.contains(it, ignoreCase = true))
        }
        // "After the MVP line" controls are not drawn until they work.
        assertFalse(text.contains("forwarding_reset_action"))
    }
}
