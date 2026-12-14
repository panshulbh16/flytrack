package app.flytrack.feature.airtime

import android.view.View
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import app.flytrack.feature.passport.PassportScope
import app.flytrack.ui.nav.BottomBarClearance
import app.flytrack.ui.nav.LocalBottomBarClearance
import app.flytrack.ui.theme.FlyTrackTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The Air Time tab around its map: it can always be scrolled, and a chip change does not rebuild the map. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w411dp-h891dp-xxhdpi")
class AirTimeScreenTest {
    @get:Rule val compose = createComposeRule()

    private val airTime = parseAirTime(AirTimeFixtures.airTime, 2026)
    private val loaded = AirTimeUiState(
        today = java.time.LocalDate.of(2026, 11, 25),
        years = airTime.years,
        overviewIsAllTime = airTime.scope == PassportScope.ALL,
        chipsKnown = true,
        content = AirTimeContent.Loaded(airTime),
        lastAirTime = airTime,
    )
    private var state by mutableStateOf(loaded)
    private lateinit var mapView: View
    private var mapsBuilt = 0
    private var mapsGone = 0

    /** A view that takes every touch, as the native map does, with the touch rule of the real one. */
    @Composable
    private fun TouchMap(modifier: Modifier) {
        DisposableEffect(Unit) { onDispose { mapsGone++ } }
        AndroidView(
            factory = { context ->
                mapsBuilt++
                View(context).apply {
                    isClickable = true
                    scrollPageOnShortWindows()
                    mapView = this
                }
            },
            modifier = modifier.testTag("map"),
        )
    }

    private fun show() = compose.setContent {
        FlyTrackTheme(darkTheme = false) {
            CompositionLocalProvider(LocalBottomBarClearance provides BottomBarClearance) {
                AirTimeScreen(
                    state = state, isPro = true,
                    onSelect = {}, onRefresh = {}, onUpgrade = {}, onOpenFlightLog = {}, onOpenRouteMap = {}, onOpenDelayReport = {},
                    onOpenFlight = {}, onAddFlight = {},
                    map = { _, _, _, modifier -> TouchMap(modifier) },
                )
            }
        }
    }

    private fun statsTop() = compose.onNodeWithText("Your stats").getUnclippedBoundsInRoot().top

    private fun dragUpOnMap() {
        compose.onNodeWithTag("map").performTouchInput { swipe(center, center.copy(y = center.y - 100.dp.toPx())) }
        compose.waitForIdle()
    }

    @Test
    fun `a drag on the map leaves the page alone in portrait`() {
        show()
        val before = statsTop()
        dragUpOnMap()
        assertEquals(before, statsTop())
    }

    @Test
    @Config(qualifiers = "w891dp-h411dp-land-xxhdpi")
    fun `a drag on the map scrolls the page in landscape`() {
        show()
        val before = statsTop()
        dragUpOnMap()
        assertTrue("${statsTop()} is above $before", statsTop() < before - 50.dp)
    }

    @Test
    @Config(qualifiers = "w891dp-h411dp-land-xxhdpi")
    fun `the first drag on a new map scrolls the page in landscape too`() {
        show()
        compose.runOnIdle { mapView.parent.requestDisallowInterceptTouchEvent(true) } // how a new MapView starts
        val before = statsTop()
        dragUpOnMap()
        assertTrue("${statsTop()} is above $before", statsTop() < before - 50.dp)
    }

    @Test
    @Config(qualifiers = "w891dp-h411dp-land-xxhdpi")
    fun `Try again can be scrolled to in landscape`() {
        state = loaded.copy(content = AirTimeContent.Offline)
        show()
        compose.onNodeWithText("Try again").performScrollTo()
        val bottom = compose.onNodeWithText("Try again").getUnclippedBoundsInRoot().bottom
        assertTrue("$bottom is above the bottom bar", bottom <= 411.dp - BottomBarClearance)
    }

    @Test
    fun `the map stays while a chip without numbers loads`() {
        show()
        state = loaded.copy(selectedYear = 2025, content = AirTimeContent.Loading)
        compose.waitForIdle()
        compose.onNodeWithTag("map").assertExists()
        compose.onNodeWithText("Your stats").assertExists()
        state = loaded.copy(selectedYear = 2025)
        compose.waitForIdle()
        compose.onNodeWithText("Your stats").assertExists()
        assertEquals(1, mapsBuilt)
        assertEquals(0, mapsGone)
    }

    @Test
    fun `the map gets smaller with the window`() {
        assertEquals(340.dp, airTimeMapHeight(891))
        assertEquals(260.dp, airTimeMapHeight(640))
        assertEquals(160.dp, airTimeMapHeight(400))
        assertEquals(140.dp, airTimeMapHeight(300))
    }
}
