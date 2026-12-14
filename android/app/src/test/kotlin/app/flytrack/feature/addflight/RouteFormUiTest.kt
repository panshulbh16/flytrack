package app.flytrack.feature.addflight

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import app.flytrack.core.result.SearchResult
import app.flytrack.data.remote.BackendConfig
import app.flytrack.feature.airports.AirportCatalog
import app.flytrack.feature.airports.AirportList
import app.flytrack.preview.FakeViewModels
import app.flytrack.preview.PreviewHiltActivity
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeFlightRepository
import app.flytrack.testing.FakeGmailNotifier
import app.flytrack.testing.FakeGmailSuggestionStore
import app.flytrack.testing.FakeProfileRepository
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.datetime.LocalDate
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

/** The "By route" form on a window as tall as a small phone has left above its keyboard. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w360dp-h400dp-xxhdpi")
class RouteFormUiTest {
    @get:Rule val compose = createComposeRule()

    private val catalog = object : AirportCatalog {
        private val list = AirportList.parse(File("src/main/assets/airports.json").readText())
        override suspend fun load(): AirportList = list
    }
    private val flights = FakeFlightRepository()
    private lateinit var vm: AddFlightViewModel

    @Before
    fun openRouteTab() {
        vm = AddFlightViewModel(
            AddFlightPrefill(), flights, FakeAuthRepository(), FakeProfileRepository(), FakeClock(), HomeTimeZone { "Asia/Kolkata" },
            BackendConfig("https://example.supabase.co", "anon-key", "web-client-id"), FakeGmailSuggestionStore(), FakeGmailNotifier(),
            airports = catalog,
        )
        vm.onModeChange(AddFlightMode.ROUTE)
        val owner = FakeViewModels(mapOf(AirportSuggestionsViewModel::class.java to { AirportSuggestionsViewModel(catalog) }))
        compose.setContent {
            val context = LocalContext.current
            CompositionLocalProvider(
                LocalContext provides remember { PreviewHiltActivity(context) },
                LocalViewModelStoreOwner provides owner,
            ) {
                val state by vm.uiState.collectAsStateWithLifecycle()
                FlyTrackTheme {
                    AddFlightScreen(
                        state, {}, vm::onDateChange, {}, {}, vm::onSearch, {}, {}, {}, {}, {}, {},
                        onRouteFromChange = vm::onRouteFromChange,
                        onRouteToChange = vm::onRouteToChange,
                        onRouteFromQueryChange = vm::onRouteFromQueryChange,
                        onRouteToQueryChange = vm::onRouteToQueryChange,
                        onRouteDateChange = vm::onRouteDateChange,
                    )
                }
            }
        }
    }

    @Test
    fun `typing in To scrolls its suggestions into view`() {
        compose.onNode(hasSetTextAction() and hasText("To")).performTextInput("mumbai")
        // The last one listed: Mumbai, then Navi Mumbai.
        compose.onNodeWithText("NMI").assertIsDisplayed()
    }

    @Test
    fun `Change date after no departures opens the route's own date`() {
        flights.routeSearchResult = SearchResult.NotFound
        vm.onRouteDateChange(LocalDate(2026, 12, 10))
        vm.onRouteFromQueryChange("DEL")
        vm.onSearch()
        compose.onNodeWithText("Change the date").performScrollTo().performClick()
        compose.onNodeWithText("Dec 10, 2026").assertExists()
    }
}
