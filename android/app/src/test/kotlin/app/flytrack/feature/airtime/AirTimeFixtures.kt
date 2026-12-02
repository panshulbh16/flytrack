package app.flytrack.feature.airtime

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

/** The spec's example answers (docs/AIR_TIME_SPEC.md 8.6), in src/test/resources/airtime. */
object AirTimeFixtures {
    fun read(name: String): JsonObject {
        val text = checkNotNull(AirTimeFixtures::class.java.classLoader?.getResourceAsStream("airtime/$name")) { "missing fixture $name" }
            .bufferedReader().use { it.readText() }
        return Json.parseToJsonElement(text).jsonObject
    }

    val airTime: JsonObject get() = read("air_time.json")
    val pastFlights: JsonObject get() = read("past_flights.json")

    fun JsonObject.with(vararg pairs: Pair<String, JsonElement>): JsonObject = JsonObject(this + pairs)
    fun JsonObject.without(vararg keys: String): JsonObject = JsonObject(this - keys.toSet())

    fun json(text: String): JsonElement = Json.parseToJsonElement(text)

    /** Every field migration 42 added to `my_passport`. */
    val NEW_FIELDS = arrayOf(
        "long_haul", "earth_laps", "aircraft_top", "delayed", "avg_delay_min", "airline_delay",
        "routes", "routes_total", "years", "locked_years", "member_since",
    )
}
