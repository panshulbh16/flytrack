package app.flytrack.feature.friends

import app.flytrack.ui.nav.IncomingIntent
import app.flytrack.ui.nav.LaunchRequest
import app.flytrack.ui.nav.resolveLaunchRequest
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SharedFlightTest {
    private fun request(url: String) = resolveLaunchRequest(IncomingIntent(action = "android.intent.action.VIEW", data = url))

    @Test fun onlyVerifiedFlightFragmentsOpenTheReadOnlyViewer() {
        val token = "x".repeat(41) + "_-"
        for (path in listOf("f", "share")) {
            assertEquals(token, (request("https://flightnudge.com/$path/#$token") as LaunchRequest.SharedFlight).token)
        }
        for (root in listOf("http://flightnudge.com/f/#", "https://flightnudge.com.invalid/f/#",
            "https://evil@flightnudge.com/f/#", "https://flightnudge.com/f/?t=", "https://flightnudge.com/f/#bad%20")) {
            assertNull((request(root + token) as? LaunchRequest.SharedFlight)?.token)
        }
        assertEquals(LaunchRequest.OpenFamily, resolveLaunchRequest(IncomingIntent(familyAlert = true, flightId = "11111111-2222-4333-8444-555555555555")))
    }

    @Test fun enforceServerExpiryIncludingTimeInTransit() {
        val now = TimeSource.Monotonic.markNow()
        val raw = """{"friend_id":"f","flight_id":"id","server_time":"2026-12-28T09:00:00Z","expires_at":"2026-12-28T09:00:30Z",
            "flight":{"carrier":"QA","number":"123","date":"2026-12-28","dep":{"iata":"DEL"},"arr":{"iata":"BLR"}}}"""
        assertEquals("BLR", parseLinkedFlight(raw, now)?.flight?.arrIata)
        assertNull(parseLinkedFlight(raw, now - 31.seconds))
        assertNull(parseLinkedFlight(raw.replace("09:00:30","09:00:00"), now))
        assertNull(parseLinkedFlight(raw.replace("28T09:00:30","29T09:00:30"), now))
        assertEquals(0, parseFriendsFlights(Json.parseToJsonElement("[$raw]"), now - 31.seconds).size)
        assertEquals(0, parseFriendsFlights(Json.parseToJsonElement("[$raw]".replace("expires_at","missing")), now).size)
    }
}
