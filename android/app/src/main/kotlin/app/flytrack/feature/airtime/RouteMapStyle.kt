package app.flytrack.feature.airtime

import app.flytrack.core.estimate.GeoPoint
import app.flytrack.feature.map.FlightMapStyle
import app.flytrack.feature.map.MapPalette
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.addJsonArray
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject

/** One dot of the route map: an airport and how often it was visited. */
data class RouteAirport(val iata: String, val point: GeoPoint, val count: Int)

/** Bounding box of the dots, in degrees. */
data class RouteBounds(val south: Double, val west: Double, val north: Double, val east: Double)

/**
 * The offline MapLibre style of the Route map (docs/AIR_TIME_SPEC.md 4.2), built like [FlightMapStyle]: an
 * ocean background, the graticule, land from the bundled asset, and two GeoJSON sources the screen fills,
 * one line per route and one dot per airport. No tiles, no glyphs, no sprite: nothing is fetched.
 */
object RouteMapStyle {
    const val SOURCE_LAND = "land"
    const val SOURCE_GRATICULE = "graticule"
    const val SOURCE_ROUTES = "routes"
    const val SOURCE_AIRPORTS = "route-airports"

    const val LAYER_OCEAN = "ocean"
    const val LAYER_GRATICULE = "graticule"
    const val LAYER_LAND = "land"
    const val LAYER_LAND_OUTLINE = "land-outline"
    const val LAYER_ROUTES = "routes"
    const val LAYER_AIRPORTS = "route-airports"

    /** How many flights a route has, both directions. */
    const val PROP_N = "n"

    /** How often an airport was visited. */
    const val PROP_COUNT = "count"

    /** Airports with this many visits or more get the larger dot. */
    const val BUSY_AIRPORT_VISITS = 10

    fun styleJson(palette: MapPalette): String = style(palette).toString()

    fun style(palette: MapPalette): JsonObject = buildJsonObject {
        put("version", 8)
        put("name", "FlightNudge route map")
        putJsonObject("sources") {
            put(SOURCE_LAND, geoJsonSource(JsonPrimitive(FlightMapStyle.LAND_DATA_URL)))
            put(SOURCE_GRATICULE, geoJsonSource(FlightMapStyle.graticule()))
            put(SOURCE_ROUTES, geoJsonSource(collection(emptyList())))
            put(SOURCE_AIRPORTS, geoJsonSource(collection(emptyList())))
        }
        putJsonArray("layers") {
            add(buildJsonObject {
                put("id", LAYER_OCEAN)
                put("type", "background")
                putJsonObject("paint") { put("background-color", palette.ocean) }
            })
            add(lineLayer(LAYER_GRATICULE, SOURCE_GRATICULE) {
                put("line-color", palette.graticule)
                put("line-width", 0.65)
            })
            add(buildJsonObject {
                put("id", LAYER_LAND)
                put("type", "fill")
                put("source", SOURCE_LAND)
                putJsonObject("paint") {
                    put("fill-color", palette.land)
                    put("fill-antialias", true)
                }
            })
            add(lineLayer(LAYER_LAND_OUTLINE, SOURCE_LAND) {
                put("line-color", palette.landOutline)
                put("line-width", 0.5)
            })
            add(lineLayer(LAYER_ROUTES, SOURCE_ROUTES) {
                put("line-color", palette.route)
                put("line-width", 1.5)
                // 0.45 + 0.55 × min(n, 5) / 5: routes flown more often are drawn stronger.
                putJsonArray("line-opacity") {
                    add("interpolate")
                    addJsonArray { add("linear") }
                    addJsonArray {
                        add("get")
                        add(PROP_N)
                    }
                    add(0)
                    add(ROUTE_MIN_OPACITY)
                    add(ROUTE_FULL_AT)
                    add(1.0)
                }
            })
            add(buildJsonObject {
                put("id", LAYER_AIRPORTS)
                put("type", "circle")
                put("source", SOURCE_AIRPORTS)
                putJsonObject("paint") {
                    // 6dp dots, 8dp for the busiest airports (radius including the ring).
                    putJsonArray("circle-radius") {
                        add("case")
                        addJsonArray {
                            add(">=")
                            addJsonArray {
                                add("get")
                                add(PROP_COUNT)
                            }
                            add(BUSY_AIRPORT_VISITS)
                        }
                        add(3.0)
                        add(2.0)
                    }
                    put("circle-color", palette.airportFill)
                    put("circle-stroke-color", palette.airportRing)
                    put("circle-stroke-width", 1.0)
                }
            })
        }
    }

    /** Opacity of a route flown [n] times. */
    fun routeOpacity(n: Int): Double = ROUTE_MIN_OPACITY + (1.0 - ROUTE_MIN_OPACITY) * minOf(n.coerceAtLeast(0), ROUTE_FULL_AT) / ROUTE_FULL_AT

    /** One LineString per route (two when it crosses the antimeridian), each carrying [PROP_N]. */
    fun routesGeoJson(routes: List<FlownRoute>): String = collection(
        routes.flatMap { route ->
            routeArc(route.depPoint, route.arrPoint).filter { it.size >= 2 }.map { line ->
                feature(
                    buildJsonObject {
                        put("type", "LineString")
                        putJsonArray("coordinates") { line.forEach { add(position(it)) } }
                    },
                ) { put(PROP_N, route.n) }
            }
        },
    ).toString()

    /** One Point per airport, carrying [PROP_COUNT]. */
    fun airportsGeoJson(airports: List<RouteAirport>): String = collection(
        airports.map { airport ->
            feature(
                buildJsonObject {
                    put("type", "Point")
                    put("coordinates", position(airport.point))
                },
            ) { put(PROP_COUNT, airport.count) }
        },
    ).toString()

    /**
     * The airports of [routes], each once, with their visit count from [visits] (the server's airport list;
     * an airport missing there counts the routes it is on).
     */
    fun airports(routes: List<FlownRoute>, visits: Map<String, Int>): List<RouteAirport> {
        val points = LinkedHashMap<String, GeoPoint>()
        val onRoutes = HashMap<String, Int>()
        for (route in routes) {
            points.putIfAbsent(route.dep, route.depPoint)
            points.putIfAbsent(route.arr, route.arrPoint)
            onRoutes[route.dep] = (onRoutes[route.dep] ?: 0) + route.n
            onRoutes[route.arr] = (onRoutes[route.arr] ?: 0) + route.n
        }
        return points.map { (iata, point) -> RouteAirport(iata, point, visits[iata] ?: onRoutes[iata] ?: 1) }
    }

    /** The box around every dot; null with fewer than two dots (the whole world is shown instead). */
    fun bounds(airports: List<RouteAirport>): RouteBounds? {
        if (airports.size < 2) return null
        return RouteBounds(
            south = airports.minOf { it.point.lat },
            west = airports.minOf { it.point.lon },
            north = airports.maxOf { it.point.lat },
            east = airports.maxOf { it.point.lon },
        )
    }

    private const val ROUTE_MIN_OPACITY = 0.45
    private const val ROUTE_FULL_AT = 5

    private fun geoJsonSource(data: JsonElement) = buildJsonObject {
        put("type", "geojson")
        put("data", data)
    }

    private fun lineLayer(id: String, source: String, paint: JsonObjectBuilder.() -> Unit) = buildJsonObject {
        put("id", id)
        put("type", "line")
        put("source", source)
        putJsonObject("layout") {
            put("line-cap", "round")
            put("line-join", "round")
        }
        putJsonObject("paint", paint)
    }

    private fun collection(features: List<JsonObject>) = buildJsonObject {
        put("type", "FeatureCollection")
        put("features", JsonArray(features))
    }

    private fun feature(geometry: JsonObject, properties: JsonObjectBuilder.() -> Unit) = buildJsonObject {
        put("type", "Feature")
        putJsonObject("properties", properties)
        put("geometry", geometry)
    }

    /** GeoJSON order is [lon, lat]. */
    private fun position(p: GeoPoint) = buildJsonArray {
        add(p.lon)
        add(p.lat)
    }
}
