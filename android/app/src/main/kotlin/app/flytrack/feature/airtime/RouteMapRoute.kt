package app.flytrack.feature.airtime

import android.content.Context
import android.view.MotionEvent
import android.view.View
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.map.MapPalette
import app.flytrack.feature.passport.AllStatsSections
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.IconAction
import app.flytrack.ui.theme.FlyTrackTheme
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapLibreMapOptions
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.sources.GeoJsonSource

/** Entry point of the Route map screen (docs/AIR_TIME_SPEC.md section 4), for the chip selected on the Air Time tab. */
@Composable
fun RouteMapRoute(airTime: AirTimeViewModel, onBack: () -> Unit) {
    val state by airTime.uiState.collectAsStateWithLifecycle()
    val paywall = LocalPaywallLauncher.current
    val share = rememberAirTimeShare()
    val isPro = LocalProState.current.isPro
    LaunchedEffect(isPro) { airTime.onPlan(isPro) }
    RouteMapScreen(
        state = state,
        isPro = isPro,
        onBack = onBack,
        onSelect = airTime::select,
        onRefresh = airTime::refresh,
        onUpgrade = paywall::openPaywall,
        onRemoveLogbookLeg = airTime::removeLogbookLeg,
        onNoticeShown = airTime::noticeShown,
        onShare = { share.share(ShareCardKind.ROUTE_MAP, it) },
        map = { routes, airports, description, modifier -> RouteMapView(routes, airports, description, modifier) },
    )
}

/**
 * The screen without the map engine: [map] draws the routes and dots (MapLibre in the app; previews pass a
 * plain stand-in, since the native map cannot run in a unit test).
 */
@Composable
fun RouteMapScreen(
    state: AirTimeUiState,
    isPro: Boolean,
    onBack: () -> Unit,
    onSelect: (Int?) -> Unit,
    onRefresh: () -> Unit,
    onUpgrade: () -> Unit,
    onRemoveLogbookLeg: (String) -> Unit = {},
    onNoticeShown: () -> Unit = {},
    onShare: (AirTime) -> Unit = {},
    map: @Composable (routes: List<FlownRoute>, airports: List<RouteAirport>, description: String, modifier: Modifier) -> Unit,
) {
    val shareable = state.airTime?.takeIf { !it.isEmpty }
    AirTimeSubScreen(
        title = stringResource(R.string.routemap_title),
        state = state,
        isPro = isPro,
        onBack = onBack,
        onSelect = onSelect,
        onRefresh = onRefresh,
        onUpgrade = onUpgrade,
        onNoticeShown = onNoticeShown,
        actions = {
            if (shareable != null) {
                IconAction(
                    icon = painterResource(R.drawable.ic_share),
                    contentDescription = stringResource(R.string.routemap_share_a11y),
                    onClick = { onShare(shareable) },
                )
            }
        },
    ) { airTime ->
        val core = airTime.core
        // Full width inside the gutters, 0.62 × the width, between 220 and 360dp.
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            RouteMapBox(airTime, (maxWidth * 0.62f).coerceIn(220.dp, 360.dp), map)
        }
        if (airTime.routes.isEmpty()) {
            Caption(stringResource(R.string.routemap_empty))
        } else if (airTime.routesTotal > airTime.routes.size) {
            Caption(stringResource(R.string.routemap_capped, airTime.routes.size))
        }
        CountriesRow(core.countries)
        AirportsRow(core.airports.take(MAX_AIRPORT_CHIPS).map { it.iata to it.count })
        if (!airTime.isEmpty) {
            FlyCard { FieldGrid(airTimeFields(airTime, withTime = true)) }
        }
        memberSinceText(airTime.memberSince)?.let { since ->
            Caption(stringResource(R.string.routemap_since, since))
        }
        AllStatsSections(core, state.today, state.yearCard, state.logbook, onRemoveLogbookLeg)
    }
}

/** The rounded map card of [airTime]'s routes, [height] tall: on the Route map and at the top of the Air Time tab. */
@Composable
internal fun RouteMapBox(
    airTime: AirTime,
    height: Dp,
    map: @Composable (routes: List<FlownRoute>, airports: List<RouteAirport>, description: String, modifier: Modifier) -> Unit,
) {
    val airports = remember(airTime) { RouteMapStyle.airports(airTime.routes, airTime.core.airports.associate { it.iata to it.count }) }
    val description = stringResource(R.string.routemap_map_a11y, airTime.routes.size, airports.size)
    val shape = RoundedCornerShape(20.dp)
    Box(Modifier.fillMaxWidth().height(height).clip(shape).border(1.dp, MaterialTheme.colorScheme.outlineVariant, shape)) {
        map(airTime.routes, airports, description, Modifier.fillMaxSize())
    }
}

@Composable
private fun Caption(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth(),
    )
}

/**
 * One flag per country, in the server's order, up to twelve and then "+N". The flags are emoji and hidden
 * from TalkBack: the row reads "Countries: India, Singapore, …" with names in the phone's language.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CountriesRow(codes: List<String>) {
    val known = codes.filter { flagEmoji(it) != null }
    if (known.isEmpty()) return
    val names = known.joinToString(", ") { countryName(it.uppercase()) }
    val spoken = stringResource(R.string.routemap_countries_a11y, names)
    Column(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken }) {
        Text(
            "${stringResource(R.string.passport_tile_countries)} · ${known.size}",
            style = FlyTrackTheme.type.caption,
            color = FlyTrackTheme.accentText,
        )
        Spacer(Modifier.height(6.dp))
        // One line normally; it wraps to a second at large text sizes.
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            known.take(MAX_FLAGS).forEach { code ->
                Text(flagEmoji(code).orEmpty(), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.align(Alignment.CenterVertically))
            }
            if (known.size > MAX_FLAGS) {
                Text(
                    stringResource(R.string.routemap_more, known.size - MAX_FLAGS),
                    style = FlyTrackTheme.type.caption,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .align(Alignment.CenterVertically)
                        .clip(MaterialTheme.shapes.small)
                        .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
            }
        }
    }
}

/** Up to twelve "BLR 31" chips, most visited first, in a row the user scrolls. It never moves by itself. */
@Composable
private fun AirportsRow(airports: List<Pair<String, Int>>) {
    if (airports.isEmpty()) return
    LazyRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        items(airports, key = { it.first }) { (iata, count) ->
            Row(
                Modifier
                    .clip(MaterialTheme.shapes.small)
                    .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                    .semantics(mergeDescendants = true) {}
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(iata, style = FlyTrackTheme.type.caption, color = MaterialTheme.colorScheme.onSurface)
                Spacer(Modifier.width(6.dp))
                Text(count.toString(), style = FlyTrackTheme.type.caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

private const val MAX_FLAGS = 12
private const val MAX_AIRPORT_CHIPS = 12

// ---- the map ---------------------------------------------------------------------------------------------

/**
 * The flat world map with one arc per route and one dot per airport, drawn by MapLibre from the offline
 * [RouteMapStyle]. Pan and pinch-zoom only: no rotation, no tilt. The camera fits the dots whenever the
 * routes change (a new chip); in between the user's own panning is kept.
 */
@Composable
internal fun RouteMapView(routes: List<FlownRoute>, airports: List<RouteAirport>, description: String, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val dark = MaterialTheme.colorScheme.background.luminance() < 0.5f
    val data = remember(routes, airports) { RouteMapData(routes, airports) }
    val latest by rememberUpdatedState(data)
    val holder = remember { RouteMapHolder() }
    val mapView = remember { createRouteMapView(context) }

    DisposableEffect(lifecycle, mapView) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> mapView.onStart()
                Lifecycle.Event.ON_RESUME -> mapView.onResume()
                Lifecycle.Event.ON_PAUSE -> mapView.onPause()
                Lifecycle.Event.ON_STOP -> mapView.onStop()
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            // Walk the map down its lifecycle before it goes, whatever state the screen is in.
            if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) mapView.onPause()
            if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) mapView.onStop()
            holder.style = null
            holder.map = null
            mapView.onDestroy()
        }
    }

    // (Re)load the style whenever the theme changes.
    LaunchedEffect(mapView, dark) {
        mapView.getMapAsync { map ->
            holder.map = map
            holder.style = null
            map.setStyle(Style.Builder().fromJson(RouteMapStyle.styleJson(MapPalette.of(dark)))) { style ->
                if (holder.map !== map) return@setStyle
                holder.style = style
                holder.shown = null
                holder.render(latest)
            }
        }
    }

    AndroidView(
        factory = { mapView },
        modifier = modifier.semantics { contentDescription = description },
        update = { holder.render(data) },
    )
}

private data class RouteMapData(val routes: List<FlownRoute>, val airports: List<RouteAirport>)

/** MapLibre objects that only exist once the map and style are ready, and what they currently show. */
private class RouteMapHolder {
    var map: MapLibreMap? = null
    var style: Style? = null
    var shown: RouteMapData? = null

    fun render(data: RouteMapData) {
        val style = style ?: return
        val map = map ?: return
        if (!style.isFullyLoaded || shown == data) return
        shown = data
        style.getSourceAs<GeoJsonSource>(RouteMapStyle.SOURCE_ROUTES)?.setGeoJson(RouteMapStyle.routesGeoJson(data.routes))
        style.getSourceAs<GeoJsonSource>(RouteMapStyle.SOURCE_AIRPORTS)?.setGeoJson(RouteMapStyle.airportsGeoJson(data.airports))
        fitCamera(map, data.airports)
    }

    private fun fitCamera(map: MapLibreMap, airports: List<RouteAirport>) {
        val bounds = RouteMapStyle.bounds(airports)
        if (bounds == null) {
            // Fewer than two dots: the whole world.
            map.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(20.0, 0.0), 0.0))
            return
        }
        // A zero-size box (airports next to each other) cannot be fitted; widen it a little.
        val pad = if (bounds.north - bounds.south < 0.5 && bounds.east - bounds.west < 0.5) 1.0 else 0.0
        val box = LatLngBounds.from(
            (bounds.north + pad).coerceAtMost(85.0),
            (bounds.east + pad).coerceAtMost(180.0),
            (bounds.south - pad).coerceAtLeast(-85.0),
            (bounds.west - pad).coerceAtLeast(-180.0),
        )
        // 12% of the shorter side as padding around the dots.
        val padding = (minOf(map.width, map.height) * 0.12f).toInt().coerceAtLeast(0)
        map.moveCamera(CameraUpdateFactory.newLatLngBounds(box, padding))
    }
}

private fun createRouteMapView(context: Context): MapView {
    // Needed once per process before a MapView exists. No API key and no tile server: the style is local.
    MapLibre.getInstance(context.applicationContext)
    val options = MapLibreMapOptions.createFromAttributes(context)
        .textureMode(true) // a TextureView composes correctly inside a scrolling Compose column
        .attributionEnabled(false) // nothing to attribute: Natural Earth is public domain, no tiles
        .logoEnabled(false)
        .compassEnabled(false)
        .rotateGesturesEnabled(false)
        .tiltGesturesEnabled(false)
    return MapView(context, options).also { view ->
        view.onCreate(null)
        view.scrollPageOnShortWindows()
    }
}

/** Below this window height (landscape phones, small split screens) a map can cover all of the page that is visible. */
internal const val SHORT_WINDOW_DP = 600

/**
 * The map sits in a scrolling page: a drag that starts on it pans the map instead of scrolling the page. Not on a
 * short window, where nothing but the map may be in reach: there an up or down drag scrolls the page, and only
 * sideways drags and pinches reach the map.
 */
internal fun View.scrollPageOnShortWindows() = setOnTouchListener { v, event ->
    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
        // Also says false out loud: a new MapView's first drag starts with the page held back (seen on an emulator).
        v.parent?.requestDisallowInterceptTouchEvent(v.resources.configuration.screenHeightDp >= SHORT_WINDOW_DP)
    }
    false
}
