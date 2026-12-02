package app.flytrack.feature.airtime

import app.flytrack.core.estimate.GeoPoint
import app.flytrack.feature.map.MapPalette
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

/** The Route map's offline style (docs/AIR_TIME_SPEC.md 4.2 and 11.2, W6). */
class RouteMapStyleTest {
    private val style = Json.parseToJsonElement(RouteMapStyle.styleJson(MapPalette.Light)).jsonObject
    private val layers = style.getValue("layers").jsonArray.map { it.jsonObject }

    private fun layer(id: String, of: List<JsonObject> = layers): JsonObject = of.first { it.getValue("id").jsonPrimitive.content == id }
    private fun JsonObject.paint(key: String) = getValue("paint").jsonObject.getValue(key).jsonPrimitive.content

    private val blrDel = FlownRoute("BLR", "DEL", 13.1979, 77.7063, 28.5665, 77.1031, 11)
    private val delSfo = FlownRoute("DEL", "SFO", 28.5665, 77.1031, 37.6188, -122.375, 4)
    private val laxNrt = FlownRoute("LAX", "NRT", 33.9425, -118.4081, 35.7647, 140.3864, 1)

    @Test
    fun `W6 layers are drawn ocean, graticule, land, land outline, routes, airports`() {
        assertEquals(8, style.getValue("version").jsonPrimitive.int)
        assertEquals(
            listOf("ocean", "graticule", "land", "land-outline", "routes", "route-airports"),
            layers.map { it.getValue("id").jsonPrimitive.content },
        )
        val sources = style.getValue("sources").jsonObject.keys
        assertEquals(setOf("land", "graticule", "routes", "route-airports"), sources)
        layers.mapNotNull { it["source"]?.jsonPrimitive?.content }.forEach { assertTrue(it, it in sources) }
    }

    @Test
    fun `W6 the style never reaches the network`() {
        listOf(MapPalette.Light, MapPalette.Dark).forEach { palette ->
            val text = RouteMapStyle.styleJson(palette)
            assertFalse(text.contains("http://"))
            assertFalse(text.contains("https://"))
        }
        assertFalse(style.containsKey("glyphs"))
        assertFalse(style.containsKey("sprite"))
        val sources = style.getValue("sources").jsonObject
        assertTrue(sources.values.all { it.jsonObject.getValue("type").jsonPrimitive.content == "geojson" })
        assertEquals("asset://map/land-110m.geojson", sources.getValue("land").jsonObject.getValue("data").jsonPrimitive.content)
        assertTrue("the bundled land file exists", File("src/main/assets/map/land-110m.geojson").isFile)
    }

    @Test
    fun `W6 colours follow the theme's map palette`() {
        assertEquals("#E9EBEF", layer("ocean").paint("background-color"))
        assertEquals("#C9CED6", layer("land").paint("fill-color"))
        assertEquals("#1C2433", layer("routes").paint("line-color"))
        assertEquals("#FFFFFF", layer("route-airports").paint("circle-color"))
        assertEquals("#8E96A3", layer("route-airports").paint("circle-stroke-color"))

        val dark = Json.parseToJsonElement(RouteMapStyle.styleJson(MapPalette.Dark)).jsonObject.getValue("layers").jsonArray.map { it.jsonObject }
        assertEquals("#141821", layer("ocean", dark).paint("background-color"))
        assertEquals("#2A303C", layer("land", dark).paint("fill-color"))
        assertEquals("#E6E8EC", layer("routes", dark).paint("line-color"))
        assertEquals("#0E1117", layer("route-airports", dark).paint("circle-color"))
        assertEquals("#B4BAC4", layer("route-airports", dark).paint("circle-stroke-color"))
    }

    @Test
    fun `routes are thin lines that get stronger with the number of flights`() {
        val paint = layer("routes").getValue("paint").jsonObject
        assertEquals(1.5, paint.getValue("line-width").jsonPrimitive.double, 0.0)
        val opacity = paint.getValue("line-opacity").jsonArray
        assertEquals("interpolate", opacity[0].jsonPrimitive.content)
        assertEquals(listOf("get", "n"), opacity[2].jsonArray.map { it.jsonPrimitive.content })
        assertEquals(listOf(0.0, 0.45, 5.0, 1.0), opacity.drop(3).map { it.jsonPrimitive.double })
        assertEquals(0.56, RouteMapStyle.routeOpacity(1), 1e-9)
        assertEquals(1.0, RouteMapStyle.routeOpacity(5), 1e-9)
        assertEquals(1.0, RouteMapStyle.routeOpacity(40), 1e-9)
    }

    @Test
    fun `each route is one line with its count, two where it crosses the antimeridian`() {
        val features = Json.parseToJsonElement(RouteMapStyle.routesGeoJson(listOf(blrDel, laxNrt))).jsonObject
            .getValue("features").jsonArray.map { it.jsonObject }
        assertEquals(3, features.size)
        assertEquals(listOf(11, 1, 1), features.map { it.getValue("properties").jsonObject.getValue("n").jsonPrimitive.int })
        features.forEach { feature ->
            val geometry = feature.getValue("geometry").jsonObject
            assertEquals("LineString", geometry.getValue("type").jsonPrimitive.content)
            val lons = geometry.getValue("coordinates").jsonArray.map { it.jsonArray[0].jsonPrimitive.double }
            lons.zipWithNext().forEach { (a, b) -> assertTrue(abs(a - b) <= 180) }
        }
        val first = features.first().getValue("geometry").jsonObject.getValue("coordinates").jsonArray
        assertEquals(49, first.size)
        // GeoJSON order is longitude, latitude.
        assertEquals(listOf(77.7063, 13.1979), first.first().jsonArray.map { it.jsonPrimitive.double })
        assertEquals(0, Json.parseToJsonElement(RouteMapStyle.routesGeoJson(emptyList())).jsonObject.getValue("features").jsonArray.size)
    }

    @Test
    fun `each airport is one dot with its visit count`() {
        val airports = RouteMapStyle.airports(listOf(blrDel, delSfo), mapOf("BLR" to 31, "DEL" to 18))
        assertEquals(listOf("BLR", "DEL", "SFO"), airports.map { it.iata })
        assertEquals(listOf(31, 18, 4), airports.map { it.count })
        assertEquals(GeoPoint(28.5665, 77.1031), airports[1].point)

        val features = Json.parseToJsonElement(RouteMapStyle.airportsGeoJson(airports)).jsonObject.getValue("features").jsonArray.map { it.jsonObject }
        assertEquals(3, features.size)
        assertEquals("Point", features.first().getValue("geometry").jsonObject.getValue("type").jsonPrimitive.content)
        assertEquals(31, features.first().getValue("properties").jsonObject.getValue("count").jsonPrimitive.int)

        // Busy airports (10 visits or more) get the larger dot.
        val radius = layer("route-airports").getValue("paint").jsonObject.getValue("circle-radius").jsonArray
        assertEquals("case", radius[0].jsonPrimitive.content)
        assertEquals(10, radius[1].jsonArray[2].jsonPrimitive.int)
    }

    @Test
    fun `the camera fits the dots, or the whole world with fewer than two`() {
        assertNull(RouteMapStyle.bounds(emptyList()))
        assertNull(RouteMapStyle.bounds(listOf(RouteAirport("DEL", GeoPoint(28.5665, 77.1031), 1))))
        assertEquals(
            RouteBounds(south = 13.1979, west = -122.375, north = 37.6188, east = 77.7063),
            RouteMapStyle.bounds(RouteMapStyle.airports(listOf(blrDel, delSfo), emptyMap())),
        )
    }

    @Test
    fun `the share image reads the bundled land outline`() {
        val rings = parseLandRings(File("src/main/assets/map/land-110m.geojson").readText())
        assertTrue("land rings: ${rings.size}", rings.size > 50)
        assertTrue(rings.all { ring -> ring.size >= 3 && ring.all { abs(it.lat) <= 90 && abs(it.lon) <= 180 } })
        assertTrue(parseLandRings("""{"type":"Point","coordinates":[1,2]}""").isEmpty())
        assertEquals(1, parseLandRings("""{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]}""").size)
    }
}
