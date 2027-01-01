package app.flytrack.feature.onboarding

import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.Density
import androidx.navigation.NavHostController
import androidx.navigation.compose.*
import androidx.navigation.toRoute
import app.flytrack.feature.addflight.*
import app.flytrack.ui.nav.AddFlight
import app.flytrack.ui.nav.Flights
import app.flytrack.ui.nav.NavControllerNavigator
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.datetime.LocalDate
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w320dp-h560dp-xxhdpi")
class TourEntryUiTest {
    @get:Rule val compose = createComposeRule()

    @Test fun numberActionOpensOneBlankFormAndBackReturnsToRoot() {
        val generation = Any()
        val gate = TourExitGate(generation)
        var closed by mutableStateOf(false)
        lateinit var nav: NavHostController
        val today = LocalDate(2027,1,2)
        compose.setContent {
            nav = rememberNavController()
            FlyTrackTheme {
                NavHost(nav, startDestination = Flights) {
                    composable<Flights> {
                        if (closed) Text("My flights")
                        else FirstRunTourScreen(onSkip = { fail() }, onFindMyFlights = { fail() }, onAddByNumber = {
                            if (gate.take(generation,true)) {
                                closed = true
                                NavControllerNavigator(nav).openAddFlight()
                            }
                        })
                    }
                    composable<AddFlight> { entry ->
                        val args = entry.toRoute<AddFlight>()
                        check(args.prefillFlight == null && args.prefillDate == null && !args.prefillPast)
                        CompositionLocalProvider(LocalNumberEntry provides true) {
                            AddFlightForm(AddFlightUiState(date = today,today = today,
                                firstSelectableDate = LocalDate(2027,1,1),lastSelectableDate = LocalDate(2027,1,4)),
                                {}, {}, {}, {}, {}, { fail("automatic search") })
                        }
                    }
                }
            }
        }
        compose.onNodeWithContentDescription("Card 1 of 3. Track a flight.",substring=true).assertExists()
        compose.onNodeWithText("Next").assertExists()
        compose.onNodeWithText("Add a flight by number").performScrollTo().performClick()
        compose.onNode(hasSetTextAction() and hasText("Flight number")).assertIsFocused()
        compose.onNodeWithText("Today").assertIsSelected()
        compose.onNodeWithText("Enable alerts").assertDoesNotExist()
        compose.runOnIdle { assertFalse(gate.take(generation,true)); nav.popBackStack() }
        compose.onNodeWithText("My flights").assertIsDisplayed()
    }

    @Test @Config(qualifiers = "w540dp-h320dp-land-xxhdpi")
    fun largeTextDarkActionsCanScroll() {
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density,2f)) {
                FlyTrackTheme(darkTheme = true) { FirstRunTourScreen({}, {}, {}) }
            }
        }
        compose.onNodeWithText("Add a flight by number").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Next").performScrollTo().assertIsDisplayed()
        compose.onNodeWithContentDescription("Skip the introduction").assertExists()
    }
}
