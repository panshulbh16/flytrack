package app.flytrack.ui.nav

import androidx.compose.material3.Text
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The three-tab shell on a real NavController (docs/AIR_TIME_SPEC.md 1.1 and 1.7): which tab is shown after a
 * switch, what system back does, and where the old entry points land. The screens are plain stand-ins.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w411dp-h891dp-xxhdpi")
class ShellNavigationTest {
    @get:Rule val compose = createComposeRule()

    private lateinit var controller: NavHostController
    private lateinit var navigator: NavControllerNavigator

    private fun launch() {
        compose.setContent {
            controller = rememberNavController()
            navigator = NavControllerNavigator(controller)
            NavHost(controller, startDestination = Flights) {
                composable<Flights> { Text("flights") }
                composable<FriendsTab> { Text("friends") }
                composable<AirTime> { Text("air time") }
                composable<FlightLog> { Text("flight log") }
                composable<Settings> { Text("settings") }
                composable<CalendarImport> { Text("calendar import") }
                composable<AddFlight> { Text("add flight") }
                composable<FlightDetail> { Text("flight detail") }
            }
        }
        compose.waitForIdle()
    }

    private fun <T> onUi(block: () -> T): T {
        val result = compose.runOnUiThread(block)
        compose.waitForIdle()
        return result
    }

    private fun tab(): AppTab? = compose.runOnUiThread { navigator.currentTab() }

    private fun depth(): Int = compose.runOnUiThread {
        // Entries above the graph itself.
        controller.currentBackStack.value.count { it.destination.route != null && it.destination !is androidx.navigation.NavGraph }
    }

    @Test
    fun `the app opens on My flights`() {
        launch()
        assertEquals(AppTab.FLIGHTS, tab())
        assertEquals(1, depth())
    }

    @Test
    fun `every tab can be reached from every other tab`() {
        launch()
        val order = listOf(
            AppTab.FRIENDS, AppTab.AIR_TIME, AppTab.FLIGHTS, AppTab.AIR_TIME, AppTab.FRIENDS, AppTab.FLIGHTS, AppTab.FRIENDS, AppTab.AIR_TIME,
        )
        for (target in order) {
            onUi { navigator.selectTab(target) }
            assertEquals("after selecting $target", target, tab())
            // My flights stays at the bottom; another tab sits directly on top of it.
            assertEquals(if (target == AppTab.FLIGHTS) 1 else 2, depth())
        }
    }

    @Test
    fun `back on Friends or Air Time goes to My flights and back there leaves the app`() {
        launch()
        onUi { navigator.selectTab(AppTab.FRIENDS) }
        onUi { navigator.selectTab(AppTab.AIR_TIME) }
        assertTrue(onUi { controller.popBackStack() })
        assertEquals(AppTab.FLIGHTS, tab())
        // Nothing left to pop: the activity finishes.
        assertFalse(onUi { controller.popBackStack() })
    }

    @Test
    fun `a pushed screen is not a tab and back returns to the tab it was opened from`() {
        launch()
        onUi { navigator.selectTab(AppTab.AIR_TIME) }
        onUi { navigator.openFlightLog() }
        assertNull(tab())
        onUi { navigator.back() }
        assertEquals(AppTab.AIR_TIME, tab())
        onUi { navigator.selectTab(AppTab.FRIENDS) }
        onUi { navigator.openSettings() }
        assertNull(tab())
        onUi { navigator.back() }
        assertEquals(AppTab.FRIENDS, tab())
    }

    @Test
    fun `the old open-passport call shows the Air Time tab`() {
        launch()
        onUi { navigator.openPassport() }
        assertEquals(AppTab.AIR_TIME, tab())
        assertEquals(2, depth())
    }

    @Test
    fun `see my Air Time from a pushed screen drops that screen for good`() {
        launch()
        onUi { navigator.openSettings() }
        onUi { navigator.openCalendarImport() }
        onUi { navigator.selectTab(AppTab.AIR_TIME, keepState = false) }
        assertEquals(AppTab.AIR_TIME, tab())
        assertEquals(2, depth())
        // Going back to My flights must show the list, not the import screens again.
        onUi { navigator.selectTab(AppTab.FLIGHTS) }
        assertEquals(AppTab.FLIGHTS, tab())
        assertEquals(1, depth())
    }

    @Test
    fun `calendar import done returns to My flights from any tab`() {
        launch()
        onUi { navigator.selectTab(AppTab.AIR_TIME) }
        onUi { navigator.openSettings() }
        onUi { navigator.openCalendarImport() }
        onUi { navigator.openFlightsList() }
        assertEquals(AppTab.FLIGHTS, tab())
        assertEquals(1, depth())
        // The Air Time tab is still reachable afterwards and starts at its root.
        onUi { navigator.selectTab(AppTab.AIR_TIME) }
        assertEquals(AppTab.AIR_TIME, tab())
    }

    @Test
    fun `a flight added from another tab opens above My flights`() {
        launch()
        onUi { navigator.selectTab(AppTab.FRIENDS) }
        onUi { navigator.openAddFlight() }
        onUi { navigator.openFlightFromAdd("f1") }
        assertTrue(compose.runOnUiThread { controller.currentDestination?.hasRoute<FlightDetail>() == true })
        onUi { navigator.back() }
        assertEquals(AppTab.FLIGHTS, tab())
        onUi { navigator.selectTab(AppTab.FRIENDS) }
        assertEquals(AppTab.FRIENDS, tab())
    }
}
