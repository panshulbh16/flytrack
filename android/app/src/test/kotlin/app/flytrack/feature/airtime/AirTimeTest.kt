package app.flytrack.feature.airtime

import app.flytrack.core.estimate.GeoPoint
import app.flytrack.feature.airtime.AirTimeFixtures.json
import app.flytrack.feature.airtime.AirTimeFixtures.with
import app.flytrack.feature.airtime.AirTimeFixtures.without
import app.flytrack.feature.passport.CountedAircraft
import app.flytrack.feature.passport.PassportScope
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale
import kotlin.math.abs

/** Pure Air Time logic: the cases of docs/AIR_TIME_SPEC.md 11.2, each marked with its id. */
class AirTimeTest {

    // ---- parsers ---------------------------------------------------------------------------------------

    @Test
    fun `P1 the example answer parses with every new field`() {
        val a = parseAirTime(AirTimeFixtures.airTime, fallbackYear = 2020)
        assertEquals(11, a.longHaul)
        assertEquals(4.9, a.earthLaps, 1e-9)
        assertEquals(CountedAircraft("A321neo", 16), a.aircraftTop)
        assertEquals(29, a.delayed.count)
        assertEquals(49, a.delayed.known)
        assertEquals(59, a.delayed.pct)
        assertEquals(725, a.delayed.totalMin)
        assertEquals(
            WorstArrivalDelay("9a1e77b0-0000-4000-8000-000000000003", "AI", "174", "SFO", "DEL", "2024-02-23", 72),
            a.delayed.worst,
        )
        assertEquals(25, a.avgDelayMin)
        assertEquals(listOf("6E", "AI", "EK"), a.airlineDelay.map { it.carrier })
        assertEquals(AirlineDelay("6E", "IndiGo", 310, 14, 24), a.airlineDelay.first())
        assertEquals(2, a.routes.size)
        assertEquals(FlownRoute("BLR", "DEL", 13.1979, 77.7063, 28.5665, 77.1031, 11), a.routes.first())
        assertEquals(24, a.routesTotal)
        assertEquals(listOf(2026, 2025, 2024, 2023), a.years)
        assertEquals(emptyList<Int>(), a.lockedYears)
        assertEquals("2025-03-14", a.memberSince)
        assertEquals(3, a.routeAirportCount)

        // Every old field parses as before.
        val core = a.core
        assertEquals(PassportScope.ALL, core.scope)
        assertEquals(2026, core.year)
        assertFalse(core.proLimited)
        assertEquals(53, core.flights)
        assertEquals(196_901, core.distanceKm)
        assertEquals(16_740, core.airborneMinutes)
        assertEquals(18_010, core.blockMinutes)
        assertEquals(49, core.sources.tracked)
        assertEquals(4, core.sources.calendar)
        assertEquals(listOf("BLR", "DEL"), core.airports.map { it.iata })
        assertEquals(6, core.countries.size)
        assertEquals("IndiGo", core.airlines.first().name)
        assertEquals("5f0c2a9e-0000-4000-8000-000000000001", core.longest?.flightId)
        assertEquals(6, core.topRoute?.count)
        assertEquals(610, core.delay.totalMin)
        assertEquals(61, core.delay.onTimePct)
        assertEquals(64, core.delay.worst?.depDelayMin)
        assertEquals(17_820, core.co2Kg)
        assertEquals("2023-12-23", core.firstFlightDate)
    }

    @Test
    fun `P2 an old server without the new fields gets the defaults`() {
        val a = parseAirTime(AirTimeFixtures.airTime.without(*AirTimeFixtures.NEW_FIELDS), fallbackYear = 2020)
        assertEquals(0, a.longHaul)
        assertEquals("worked out on the phone", 4.9, a.earthLaps, 1e-9)
        assertEquals(CountedAircraft("A321neo", 16), a.aircraftTop)
        assertEquals(ArrivalDelays(0, 0, null, 0, null), a.delayed)
        assertNull(a.avgDelayMin)
        assertTrue(a.airlineDelay.isEmpty())
        assertTrue(a.routes.isEmpty())
        assertEquals(0, a.routesTotal)
        assertEquals(listOf(2026), a.years)
        assertTrue(a.lockedYears.isEmpty())
        assertNull(a.memberSince)
        assertEquals(53, a.core.flights)
    }

    @Test
    fun `P2b a free user's old year parses as empty and limited`() {
        val a = parseAirTime(
            AirTimeFixtures.airTime.with(
                "scope" to JsonPrimitive("year"), "year" to JsonPrimitive(2024), "pro_limited" to JsonPrimitive(true),
                "flights" to JsonPrimitive(0), "routes" to json("[]"), "aircraft_top" to json("null"),
                "delayed" to json("""{"count":0,"known":0,"pct":null,"total_min":0,"worst":null}"""),
                "avg_delay_min" to json("null"), "locked_years" to json("[2025,2024,2023]"), "earth_laps" to json("0.0"),
            ),
            fallbackYear = 2026,
        )
        assertTrue(a.isEmpty)
        assertTrue(a.core.proLimited)
        assertEquals(PassportScope.YEAR, a.scope)
        assertNull("an explicit null is not replaced by the first plane", a.aircraftTop)
        assertEquals(ArrivalDelays.None, a.delayed)
        assertEquals(0.0, a.earthLaps, 0.0)
        assertEquals(listOf(2025, 2024, 2023), a.lockedYears)
        assertEquals(listOf(2026, 2025, 2024, 2023), a.years)
    }

    @Test
    fun `P3 routes with a missing or non-numeric coordinate are dropped`() {
        val routes = json(
            """[
              {"dep":"BLR","arr":"DEL","dep_lat":13.1979,"dep_lon":77.7063,"arr_lat":null,"arr_lon":77.1031,"n":11},
              {"dep":"DEL","arr":"SFO","dep_lat":"28.5665","dep_lon":77.1031,"arr_lat":37.6188,"arr_lon":-122.375,"n":4},
              {"dep":"BOM","arr":"DEL","dep_lat":19.0887,"dep_lon":72.8679,"arr_lat":28.5665,"arr_lon":77.1031,"n":3},
              {"dep":"BOM","dep_lat":19.0887,"dep_lon":72.8679,"arr_lat":28.5665,"arr_lon":77.1031,"n":3},
              "nonsense"
            ]""",
        )
        val a = parseAirTime(AirTimeFixtures.airTime.with("routes" to routes), 2026)
        assertEquals(listOf("BOM" to "DEL"), a.routes.map { it.dep to it.arr })
        assertEquals("the server's total stays", 24, a.routesTotal)
    }

    // ---- formatters ------------------------------------------------------------------------------------

    @Test
    fun `F1 to F4 time in the air`() {
        assertEquals("11d 15h", airTimeText(16_740)) // F1
        assertEquals("21h 24m", airTimeText(1_284)) // F2
        assertEquals("45m", airTimeText(45)) // F3
        assertEquals("0m", airTimeText(0))
        assertEquals("59m", airTimeText(59))
        assertEquals("1h 0m", airTimeText(60)) // F4
        assertEquals("1d 0h", airTimeText(1_440))
        assertEquals("23h 59m", airTimeText(1_439))
        assertEquals(AirTimeParts(11, 15, 0), airTimeParts(16_740))
        assertEquals(AirTimeParts(0, 21, 24), airTimeParts(1_284))
        assertEquals("0m", airTimeText(-5))
    }

    @Test
    fun `F5 and F6 time lost`() {
        assertEquals("52 min", lostTimeText(52)) // F5
        assertEquals("59 min", lostTimeText(59))
        assertEquals("1 h", lostTimeText(60)) // F6
        assertEquals("1 h", lostTimeText(89))
        assertEquals("2 h", lostTimeText(90))
        assertEquals("12 h", lostTimeText(725))
        assertEquals(LostTimeParts(12, LostTimeUnit.HOURS), lostTimeParts(725))
        assertEquals(LostTimeParts(52, LostTimeUnit.MINUTES), lostTimeParts(52))
    }

    @Test
    fun `F7 durations`() {
        assertEquals("1 h 12 min", durationText(72))
        assertEquals("2 h", durationText(120))
        assertEquals("29 min", durationText(29))
        assertEquals("0 min", durationText(0))
    }

    @Test
    fun `F8 share of the time in the air`() {
        assertEquals(4, lostSharePercent(725, 16_740))
        assertEquals("shown as less than 1%", 0, lostSharePercent(10, 16_740))
        assertTrue(lostShare(10, 16_740) > 0)
        assertEquals(0, lostSharePercent(100, 0))
        assertEquals(0.0, lostShare(100, 0), 0.0)
        assertEquals(100, lostSharePercent(500, 400))
        assertEquals(1.0, lostShare(500, 400), 0.0)
    }

    @Test
    fun `F9 earth laps`() {
        assertEquals("4.9", earthLapsText(4.9, Locale.ENGLISH))
        assertEquals("the locale's separator", "4,9", earthLapsText(4.9, Locale.GERMANY))
        assertEquals("ASCII digits in every locale", "4.9".length, earthLapsText(4.9, Locale.forLanguageTag("ar-EG")).length)
        assertTrue(earthLapsText(4.9, Locale.forLanguageTag("ar-EG")).all { it.code < 0x80 || !it.isDigit() })
        assertFalse("hidden below a tenth of a lap", showsEarthLaps(0.04))
        assertTrue(showsEarthLaps(0.1))
        assertEquals(4.9, localEarthLaps(196_901), 1e-9)
        assertEquals(1.0, localEarthLaps(40_075), 1e-9)
    }

    @Test
    fun `F10 bar fractions`() {
        assertEquals(1.0, barFraction(310, 310), 0.0)
        assertEquals(0.5968, barFraction(185, 310), 0.0001)
        assertEquals(0.0, barFraction(5, 0), 0.0)
        assertEquals(1.0, barFraction(500, 310), 0.0)
    }

    @Test
    fun `F11 flag emoji`() {
        assertEquals("🇮🇳", flagEmoji("IN"))
        assertEquals(listOf(0x1F1EE, 0x1F1F3), flagEmoji("IN")!!.codePoints().toArray().toList())
        assertEquals("🇺🇸", flagEmoji("us"))
        assertNull(flagEmoji("U1"))
        assertNull(flagEmoji("IND"))
        assertNull(flagEmoji(""))
        assertNull(flagEmoji(null))
    }

    @Test
    fun `F12 equirectangular projection`() {
        fun check(lat: Double, lon: Double, w: Double, h: Double, x: Double, y: Double) {
            val (px, py) = projectEquirect(lat, lon, w, h)
            assertEquals(x, px, 0.001)
            assertEquals(y, py, 0.001)
        }
        check(0.0, 0.0, 360.0, 180.0, 180.0, 90.0)
        check(90.0, -180.0, 360.0, 180.0, 0.0, 0.0)
        check(-90.0, 180.0, 360.0, 180.0, 360.0, 180.0)
        check(28.5665, 77.1031, 1080.0, 540.0, 771.309, 184.301)
    }

    @Test
    fun `dates and names for the screen`() {
        assertEquals("March 2025", memberSinceText("2025-03-14", Locale.ENGLISH))
        assertNull(memberSinceText(null, Locale.ENGLISH))
        assertNull(memberSinceText("soon", Locale.ENGLISH))
        assertEquals("29 Nov 2026", mediumDateText("2026-11-29", Locale.UK))
        assertEquals("29 November 2026", longDateText("2026-11-29", Locale.UK))
        assertEquals("not a date", mediumDateText("not a date", Locale.UK))
        assertEquals("India", countryName("IN", Locale.ENGLISH))
        assertEquals("??", countryName("??", Locale.ENGLISH))
    }

    // ---- chips -----------------------------------------------------------------------------------------

    @Test
    fun `C1 chips for a Pro account`() {
        assertEquals(
            listOf(AirTimeChip(ChipKind.ALL)) + listOf(2026, 2025, 2024, 2023).map { AirTimeChip(ChipKind.YEAR, it) },
            airTimeChips(listOf(2026, 2025, 2024, 2023), emptyList(), isPro = true),
        )
    }

    @Test
    fun `C2 chips for a free account lock the older years`() {
        assertEquals(
            listOf(
                AirTimeChip(ChipKind.LAST12),
                AirTimeChip(ChipKind.YEAR, 2026),
                AirTimeChip(ChipKind.YEAR, 2025, locked = true),
                AirTimeChip(ChipKind.YEAR, 2024, locked = true),
            ),
            airTimeChips(listOf(2026, 2025, 2024), listOf(2025, 2024), isPro = false),
        )
    }

    @Test
    fun `C3 no years and duplicate years`() {
        assertEquals(listOf(AirTimeChip(ChipKind.LAST12)), airTimeChips(emptyList(), emptyList(), isPro = false))
        assertEquals(listOf(AirTimeChip(ChipKind.ALL), AirTimeChip(ChipKind.YEAR, 2026)), airTimeChips(listOf(2026, 2026), emptyList(), isPro = true))
        assertEquals("newest first", listOf(null, 2026, 2024), airTimeChips(listOf(2024, 2026), emptyList(), true).map { it.year })
    }

    @Test
    fun `C7 a year that is gone falls back to the overview`() {
        assertNull(resolveSelectedYear(2023, listOf(2026, 2025)))
        assertEquals(2025, resolveSelectedYear(2025, listOf(2026, 2025)))
        assertNull(resolveSelectedYear(null, listOf(2026, 2025)))
    }

    // ---- route arcs ------------------------------------------------------------------------------------

    @Test
    fun `C8 a short route is one line of 49 points`() {
        val blr = GeoPoint(13.1979, 77.7063)
        val del = GeoPoint(28.5665, 77.1031)
        val arcs = routeArcs(listOf(FlownRoute("BLR", "DEL", blr.lat, blr.lon, del.lat, del.lon, 11)))
        assertEquals(1, arcs.size)
        assertEquals(49, arcs.single().size)
        assertEquals(blr, arcs.single().first())
        assertEquals(del, arcs.single().last())
    }

    @Test
    fun `C9 a route across the antimeridian is split in two`() {
        val arcs = routeArcs(listOf(FlownRoute("LAX", "NRT", 35.7647, 140.3864, 33.9425, -118.4081, 2)))
        assertEquals(2, arcs.size)
        assertEquals(49, arcs.sumOf { it.size })
        arcs.forEach { line ->
            line.zipWithNext().forEach { (a, b) -> assertTrue("$a to $b", abs(a.lon - b.lon) <= 180) }
        }
        assertTrue("the first part runs east of Japan", arcs.first().all { it.lon > 0 })
        assertTrue(arcs.last().all { it.lon < 0 })
    }
}
