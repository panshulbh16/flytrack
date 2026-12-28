package app.flytrack.feature.airtime

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.widget.Toast
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import app.flytrack.R
import app.flytrack.core.estimate.GeoPoint
import app.flytrack.feature.passport.PassportScope
import app.flytrack.feature.passport.shareCardImage
import app.flytrack.feature.passport.writeSharePng
import app.flytrack.feature.share.ShareTarget
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import java.text.NumberFormat

// The three share images (docs/AIR_TIME_SPEC.md 2.9, 4.5 and 5.4). Each is drawn straight onto a
// 1080 × 1350 bitmap, off screen, in one fixed dark palette, so a shared image looks the same in both themes
// and at every text size. Every image is a stub card: a top part, a perforation and a bottom part.

enum class ShareCardKind { SUMMARY, ROUTE_MAP, DELAY_REPORT }

/** The fixed palette of the share images (spec 4.5), as ARGB. */
object SharePalette {
    const val BACKGROUND = 0xFF0E1117.toInt()
    const val CARD = 0xFF171B23.toInt()
    const val SUNKEN = 0xFF141821.toInt()
    const val LAND = 0xFF2A303C.toInt()
    const val HAIRLINE = 0xFF2A303C.toInt()
    const val TEXT = 0xFFF2EEE6.toInt()
    const val SECONDARY = 0xFFA7ADB8.toInt()
    const val LINE = 0xFFB4BAC4.toInt()
    const val DELAYED = 0xFFD9A65E.toInt()
}

const val SHARE_CARD_WIDTH = 1080
const val SHARE_CARD_HEIGHT = 1350

/** One field of a share image's grid. */
data class ShareField(val label: String, val value: String, val sub: String? = null)

/** One airline row of the delay report image. [fraction] is the bar's share of the longest bar. */
data class ShareAirline(val code: String, val name: String, val duration: String, val fraction: Double)

/** Every text and number an image shows, already formatted. Built from resources by [shareCardContent]. */
data class ShareCardContent(
    val kind: ShareCardKind,
    val wordmark: String,
    /** "All time", "Last 12 months", "2026", or "Delay report · 2026". */
    val scope: String,
    val footer: String,
    val fields: List<ShareField> = emptyList(),
    /** Summary: "11d 15h" and "in the air". Delay report: "59%" and "of my flights arrived late". */
    val hero: String = "",
    val heroCaption: String = "",
    /** Delay report: "12 h lost to delays". */
    val accentLine: String? = null,
    /** Route map: "Flying with FlightNudge since March 2025". Delay report: "Longest delay: 1 h 12 min · AI 174". */
    val note: String? = null,
    val routes: List<FlownRoute> = emptyList(),
    val flags: List<String> = emptyList(),
    val airlines: List<ShareAirline> = emptyList(),
    /** What goes with the image as text. */
    val shareText: String,
    val fileName: String,
    val reviewFormat: ReviewFormat? = null,
    val highlights: List<ShareField> = emptyList(),
)

/** Builds what the image of [kind] shows for [airTime], with every text read from the resources. */
fun shareCardContent(context: Context, kind: ShareCardKind, airTime: AirTime): ShareCardContent {
    val res = context.resources
    val numbers = NumberFormat.getIntegerInstance()
    val core = airTime.core
    val words = object : AirTimeWords {
        override fun daysHours(days: Int, hours: Int) = res.getString(R.string.airtime_time_dh, days, hours)
        override fun hoursMinutes(hours: Int, minutes: Int) = res.getString(R.string.airtime_time_hm, hours, minutes)
        override fun minutesOnly(minutes: Int) = res.getString(R.string.airtime_time_m, minutes)
        override fun unitHours(hours: Int) = res.getString(R.string.airtime_unit_h, hours)
        override fun unitMinutes(minutes: Int) = res.getString(R.string.airtime_unit_min, minutes)
        override fun hoursAndMinutes(hours: Int, minutes: Int) = res.getString(R.string.airtime_duration_h_min, hours, minutes)
    }
    val scope = when (core.scope) {
        PassportScope.ALL -> res.getString(R.string.passport_tab_overview_all)
        PassportScope.LAST_12_MONTHS -> res.getString(R.string.passport_tab_overview_last12)
        PassportScope.YEAR -> core.year.toString()
    }
    val time = airTimeText(core.airborneMinutes, words)
    val flights = ShareField(
        res.getString(R.string.passport_tile_flights),
        numbers.format(core.flights),
        if (airTime.longHaul > 0) res.getQuantityString(R.plurals.airtime_long_haul, airTime.longHaul, airTime.longHaul) else null,
    )
    val distance = ShareField(
        res.getString(R.string.airtime_field_distance),
        res.getString(R.string.airtime_distance_km, numbers.format(core.distanceKm)),
        if (showsEarthLaps(airTime.earthLaps)) res.getString(R.string.airtime_earth_laps, earthLapsText(airTime.earthLaps)) else null,
    )
    val airports = ShareField(res.getString(R.string.passport_tile_airports), numbers.format(core.airports.size))
    val airlines = ShareField(res.getString(R.string.passport_tile_airlines), numbers.format(core.airlines.size))
    val countries = ShareField(res.getString(R.string.passport_tile_countries), numbers.format(core.countries.size))
    val summaryText = res.getString(R.string.airtime_share_text, numbers.format(core.flights), numbers.format(core.distanceKm))
    val wordmark = res.getString(R.string.app_name)
    val footer = res.getString(R.string.passport_card_footer)
    val slug = when (core.scope) {
        PassportScope.ALL -> "all-time"
        PassportScope.LAST_12_MONTHS -> "last-12-months"
        PassportScope.YEAR -> core.year.toString()
    }
    return when (kind) {
        ShareCardKind.SUMMARY -> ShareCardContent(
            kind = kind, wordmark = wordmark, scope = scope, footer = footer,
            fields = listOf(flights, distance, airports, airlines, countries),
            hero = time, heroCaption = res.getString(R.string.airtime_card_in_the_air),
            shareText = summaryText, fileName = "flightnudge-air-time-$slug.png",
        )
        ShareCardKind.ROUTE_MAP -> ShareCardContent(
            kind = kind, wordmark = wordmark, scope = scope, footer = footer,
            fields = listOf(flights.copy(sub = null), distance.copy(sub = null), ShareField(res.getString(R.string.airtime_time_label), time), airports, airlines, countries),
            note = memberSinceText(airTime.memberSince)?.let { res.getString(R.string.routemap_since, it) },
            routes = airTime.routes,
            flags = core.countries.mapNotNull(::flagEmoji).take(SHARE_MAX_FLAGS),
            shareText = summaryText, fileName = "flightnudge-route-map-$slug.png",
        )
        ShareCardKind.DELAY_REPORT -> {
            val delayed = airTime.delayed
            val pct = delayed.pct ?: 0
            val lost = lostTimeText(delayed.totalMin, words)
            val max = airTime.airlineDelay.maxOfOrNull { it.totalMin } ?: 0
            ShareCardContent(
                kind = kind, wordmark = wordmark, scope = "${res.getString(R.string.delayreport_title)} · $scope", footer = footer,
                hero = res.getString(R.string.delayreport_pct, pct), heroCaption = res.getString(R.string.delayreport_card_caption),
                accentLine = res.getString(R.string.delayreport_card_lost, lost),
                note = delayed.worst?.let { worst ->
                    val flight = listOf(worst.carrier, worst.number).filter { it.isNotBlank() }.joinToString(" ").ifEmpty { "${worst.dep} → ${worst.arr}" }
                    res.getString(R.string.delayreport_card_worst, durationText(worst.arrDelayMin, words), flight)
                },
                airlines = airTime.airlineDelay.take(SHARE_MAX_AIRLINES).map {
                    ShareAirline(it.carrier, airlineDisplayName(it.name, it.carrier) ?: it.carrier, durationText(it.totalMin, words), barFraction(it.totalMin, max))
                },
                shareText = res.getString(R.string.delayreport_share_text, pct, lost), fileName = "flightnudge-delay-report-$slug.png",
            )
        }
    }
}

private const val SHARE_MAX_FLAGS = 10
private const val SHARE_MAX_AIRLINES = 3

/** Land outlines for the route map image: rings of [GeoPoint]s from the bundled Natural Earth file. */
fun parseLandRings(geoJson: String): List<List<GeoPoint>> {
    fun ring(element: Any?): List<GeoPoint>? = (element as? JsonArray)?.mapNotNull { position ->
        val pair = position as? JsonArray ?: return@mapNotNull null
        val lon = (pair.getOrNull(0) as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
        val lat = (pair.getOrNull(1) as? JsonPrimitive)?.doubleOrNull ?: return@mapNotNull null
        GeoPoint(lat, lon)
    }?.takeIf { it.size >= 3 }
    val root = Json.parseToJsonElement(geoJson) as? JsonObject ?: return emptyList()
    val geometries = when ((root["type"] as? JsonPrimitive)?.content) {
        "FeatureCollection" -> (root["features"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonObject)?.get("geometry") as? JsonObject }
        "GeometryCollection" -> (root["geometries"] as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }
        else -> listOf(root)
    }
    return geometries.flatMap { geometry ->
        val coordinates = geometry["coordinates"] as? JsonArray ?: return@flatMap emptyList()
        when ((geometry["type"] as? JsonPrimitive)?.content) {
            "Polygon" -> coordinates.mapNotNull { ring(it) }
            "MultiPolygon" -> coordinates.flatMap { polygon -> (polygon as? JsonArray).orEmpty().mapNotNull { ring(it) } }
            else -> emptyList()
        }
    }
}

/** Latitudes the route map image shows: the inhabited world without the polar caps. */
const val SHARE_MAP_NORTH = 75.0
const val SHARE_MAP_SOUTH = -58.0

/** Reuse only the totals and geometry of the canonical map, excluding membership and individual flights. */
internal fun reviewContent(
    context: Context, airTime: AirTime, year: Int, today: java.time.LocalDate, format: ReviewFormat,
): ShareCardContent? {
    if (airTime.reviewYear(year, today) != year) return null
    val base = shareCardContent(context, ShareCardKind.ROUTE_MAP, airTime)
    val core = airTime.core
    // ROUTE_MAP fields are in flight, distance, time, airport, airline and country order.
    val fields = base.fields
    fun value(index: Int, known: Boolean) = if (known) fields[index] else fields[index].copy(value = "—")
    val metrics = listOfNotNull(
        fields[0], value(2, core.airborneMinutes > 0), value(1, core.distanceKm > 0),
        value(3, core.airports.isNotEmpty()), value(5, core.countries.isNotEmpty()),
        airTime.reviewDelay?.let { ShareField(context.getString(R.string.review_delayed), it) },
    )
    val highlights = listOfNotNull(
        airTime.reviewRoute?.let { ShareField(context.getString(R.string.passport_card_top_route), it) },
        airTime.reviewAirline?.let { ShareField(context.getString(R.string.passport_card_airline), it) },
    )
    return base.copy(
        reviewFormat = format, fields = metrics, highlights = highlights, flags = emptyList(), note = null,
        heroCaption = context.getString(R.string.passport_card_caption),
        footer = context.getString(R.string.review_estimates),
        shareText = context.getString(R.string.passport_share_subject, year),
        fileName = "flightnudge-$year-${format.name.lowercase()}.png",
    )
}

/** Draws at the selected social format's native resolution. */
fun drawShareCard(content: ShareCardContent, land: List<List<GeoPoint>> = emptyList()): Bitmap {
    val bitmap = Bitmap.createBitmap(SHARE_CARD_WIDTH, content.reviewFormat?.pixelHeight ?: SHARE_CARD_HEIGHT, Bitmap.Config.ARGB_8888)
    ShareCardPainter(Canvas(bitmap), content, land).draw()
    return bitmap
}

/** All sizes are in pixels of the 1080 × 1350 image: 3 px per point of the spec's 360 × 450 layout. */
private class ShareCardPainter(private val canvas: Canvas, private val c: ShareCardContent, private val land: List<List<GeoPoint>>) {
    private val margin = 72f
    private val pad = if (c.reviewFormat == null) 60f else 0f
    private val left = margin + pad
    private val right = SHARE_CARD_WIDTH - margin - pad
    private val inner = right - left
    private val bottomEdge = SHARE_CARD_HEIGHT - margin

    private fun text(size: Float, color: Int, bold: Boolean = false, semi: Boolean = false) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textSize = size
        this.color = color
        typeface = when {
            bold -> Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            semi -> Typeface.create("sans-serif-medium", Typeface.NORMAL)
            else -> Typeface.DEFAULT
        }
        fontFeatureSettings = "tnum"
    }

    private fun fill(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.FILL
    }

    /** Draws [value] at [x], [baseline], shrinking the type until it fits [maxWidth]. */
    private fun fitted(value: String, x: Float, baseline: Float, paint: Paint, maxWidth: Float, alignRight: Boolean = false) {
        val width = paint.measureText(value)
        if (width > maxWidth && width > 0) paint.textSize *= maxWidth / width
        canvas.drawText(value, if (alignRight) x - paint.measureText(value) else x, baseline, paint)
    }

    fun draw() {
        c.reviewFormat?.let { return review(it) }
        canvas.drawColor(SharePalette.BACKGROUND)
        canvas.drawRoundRect(RectF(margin, margin, SHARE_CARD_WIDTH - margin, bottomEdge), 60f, 60f, fill(SharePalette.CARD))
        // Header: the word mark on the left, the scope line on the right.
        fitted(c.wordmark, left, 186f, text(51f, SharePalette.LINE, semi = true), inner * 0.45f)
        fitted(c.scope, right, 186f, text(39f, SharePalette.SECONDARY), inner * 0.52f, alignRight = true)
        val perforation = when (c.kind) {
            ShareCardKind.SUMMARY -> summaryTop()
            ShareCardKind.ROUTE_MAP -> routeMapTop()
            ShareCardKind.DELAY_REPORT -> delayTop()
        }
        perforation(perforation)
        when (c.kind) {
            ShareCardKind.SUMMARY -> grid(perforation + 60f, rowHeight = 190f, valueSize = 90f)
            ShareCardKind.ROUTE_MAP -> grid(perforation + 40f, rowHeight = 150f, valueSize = 72f)
            ShareCardKind.DELAY_REPORT -> delayBottom(perforation + 70f)
        }
        // Footer, with the optional line above it.
        if (c.kind != ShareCardKind.SUMMARY && c.note != null) {
            fitted(c.note, left, bottomEdge - 96f, text(36f, SharePalette.SECONDARY), inner)
        }
        fitted(c.footer, left, bottomEdge - 42f, text(36f, SharePalette.SECONDARY), inner)
    }

    /** The dashed line with a half-circle notch at each end; the notches show the image background. */
    private fun perforation(y: Float) {
        val notch = 24f
        canvas.drawCircle(margin, y, notch, fill(SharePalette.BACKGROUND))
        canvas.drawCircle(SHARE_CARD_WIDTH - margin, y, notch, fill(SharePalette.BACKGROUND))
        val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = SharePalette.HAIRLINE
            style = Paint.Style.STROKE
            strokeWidth = 3f
            pathEffect = DashPathEffect(floatArrayOf(12f, 12f), 0f)
        }
        canvas.drawLine(margin + notch + 12f, y, SHARE_CARD_WIDTH - margin - notch - 12f, y, line)
    }

    private fun summaryTop(): Float {
        fitted(c.hero, left, 450f, text(216f, SharePalette.TEXT, bold = true), inner)
        fitted(c.heroCaption, left, 520f, text(45f, SharePalette.SECONDARY), inner)
        return 590f
    }

    private fun delayTop(): Float {
        fitted(c.hero, left, 490f, text(288f, SharePalette.TEXT, bold = true), inner)
        fitted(c.heroCaption, left, 560f, text(45f, SharePalette.SECONDARY), inner)
        c.accentLine?.let { fitted(it, left, 640f, text(51f, SharePalette.DELAYED, semi = true), inner) }
        return 710f
    }

    /** Two columns of label, value and sub-line. */
    private fun grid(top: Float, rowHeight: Float, valueSize: Float) {
        val column = inner / 2f
        c.fields.forEachIndexed { index, field ->
            val x = left + (index % 2) * column
            val y = top + (index / 2) * rowHeight
            fitted(field.label, x, y + 39f, text(39f, SharePalette.SECONDARY), column - 24f)
            fitted(field.value, x, y + 39f + valueSize + 6f, text(valueSize, SharePalette.TEXT, semi = true), column - 24f)
            field.sub?.let { fitted(it, x, y + 39f + valueSize + 54f, text(36f, SharePalette.SECONDARY), column - 24f) }
        }
    }

    private fun routeMapTop(top: Float = 230f, ink: Int = SharePalette.LINE): Float {
        val height = inner * ((SHARE_MAP_NORTH - SHARE_MAP_SOUTH) / 360.0).toFloat()
        val frame = RectF(left, top, right, top + height)
        canvas.save()
        canvas.clipPath(Path().apply { addRoundRect(frame, 24f, 24f, Path.Direction.CW) })
        canvas.drawRect(frame, fill(SharePalette.SUNKEN))
        // Equirectangular: the full width is 360° of longitude; the frame shows latitudes +75 … −58.
        val worldHeight = inner * 0.5f
        val offsetY = (projectEquirect(SHARE_MAP_NORTH, 0.0, inner.toDouble(), worldHeight.toDouble()).second).toFloat()
        fun point(p: GeoPoint): Pair<Float, Float> {
            val (x, y) = projectEquirect(p.lat, p.lon, inner.toDouble(), worldHeight.toDouble())
            return left + x.toFloat() to top + y.toFloat() - offsetY
        }
        fun path(points: List<GeoPoint>, close: Boolean) = Path().apply {
            points.forEachIndexed { i, p ->
                val (x, y) = point(p)
                if (i == 0) moveTo(x, y) else lineTo(x, y)
            }
            if (close) close()
        }
        val landPaint = fill(SharePalette.LAND)
        land.forEach { canvas.drawPath(path(it, close = true), landPaint) }
        val arc = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = ink
            style = Paint.Style.STROKE
            strokeWidth = 4.5f
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        c.routes.forEach { route ->
            arc.alpha = (RouteMapStyle.routeOpacity(route.n) * 255).toInt()
            routeArc(route.depPoint, route.arrPoint).filter { it.size >= 2 }.forEach { canvas.drawPath(path(it, close = false), arc) }
        }
        val dotFill = fill(SharePalette.BACKGROUND)
        val dotRing = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = ink
            style = Paint.Style.STROKE
            strokeWidth = 3f
        }
        RouteMapStyle.airports(c.routes, emptyMap()).forEach { airport ->
            val (x, y) = point(airport.point)
            canvas.drawCircle(x, y, 7.5f, dotFill)
            canvas.drawCircle(x, y, 7.5f, dotRing)
        }
        canvas.restore()
        var bottom = frame.bottom
        if (c.flags.isNotEmpty()) {
            bottom += 78f
            fitted(c.flags.joinToString(" "), left, bottom, text(54f, SharePalette.TEXT), inner)
        }
        return bottom + 48f
    }

    /** Keep the Story header and footer clear of social app controls. */
    private fun review(format: ReviewFormat) {
        val mint = 0xFF85EBD3.toInt()
        val story = format == ReviewFormat.STORY
        val inset = if (story) 200f else 0f
        canvas.drawColor(0xFF09242A.toInt())
        fitted(c.wordmark, left, 112f + inset, text(50f, mint, semi = true), inner)
        fitted(c.scope, left, 288f + inset, text(184f, SharePalette.TEXT, bold = true), inner * 0.55f)
        fitted(c.heroCaption, right, 282f + inset, text(46f, mint, semi = true), inner * 0.43f, alignRight = true)
        val gap = if (story) 56f else 0f
        if (c.routes.isNotEmpty()) routeMapTop(340f + inset + gap, mint)
        val gridY = (if (c.routes.isEmpty()) 430f else 783f) + inset + gap * 2
        val column = inner / 3
        c.fields.forEachIndexed { index, field ->
            val x = left + index % 3 * column
            val y = gridY + index / 3 * (148f + gap / 2)
            fitted(field.label, x, y, text(35f, SharePalette.SECONDARY), column - 12f)
            fitted(field.value, x, y + 72f, text(62f, SharePalette.TEXT, semi = true), column - 12f)
        }
        val detailsY = gridY + 272f + gap / 2
        if (c.highlights.isNotEmpty()) canvas.drawRect(left, detailsY, right, detailsY + 3f, fill(SharePalette.LAND))
        c.highlights.forEachIndexed { index, field ->
            val y = detailsY + 72f + index * 76f
            fitted(field.label, left, y, text(36f, SharePalette.SECONDARY), 320f)
            fitted(field.value, right, y, text(46f, mint, semi = true), inner - 336f, alignRight = true)
        }
        fitted(c.footer, left, format.pixelHeight - 64f - inset, text(30f, SharePalette.SECONDARY), inner)
    }

    private fun delayBottom(top: Float) {
        var y = top
        c.airlines.forEach { airline ->
            // Tile, name, duration on one line; the bar below.
            val tile = RectF(left, y - 54f, left + 72f, y + 18f)
            val color = monogramColor(airline.code)
            canvas.drawRoundRect(tile, 15f, 15f, fill(if (color != null) (0xFF000000.toInt() or color) else SharePalette.LAND))
            monogramCode(airline.code)?.let { code ->
                val paint = text(30f, 0xFFFFFFFF.toInt(), semi = true)
                canvas.drawText(code, tile.centerX() - paint.measureText(code) / 2f, tile.centerY() + 11f, paint)
            }
            val durationPaint = text(42f, SharePalette.TEXT, semi = true)
            val durationWidth = durationPaint.measureText(airline.duration)
            canvas.drawText(airline.duration, right - durationWidth, y, durationPaint)
            fitted(airline.name, left + 96f, y, text(42f, SharePalette.TEXT), inner - 96f - durationWidth - 24f)
            val track = RectF(left, y + 42f, right, y + 60f)
            canvas.drawRoundRect(track, 9f, 9f, fill(SharePalette.HAIRLINE))
            val width = (inner * airline.fraction.toFloat()).coerceAtLeast(18f)
            canvas.drawRoundRect(RectF(left, track.top, left + width, track.bottom), 9f, 9f, fill(if (airline === c.airlines.first()) SharePalette.DELAYED else SharePalette.LINE))
            y += 138f
        }
    }
}

/** Shares one of the Air Time images. Remember it with [rememberAirTimeShare]. */
class AirTimeShare internal constructor(private val context: Context, private val scope: CoroutineScope) {
    private var busy = false

    /** Draws the image of [kind] for [airTime] off screen and hands it to the system share sheet. */
    fun share(kind: ShareCardKind, airTime: AirTime) {
        if (busy) return
        Toast.makeText(context, R.string.passport_share_preparing, Toast.LENGTH_SHORT).show()
        send(shareCardContent(context, kind, airTime), preview = null)
    }

    /** Hand off the same pixels the user inspected. */
    fun shareReview(content: ShareCardContent, bitmap: Bitmap) {
        if (!busy && content.reviewFormat != null) send(content, bitmap)
    }

    internal suspend fun render(content: ShareCardContent): Bitmap = withContext(Dispatchers.Default) {
        val land = if (content.kind == ShareCardKind.ROUTE_MAP) loadLand() else emptyList()
        drawShareCard(content, land)
    }

    private fun send(content: ShareCardContent, preview: Bitmap?) {
        busy = true
        scope.launch {
            val ok = try {
                val uri = writeSharePng(context, preview ?: render(content), content.fileName)
                val chooser = if (content.reviewFormat == null) R.string.passport_title else R.string.passport_share_chooser
                uri != null && shareCardImage(context, uri, content.shareText, content.wordmark,
                    context.getString(chooser), ShareTarget.SHARE_SHEET)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                false
            } finally {
                busy = false
            }
            if (!ok) Toast.makeText(context, R.string.passport_share_failed, Toast.LENGTH_LONG).show()
        }
    }

    /** The bundled land outline; an unreadable file only leaves the map without land. */
    private fun loadLand(): List<List<GeoPoint>> = try {
        parseLandRings(context.assets.open("map/land-110m.geojson").bufferedReader().use { it.readText() })
    } catch (_: Exception) {
        emptyList()
    }
}

@Composable
fun rememberAirTimeShare(): AirTimeShare {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    return remember(context, scope) { AirTimeShare(context, scope) }
}
