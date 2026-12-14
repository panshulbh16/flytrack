package app.flytrack.preview

import android.annotation.SuppressLint
import androidx.activity.ComponentActivity
import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.lifecycle.HasDefaultViewModelProviderFactory
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.viewmodel.CreationExtras
import androidx.lifecycle.viewmodel.MutableCreationExtras
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import androidx.compose.ui.unit.dp
import app.flytrack.core.estimate.GeoPoint
import app.flytrack.core.model.Airport
import app.flytrack.core.model.AlertType
import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.model.RouteSearchQuery
import app.flytrack.data.repo.Appearance
import app.flytrack.feature.addflight.AddFlightScreen
import app.flytrack.feature.addflight.AddFlightUiState
import app.flytrack.feature.addflight.SearchQuery
import app.flytrack.feature.addflight.SearchUiState
import app.flytrack.feature.airporthealth.AirportHealth
import app.flytrack.feature.airporthealth.AirportHealthEntry
import app.flytrack.feature.airporthealth.AirportHealthUiState
import app.flytrack.feature.airporthealth.AirportHealthViewModel
import app.flytrack.feature.airporthealth.AirportWeather
import app.flytrack.feature.airporthealth.FlightCategory
import app.flytrack.feature.airporthealth.HealthDetail
import app.flytrack.feature.airporthealth.HealthLevel
import app.flytrack.feature.airporthealth.HealthSide
import app.flytrack.feature.billing.PlanKind
import app.flytrack.feature.billing.PlanPricing
import app.flytrack.feature.billing.ProSource
import app.flytrack.feature.billing.ProState
import app.flytrack.feature.billing.StorePrice
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.billing.ui.PaywallContent
import app.flytrack.feature.billing.ui.PaywallScreen
import app.flytrack.feature.billing.ui.PaywallUiState
import app.flytrack.feature.billing.ui.PlanRow
import app.flytrack.feature.billing.ui.ProSettingsContent
import app.flytrack.feature.billing.ui.ProSettingsUiState
import app.flytrack.feature.calendar.AddToCalendarViewModel
import app.flytrack.feature.checkin.CheckinUiModel
import app.flytrack.feature.checkin.CheckinWindow
import app.flytrack.feature.flights.FlightDetailScreen
import app.flytrack.feature.flights.FlightDetailUiState
import app.flytrack.feature.flights.FlightsScreen
import app.flytrack.feature.flights.FlightsUiState
import app.flytrack.feature.flights.presentation.FlightDetailUiModel
import app.flytrack.feature.flights.ui.PreviewFlights
import app.flytrack.feature.forecast.ArrivalForecast
import app.flytrack.feature.forecast.ForecastConfidence
import app.flytrack.feature.forecast.ForecastHistory
import app.flytrack.feature.forecast.ForecastMethod
import app.flytrack.feature.forecast.ForecastUiState
import app.flytrack.feature.forecast.ForecastViewModel
import app.flytrack.feature.friends.AcceptError
import app.flytrack.feature.friends.AcceptFriendInviteScreen
import app.flytrack.feature.friends.AcceptInviteUiState
import app.flytrack.feature.friends.Friend
import app.flytrack.feature.friends.FriendFlight
import app.flytrack.feature.friends.FriendsFlightsUiState
import app.flytrack.feature.friends.FriendsTabScreen
import app.flytrack.feature.airtime.AirTime
import app.flytrack.feature.airtime.AirTimeContent
import app.flytrack.feature.airtime.AirTimeFixtures
import app.flytrack.feature.airtime.AirTimeScreen
import app.flytrack.feature.airtime.AirTimeUiState
import app.flytrack.feature.airtime.DelayReportScreen
import app.flytrack.feature.airtime.FlightLogScreen
import app.flytrack.feature.airtime.FlightLogStatus
import app.flytrack.feature.airtime.FlightLogUiState
import app.flytrack.feature.airtime.FlownRoute
import app.flytrack.feature.airtime.RouteAirport
import app.flytrack.feature.airtime.RouteMapScreen
import app.flytrack.feature.airtime.RouteMapStyle
import app.flytrack.feature.airtime.ShareCardKind
import app.flytrack.feature.airtime.drawShareCard
import app.flytrack.feature.airtime.parseAirTime
import app.flytrack.feature.airtime.parseLandRings
import app.flytrack.feature.airtime.parsePastFlights
import app.flytrack.feature.airtime.routeArc
import app.flytrack.feature.airtime.shareCardContent
import app.flytrack.feature.profile.EditProfileScreen
import app.flytrack.feature.profile.EditProfileUiState
import app.flytrack.feature.profile.ProfileMenuButton
import app.flytrack.ui.nav.FlightNudgeBottomBar
import app.flytrack.ui.nav.AppTab
import app.flytrack.ui.nav.BottomBarClearance
import app.flytrack.ui.nav.LocalBottomBarClearance
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.background
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import app.flytrack.feature.friends.FriendsLoad
import app.flytrack.feature.friends.FriendsScreen
import app.flytrack.feature.friends.FriendsUiState
import app.flytrack.feature.friends.ShareWithFriendsUiState
import app.flytrack.feature.friends.ShareWithFriendsViewModel
import app.flytrack.feature.friends.friendFlightCards
import app.flytrack.feature.leave.LeavePlan
import app.flytrack.feature.leave.WhenToLeaveUiState
import app.flytrack.feature.leave.WhenToLeaveViewModel
import app.flytrack.feature.passport.CountedAircraft
import app.flytrack.feature.passport.CountedAirline
import app.flytrack.feature.passport.CountedAirport
import app.flytrack.feature.passport.DelayStats
import app.flytrack.feature.passport.LongestFlight
import app.flytrack.feature.passport.MonthCount
import app.flytrack.feature.passport.Passport
import app.flytrack.feature.passport.PassportScope
import app.flytrack.feature.passport.TopRoute
import app.flytrack.feature.passport.WorstDelay
import app.flytrack.feature.settings.AccountUi
import app.flytrack.feature.settings.AlertPrefs
import app.flytrack.feature.settings.AlertPrefsContent
import app.flytrack.feature.settings.AlertPrefsUiState
import app.flytrack.feature.settings.SettingsScreen
import app.flytrack.feature.settings.SettingsUiState
import app.flytrack.feature.settings.alertToggles
import app.flytrack.push.ChannelHealth
import app.flytrack.push.DeviceMaker
import app.flytrack.push.NotificationHealth
import app.flytrack.push.PermissionHealth
import app.flytrack.push.PushAvailability
import app.flytrack.ui.theme.FlyTrackTheme
import dagger.hilt.android.internal.builders.ViewModelComponentBuilder
import dagger.hilt.internal.GeneratedComponent
import dagger.hilt.internal.GeneratedComponentManager
import java.lang.reflect.Proxy
import app.flytrack.feature.account.DeleteAccountProblem
import app.flytrack.feature.account.DeleteAccountScreen
import app.flytrack.feature.account.DeleteAccountUiState
import app.flytrack.feature.map.MapPalette
import app.flytrack.feature.airtime.FlightLogDensity
import app.flytrack.feature.forwarding.EmailForwardingScreen
import app.flytrack.feature.forwarding.ForwardingConfirmation
import app.flytrack.feature.forwarding.ForwardingImport
import app.flytrack.feature.forwarding.ForwardingUiState
import app.flytrack.feature.status.ProviderState
import app.flytrack.feature.status.ProviderStatusBanner
import com.github.takahirom.roborazzi.captureRoboImage
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.datetime.LocalDate
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.time.LocalTime
import java.util.Locale
import kotlin.math.PI
import kotlin.math.ln
import kotlin.math.tan
import kotlin.time.Instant

/**
 * Renders the real screens (stateless composables, real theme, sample data) to PNG files in
 * docs/screenshots/preview, so the app can be looked at without a device. Run with:
 * `./gradlew :app:testDebugUnitTest --tests 'app.flytrack.preview.*'`.
 *
 * A few blocks of the flight detail screen fetch their own data through `hiltViewModel()`; they get
 * Mockito stand-ins whose `uiState` is a fixed sample, provided through [LocalViewModelStoreOwner].
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [36], qualifiers = PHONE)
class ScreenPreviewTest {

    @get:Rule
    val compose = createComposeRule()

    // ---- 1. Flights list ------------------------------------------------------------------------------

    @Test
    @Config(qualifiers = "$PHONE_W-h1100dp-xxhdpi")
    fun flightsListLight() = shoot("01-flights-list-light") { FlightsList(PreviewFlights.listState()) }

    @Test
    @Config(qualifiers = "$PHONE_W-h1100dp-xxhdpi")
    fun flightsListDark() = shoot("01-flights-list-dark", dark = true) { FlightsList(PreviewFlights.listState()) }

    /** Past flights only, phone height: the closed "Past flights" header sits at the bottom, above the bottom bar. */
    @Test
    fun flightsPastOnly() = shoot("01e-flights-past-only") {
        FlightsList(PreviewFlights.listState().copy(next = null, today = emptyList(), upcoming = emptyList()))
    }

    // ---- 2. Flight detail (free user) -----------------------------------------------------------------

    @Test
    @Config(qualifiers = "$PHONE_W-h3750dp-xxhdpi")
    fun flightDetailLight() = shoot("02-flight-detail-light", owner = detailViewModels(pro = false)) {
        Detail(PreviewFlights.detail(), checkin())
    }

    @Test
    @Config(qualifiers = "$PHONE_W-h3750dp-xxhdpi")
    fun flightDetailDark() = shoot("02-flight-detail-dark", dark = true, owner = detailViewModels(pro = false)) {
        Detail(PreviewFlights.detail(), checkin())
    }

    // ---- 3. Flight detail (Pro) -----------------------------------------------------------------------

    @Test
    @Config(qualifiers = "$PHONE_W-h4050dp-xxhdpi")
    fun flightDetailPro() = shoot("03-flight-detail-pro", pro = PRO, owner = detailViewModels(pro = true)) {
        Detail(PreviewFlights.detailPro(), checkin())
    }

    // ---- 4. Paywall -----------------------------------------------------------------------------------

    @Test
    @Config(qualifiers = "$PHONE_W-h1000dp-xxhdpi")
    fun paywall() = shoot("04-paywall") {
        val inr = Locale.forLanguageTag("en-IN")
        val annual = StorePrice("₹4,999", 4_999_000_000L, "INR")
        val monthly = StorePrice("₹499", 499_000_000L, "INR")
        PaywallScreen(
            state = PaywallUiState(
                content = PaywallContent.Plans(
                    listOf(
                        PlanRow(
                            PlanKind.ANNUAL, annual.formatted,
                            perMonth = PlanPricing.monthlyEquivalent(annual, inr),
                            savePercent = PlanPricing.annualSavingPercent(annual, monthly),
                        ),
                        PlanRow(PlanKind.MONTHLY, monthly.formatted),
                        PlanRow(PlanKind.TRIP_PASS, "₹99"),
                    ),
                ),
                selected = PlanKind.ANNUAL,
            ),
            onBack = {}, onSelect = {}, onPurchase = {}, onRestore = {}, onRetry = {}, onMessageShown = {},
        )
    }

    // ---- 5. Air Time: the tab, Flight log, Route map, Delay report, Edit profile (spec 11.2, W7) --------------

    @Test
    @Config(qualifiers = "$PHONE_W-h2200dp-xxhdpi")
    fun airTimeTabLight() = shoot("05-air-time-light", pro = PRO) { AirTimeTab(AppTab.AIR_TIME) }

    @Test
    @Config(qualifiers = "$PHONE_W-h2200dp-xxhdpi")
    fun airTimeTabDark() = shoot("05-air-time-dark", dark = true, pro = PRO) { AirTimeTab(AppTab.AIR_TIME) }

    @Test
    @Config(qualifiers = "$PHONE_W-h2000dp-xxhdpi")
    fun airTimeTabFreePlan() = shoot("05b-air-time-free-plan") {
        val limited = sampleAirTime.copy(
            core = sampleAirTime.core.copy(scope = PassportScope.LAST_12_MONTHS, proLimited = true),
            lockedYears = listOf(2025, 2024, 2023),
            delayed = sampleAirTime.delayed.copy(count = 0, pct = 0, totalMin = 0, worst = null),
            avgDelayMin = null,
        )
        WithBottomBar(AppTab.AIR_TIME) {
            AirTimeScreen(
                state = airTimeState(limited), isPro = false,
                onSelect = {}, onRefresh = {}, onUpgrade = {}, onOpenFlightLog = {}, onOpenRouteMap = {}, onOpenDelayReport = {},
                onOpenFlight = {}, onAddFlight = {}, profileAction = { PreviewProfileButton(null) },
                initiallyExpanded = true, map = DrawnRouteMap,
            )
        }
    }

    @Test
    @Config(qualifiers = "$PHONE_W-h2400dp-xxhdpi", fontScale = 1.5f)
    fun airTimeTabLargeText() = shoot("05c-air-time-large-text", pro = PRO) { AirTimeTab(AppTab.AIR_TIME) }

    @Test
    fun flightLogLight() = shoot("05d-flight-log-light", pro = PRO) { FlightLog() }

    @Test
    fun flightLogDark() = shoot("05d-flight-log-dark", dark = true, pro = PRO) { FlightLog() }

    @Test
    @Config(qualifiers = "$PHONE_W-h2900dp-xxhdpi")
    fun routeMapLight() = shoot("05e-route-map-light", pro = PRO) { RouteMap(airTimeState(sampleAirTime.forYear(2026), selectedYear = 2026)) }

    @Test
    @Config(qualifiers = "$PHONE_W-h2400dp-xxhdpi")
    fun routeMapDark() = shoot("05e-route-map-dark", dark = true, pro = PRO) { RouteMap(airTimeState(sampleAirTime)) }

    @Test
    @Config(qualifiers = "$PHONE_W-h1400dp-xxhdpi")
    fun delayReportLight() = shoot("05f-delay-report-light", pro = PRO) { DelayReport() }

    @Test
    @Config(qualifiers = "$PHONE_W-h1400dp-xxhdpi")
    fun delayReportDark() = shoot("05f-delay-report-dark", dark = true, pro = PRO) { DelayReport() }

    @Test
    fun editProfileLight() = shoot("05g-edit-profile-light") { EditProfile() }

    @Test
    fun editProfileDark() = shoot("05g-edit-profile-dark", dark = true) { EditProfile() }

    /** The three share images are drawn off screen at 1080 × 1350; here they are only written out to be looked at. */
    @Test
    fun shareImages() {
        val context = org.robolectric.RuntimeEnvironment.getApplication()
        val land = parseLandRings(File("src/main/assets/map/land-110m.geojson").readText())
        ShareCardKind.entries.forEach { kind ->
            val bitmap = drawShareCard(shareCardContent(context, kind, sampleAirTime), land)
            org.junit.Assert.assertEquals(1080, bitmap.width)
            org.junit.Assert.assertEquals(1350, bitmap.height)
            File(outputDir(), "05h-share-${kind.name.lowercase()}.png").outputStream().use {
                bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
        }
    }

    // ---- Launch core: density, paused lookups, delete account, import by email ------------------------

    @Test
    fun flightLogCompact() = shoot("05d-flight-log-compact", pro = PRO) { FlightLog(FlightLogDensity.COMPACT) }

    @Test
    @Config(qualifiers = "$PHONE_W-h1100dp-xxhdpi")
    fun addFlightLookupsPaused() = shoot("06c-add-flight-lookups-paused") {
        val state = addFlightState().copy(flightInput = "6E 2341", normalisedFlight = "6E 2341", search = SearchUiState.ProviderBudget)
        AddFlightScreen(state = state, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {})
    }

    @Test
    @Config(qualifiers = "$PHONE_W-h1300dp-xxhdpi")
    fun deleteAccount() = shoot("07c-delete-account") { DeleteAccount() }

    @Test
    @Config(qualifiers = "$PHONE_W-h1300dp-xxhdpi")
    fun deleteAccountDark() = shoot("07c-delete-account-dark", dark = true) { DeleteAccount() }

    @Test
    @Config(qualifiers = "$PHONE_W-h1900dp-xxhdpi")
    fun emailForwarding() = shoot("07d-import-by-email", pro = PRO) { Forwarding() }

    @Test
    @Config(qualifiers = "$PHONE_W-h1900dp-xxhdpi")
    fun emailForwardingDark() = shoot("07d-import-by-email-dark", dark = true, pro = PRO) { Forwarding() }

    @Test
    fun providerStatusNotice() = shoot("01c-live-updates-paused") {
        androidx.compose.foundation.layout.Column {
            ProviderStatusBanner(ProviderState.LIMITED)
            ProviderStatusBanner(ProviderState.PAUSED)
        }
    }

    @Composable
    private fun DeleteAccount() {
        DeleteAccountScreen(
            state = DeleteAccountUiState(confirmText = "DELETE", showSubscriptionNotice = true, ownsFamily = true, problem = DeleteAccountProblem.FAILED),
            onBack = {}, onConfirmTextChange = {}, onDelete = {}, onDialogConfirm = {}, onDialogDismiss = {}, onManageSubscription = {},
        )
    }

    @Composable
    private fun Forwarding() {
        EmailForwardingScreen(
            state = ForwardingUiState.Ready(
                address = "trips+ab3kq7mz2x@in.flightnudge.com",
                confirmation = ForwardingConfirmation(12, "123456789", "https://mail-settings.google.com/mail/vf-example", "as•••@gmail.com"),
                imports = listOf(
                    ForwardingImport(88, Instant.parse("2026-12-05T09:00:11Z"), "example.com", "added", 2, null),
                    ForwardingImport(87, Instant.parse("2026-12-04T19:00:11Z"), "example.org", "no_flights", 0, null),
                    ForwardingImport(86, Instant.parse("2026-12-03T09:00:11Z"), "example.net", "error", 0, "search_provider_budget"),
                ),
            ),
            onBack = {}, onRetry = {},
            now = Instant.parse("2026-12-05T10:00:00Z"),
        )
    }

    // ---- 6. Add flight --------------------------------------------------------------------------------

    @Test
    fun addFlightIdle() = shoot("06-add-flight") {
        AddFlightScreen(state = addFlightState(), {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {})
    }

    @Test
    @Config(qualifiers = "$PHONE_W-h1100dp-xxhdpi")
    fun addFlightResults() = shoot("06b-add-flight-results") {
        val state = addFlightState().copy(
            flightInput = "6E 2341",
            normalisedFlight = "6E 2341",
            pnrInput = "QX7RTL",
            seatInput = "14C",
            search = SearchUiState.Results(SearchQuery("6E 2341", LocalDate(2026, 11, 27)), listOf(searchLeg)),
        )
        AddFlightScreen(state = state, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {})
    }

    @Test
    @Config(qualifiers = "$PHONE_W-h1100dp-xxhdpi")
    fun addFlightRouteResults() = shootRouteResults("06d-add-flight-route-results")

    @Test
    @Config(qualifiers = "w360dp-h1600dp-xxhdpi", fontScale = 2f)
    fun addFlightRouteResultsLargeText() = shootRouteResults("06e-add-flight-route-results-large-text")

    private fun shootRouteResults(name: String) = shoot(name) {
        val date = LocalDate(2026, 11, 27)
        val query = SearchQuery("DEL → BOM", date, route = RouteSearchQuery("DEL", "BOM", date, null))
        val second = flight("route-2", "AI", "2805", "Air India", "2026-11-27", del, bom, FlightStatus.SCHEDULED, "2026-11-27T14:30:00Z", "2026-11-27T16:40:00Z")
        val state = addFlightState().copy(search = SearchUiState.Results(query, listOf(searchLeg, second)), trackedFlightIds = setOf("route-2"))
        AddFlightScreen(state = state, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {})
    }

    // ---- 7. Settings ----------------------------------------------------------------------------------

    @Test
    @Config(qualifiers = "$PHONE_W-h2000dp-xxhdpi")
    fun settings() = shoot("07-settings") {
        SettingsScreen(
            state = SettingsUiState(
                account = AccountUi.Google("you@example.com"),
                googleConfigured = true,
                alerts = alertToggles(muted = setOf(AlertType.DEPARTED, AlertType.LANDED), isPro = false),
                cloudConsent = true,
                health = NotificationHealth(
                    permission = PermissionHealth.GRANTED,
                    criticalChannel = ChannelHealth.OK,
                    updatesChannel = ChannelHealth.OK,
                    batteryUnrestricted = false,
                    maker = DeviceMaker.entries.first(),
                    pushConfigured = true,
                ),
                push = PushAvailability.Ready,
                versionName = "0.1.0",
            ),
            onBack = {}, onSignOut = {}, onAlertGroup = { _, _ -> },
            onCloudConsent = {}, onOpenNotifications = {}, onOpenCriticalChannel = {}, onOpenUpdatesChannel = {},
            onOpenBattery = {}, onMessageShown = {},
            appearance = Appearance.SYSTEM, onAppearance = {},
            onGmailAutoCheck = {}, onReconnectGmail = {}, onDisconnectGmail = {},
            proSection = {
                ProSettingsContent(pro = ProState.Free, state = ProSettingsUiState(), billingAvailable = true, onGoPro = {}, onRestore = {})
            },
            alertExtrasSection = {
                AlertPrefsContent(
                    state = AlertPrefsUiState(
                        prefs = AlertPrefs(quietHoursEnabled = true, quietStart = LocalTime.of(23, 0), quietEnd = LocalTime.of(7, 0)),
                        loading = false,
                    ),
                    onQuietEnabled = {}, onQuietStart = {}, onQuietEnd = {},
                )
            },
        )
    }

    // ---- 8. Friends -----------------------------------------------------------------------------------

    @Test
    fun friends() = shoot("08-friends") {
        FriendsScreen(
            state = FriendsUiState(
                load = FriendsLoad.LOADED,
                inviteCode = "ABCD2345",
                friends = listOf(
                    Friend("f1", "Asha Iyer", true, Instant.parse("2026-11-20T10:00:00Z")),
                    Friend("f2", "Rohan (Papa)", true, Instant.parse("2026-10-02T10:00:00Z")),
                    Friend("f3", "Meera", false, Instant.parse("2026-09-14T10:00:00Z")),
                    Friend("f4", null, false, null),
                ),
            ),
            onBack = {}, onRefresh = {}, onInvite = {}, onEnterCode = {}, onAlerts = { _, _ -> }, onRemove = {}, onMessageShown = {},
        )
    }

    // Enter invite code: 8 boxes over one text field, a wrong code half typed.
    @Test
    fun acceptInvite() = shoot("08d-accept-invite") {
        AcceptFriendInviteScreen(
            AcceptInviteUiState(input = "K7MNP2Q", error = AcceptError.INVALID_CODE),
            onInput = {}, onPaste = {}, onSubmit = {}, onDone = {}, onBack = {},
        )
    }

    // The friends' flights section moved from the My flights list to the Friends tab.
    @Test
    @Config(qualifiers = "$PHONE_W-h1100dp-xxhdpi")
    fun friendsTab() = shoot("08b-friends-tab") {
        WithBottomBar(AppTab.FRIENDS) {
            FriendsTabScreen(
                state = FriendsFlightsUiState(friendFlightCards(friendFlights, NOW)),
                onOpenFlight = {}, onAddFriend = {}, onEnterCode = {}, onRefresh = {},
                profileAction = { PreviewProfileButton("Panshul Bharadwaj") },
            )
        }
    }

    @Test
    fun friendsTabEmpty() = shoot("08c-friends-tab-empty", dark = true) {
        WithBottomBar(AppTab.FRIENDS) {
            FriendsTabScreen(
                state = FriendsFlightsUiState(), onOpenFlight = {}, onAddFriend = {}, onEnterCode = {}, onRefresh = {},
                profileAction = { PreviewProfileButton(null) },
            )
        }
    }

    // ---- Store: Google Play phone screenshots, 1233 x 2193 (9:16), in docs/screenshots/store/android ----

    @Test
    @Config(qualifiers = STORE)
    fun storeFlights() = shoot("01-flights", folder = STORE_DIR) { FlightsList(PreviewFlights.listState()) }

    @Test
    @Config(qualifiers = STORE)
    fun storeFlightDetail() = shoot("02-flight-detail", pro = PRO, owner = detailViewModels(pro = true), folder = STORE_DIR) {
        Detail(PreviewFlights.detailPro(), checkin())
    }

    @Test
    @Config(qualifiers = STORE)
    fun storeFamilyFlights() = shoot("03-family-flights", folder = STORE_DIR) {
        WithBottomBar(AppTab.FRIENDS) {
            FriendsTabScreen(
                state = FriendsFlightsUiState(friendFlightCards(friendFlights, NOW)),
                onOpenFlight = {}, onAddFriend = {}, onEnterCode = {}, onRefresh = {},
                profileAction = { PreviewProfileButton("Panshul Bharadwaj") },
            )
        }
    }

    @Test
    @Config(qualifiers = STORE)
    fun storeAirTime() = shoot("04-air-time", pro = PRO, folder = STORE_DIR) { AirTimeTab(AppTab.AIR_TIME) }

    @Test
    @Config(qualifiers = STORE)
    fun storeFlightsDark() = shoot("05-flights-dark", dark = true, folder = STORE_DIR) { FlightsList(PreviewFlights.listState()) }

    // ---- helpers --------------------------------------------------------------------------------------

    private fun shoot(
        name: String,
        dark: Boolean = false,
        pro: ProState = ProState.Free,
        owner: FakeViewModels = FakeViewModels(emptyMap()),
        folder: String = "preview",
        content: @Composable () -> Unit,
    ) {
        System.setProperty("roborazzi.test.record", "true")
        compose.setContent {
            val context = LocalContext.current
            val hiltContext = remember { PreviewHiltActivity(context) }
            CompositionLocalProvider(
                LocalContext provides hiltContext,
                LocalViewModelStoreOwner provides owner,
                LocalProState provides pro,
            ) {
                FlyTrackTheme(darkTheme = dark) { content() }
            }
        }
        compose.waitForIdle()
        compose.onRoot().captureRoboImage(File(outputDir(folder), "$name.png"))
    }

    private fun outputDir(folder: String = "preview"): File {
        var dir: File? = File(System.getProperty("user.dir")!!).absoluteFile
        while (dir != null && !File(dir, "docs").isDirectory) dir = dir.parentFile
        return File(dir ?: error("docs/ not found"), "docs/screenshots/$folder").apply { mkdirs() }
    }

    @Composable
    private fun FlightsList(state: FlightsUiState) {
        WithBottomBar(AppTab.FLIGHTS) {
            FlightsScreen(
                state = state,
                onAddFlight = {}, onImportTicket = {}, onOpenFlight = {}, onRefresh = {},
                onArchive = {}, onUntrack = {}, onUndo = {}, onMessageShown = {},
                profileAction = { PreviewProfileButton("Panshul Bharadwaj") },
            )
        }
    }

    /** A tab root as the app shell shows it: the floating bottom bar over the screen. */
    @Composable
    private fun WithBottomBar(tab: AppTab, content: @Composable () -> Unit) {
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
            CompositionLocalProvider(LocalBottomBarClearance provides BottomBarClearance) { content() }
            FlightNudgeBottomBar(selected = tab, onSelect = {}, onSearch = {}, modifier = Modifier.align(Alignment.BottomCenter))
        }
    }

    @Composable
    private fun PreviewProfileButton(name: String?) {
        ProfileMenuButton(name = name, showPlanesNearMe = true, onEditProfile = {}, onManageFriends = {}, onSettings = {}, onPlanesNearMe = {})
    }

    private fun airTimeState(airTime: AirTime, selectedYear: Int? = null) = AirTimeUiState(
        selectedYear = selectedYear,
        today = java.time.LocalDate.of(2026, 11, 25),
        years = airTime.years,
        lockedYears = airTime.lockedYears,
        overviewIsAllTime = airTime.scope == PassportScope.ALL,
        chipsKnown = true,
        content = AirTimeContent.Loaded(airTime),
        preview = samplePastFlights.rows,
    )

    @Composable
    private fun AirTimeTab(tab: AppTab) {
        WithBottomBar(tab) {
            AirTimeScreen(
                state = airTimeState(sampleAirTime), isPro = true,
                onSelect = {}, onRefresh = {}, onUpgrade = {}, onOpenFlightLog = {}, onOpenRouteMap = {}, onOpenDelayReport = {},
                onOpenFlight = {}, onAddFlight = {}, profileAction = { PreviewProfileButton("Panshul Bharadwaj") },
                initiallyExpanded = true, map = DrawnRouteMap,
            )
        }
    }

    @Composable
    private fun FlightLog(density: FlightLogDensity = FlightLogDensity.COMFORTABLE) {
        val page = samplePastFlights
        FlightLogScreen(
            state = FlightLogUiState(
                status = FlightLogStatus.LOADED, rows = page.rows, groups = page.groups, total = page.total,
                proLimited = true, hidden = 12,
            ),
            chips = airTimeState(sampleAirTime).chips(isPro = true),
            onBack = {}, onSelectYear = {}, onQueryChange = {}, onSortChip = {}, onRefresh = {}, onLoadMore = {}, onRetryMore = {},
            onOpenFlight = {}, onAddFlight = {}, onUpgrade = {},
            density = density, showDensityToggle = true,
        )
    }

    @Composable
    private fun RouteMap(state: AirTimeUiState) {
        RouteMapScreen(
            state = state, isPro = true, onBack = {}, onSelect = {}, onRefresh = {}, onUpgrade = {},
            map = DrawnRouteMap,
        )
    }

    @Composable
    private fun DelayReport() {
        DelayReportScreen(
            state = airTimeState(sampleAirTime), isPro = true, onBack = {}, onSelect = {}, onRefresh = {}, onUpgrade = {}, onOpenFlight = {},
        )
    }

    @Composable
    private fun EditProfile() {
        EditProfileScreen(state = EditProfileUiState(text = "Panshul Bharadwaj", stored = "Panshul"), onBack = {}, onTextChange = {}, onSave = {})
    }

    @Composable
    private fun Detail(detail: FlightDetailUiModel, checkin: CheckinUiModel?) {
        FlightDetailScreen(
            state = FlightDetailUiState(isLoading = false, detail = detail, checkin = checkin),
            onBack = {}, onRefresh = {}, onAlertChange = { _, _ -> }, onTrack = {}, onArchiveChange = {},
            onUntrack = {}, onEditBooking = {}, onPnrChange = {}, onSeatChange = {}, onSaveBooking = {},
            onDismissBookingEditor = {}, onMessageShown = {}, onCabinChange = {}, onShare = {}, onShareHandled = {},
        )
    }

    private fun checkin() = CheckinUiModel(
        CheckinWindow.Open(Instant.parse("2026-11-23T12:55:00Z"), Instant.parse("2026-11-25T12:35:00Z"), closingSoon = true),
        "https://www.goindigo.in/web-check-in.html", verified = true, depTz = "Asia/Kolkata", now = NOW,
    )

    /** Stand-ins for the detail screen's self-loading blocks. */
    private fun detailViewModels(pro: Boolean): FakeViewModels {
        val health = AirportHealthUiState(
            listOf(
                AirportHealthEntry(
                    HealthSide.DEPARTURE,
                    AirportHealth(
                        "DEL", HealthLevel.BUSY, "Fog: visibility 800 m", NOW,
                        detail = if (pro) {
                            HealthDetail(
                                avgDepDelayMin = 27, delayedPct = 41, cancelledToday = 3, sampleSize = 64,
                                weather = AirportWeather(800, FlightCategory.IFR, fog = true, windKts = 4, wx = "FG", observedAt = NOW),
                            )
                        } else {
                            null
                        },
                    ),
                ),
                AirportHealthEntry(
                    HealthSide.ARRIVAL,
                    AirportHealth(
                        "BOM", HealthLevel.NORMAL, "Normal operations", NOW,
                        detail = if (pro) HealthDetail(9, 12, 0, 48, AirportWeather(6000, FlightCategory.VFR, false, 9, "HZ", NOW)) else null,
                    ),
                ),
            ),
        )
        val forecast = if (pro) {
            ForecastUiState.Ready(
                history = ForecastHistory(samples = 23, windowDays = 60, onTimePct = 61, avgDepDelayMin = 14, medianArrDelayMin = 6, cancelled = 1),
                forecast = ArrivalForecast(
                    Instant.parse("2026-11-25T15:41:00Z"), Instant.parse("2026-11-25T15:56:00Z"),
                    ForecastMethod.HISTORY, ForecastConfidence.HIGH,
                ),
                arrTz = "Asia/Kolkata",
                scheduledArrival = Instant.parse("2026-11-25T15:10:00Z"),
            )
        } else {
            ForecastUiState.Locked
        }
        val leave = if (pro) {
            WhenToLeaveUiState.Ready(
                plan = LeavePlan(
                    leaveBy = Instant.parse("2026-11-25T10:20:00Z"),
                    departure = Instant.parse("2026-11-25T13:20:00Z"),
                    depTz = "Asia/Kolkata",
                    travelMinutes = 60, bufferMinutes = 120, international = false, fog = true, peak = true,
                ),
                depIata = "DEL", depCity = "New Delhi",
                directionsUrl = "https://www.google.com/maps/dir/?api=1&destination=DEL",
                reminderAhead = false,
            )
        } else {
            WhenToLeaveUiState.Locked
        }
        return FakeViewModels(
            mapOf(
                AirportHealthViewModel::class.java to { stub<AirportHealthViewModel> { Mockito.`when`(it.uiState).thenReturn(MutableStateFlow(health)) } },
                ForecastViewModel::class.java to { stub<ForecastViewModel> { Mockito.`when`(it.uiState).thenReturn(MutableStateFlow(forecast)) } },
                WhenToLeaveViewModel::class.java to { stub<WhenToLeaveViewModel> { Mockito.`when`(it.uiState).thenReturn(MutableStateFlow(leave)) } },
                ShareWithFriendsViewModel::class.java to {
                    stub<ShareWithFriendsViewModel> { Mockito.`when`(it.uiState).thenReturn(MutableStateFlow(ShareWithFriendsUiState(share = true))) }
                },
                app.flytrack.feature.intel.FlightIntelViewModel::class.java to {
                    stub<app.flytrack.feature.intel.FlightIntelViewModel> {
                        Mockito.`when`(it.uiState).thenReturn(MutableStateFlow(app.flytrack.feature.intel.FlightIntelUiState()))
                    }
                },
                AddToCalendarViewModel::class.java to {
                    stub<AddToCalendarViewModel> { Mockito.`when`(it.flight).thenReturn(MutableStateFlow(delayedFlight)) }
                },
            ),
        )
    }

    private inline fun <reified T : ViewModel> stub(setup: (T) -> Unit): T = Mockito.mock(T::class.java).also(setup)
}

/**
 * `hiltViewModel()` wraps the owner's factory in Hilt's, which needs an activity that is a Hilt component holder.
 * This one answers with an empty set of Hilt view model keys, so every request falls through to [FakeViewModels].
 */
@SuppressLint("Registered")
class PreviewHiltActivity(base: Context) : ComponentActivity(), GeneratedComponentManager<Any> {
    init {
        attachBaseContext(base)
    }

    override fun generatedComponent(): Any = component

    private companion object {
        val component: Any = run {
            val entryPoint = Class.forName("dagger.hilt.android.internal.lifecycle.HiltViewModelFactory\$ActivityCreatorEntryPoint")
            val builder = Proxy.newProxyInstance(
                ViewModelComponentBuilder::class.java.classLoader,
                arrayOf(ViewModelComponentBuilder::class.java),
            ) { _, method, _ -> error("Preview stand-ins never build a Hilt ViewModelComponent (${method.name})") }
            Proxy.newProxyInstance(entryPoint.classLoader, arrayOf(entryPoint, GeneratedComponent::class.java)) { proxy, method, args ->
                when (method.name) {
                    "getViewModelKeys" -> emptyMap<Class<*>, Boolean>()
                    "getViewModelComponentBuilder" -> builder
                    "hashCode" -> System.identityHashCode(proxy)
                    "equals" -> proxy === args?.firstOrNull()
                    "toString" -> "PreviewHiltComponent"
                    else -> error("Unexpected ${method.name}")
                }
            }
        }
    }
}

/** A [ViewModelStoreOwner] whose factory hands out prepared stand-ins instead of Hilt view models. */
class FakeViewModels(private val makers: Map<Class<out ViewModel>, () -> ViewModel>) : ViewModelStoreOwner, HasDefaultViewModelProviderFactory {
    override val viewModelStore = ViewModelStore()

    override val defaultViewModelProviderFactory: ViewModelProvider.Factory = object : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>, extras: CreationExtras): T =
            (makers[modelClass] ?: error("No preview stand-in for ${modelClass.name}")).invoke() as T
    }

    override val defaultViewModelCreationExtras: CreationExtras get() = MutableCreationExtras()
}

private const val PHONE_W = "w411dp"
private const val PHONE = "w411dp-h891dp-xxhdpi"
// ponytail: Play wants the long side at most twice the short side, so 9:16 rather than the 891dp preview phone.
private const val STORE = "w411dp-h731dp-xxhdpi"
private const val STORE_DIR = "store/android"

private val landRings by lazy { parseLandRings(File("src/main/assets/map/land-110m.geojson").readText()) }

/** A point on MapLibre's world square (Web Mercator), 0 to 1 from the top left. */
private fun onWorld(point: GeoPoint): Offset {
    val lat = Math.toRadians(point.lat.coerceIn(-85.0511, 85.0511))
    return Offset(((point.lon + 180) / 360).toFloat(), ((1 - ln(tan(PI / 4 + lat / 2)) / PI) / 2).toFloat())
}

/**
 * MapLibre is a native library and cannot run under Robolectric, so the previews and the store shot draw what
 * [RouteMapStyle] describes themselves: the same bundled land, routes, dots, colours and line widths, with the
 * camera the app starts on (the dots fitted with 12% padding, never smaller than the 512dp world of zoom 0).
 */
private val DrawnRouteMap: @Composable (List<FlownRoute>, List<RouteAirport>, String, Modifier) -> Unit = { routes, airports, _, modifier ->
    val palette = MapPalette.of(dark = MaterialTheme.colorScheme.background.luminance() < 0.5f)
    Canvas(modifier.clipToBounds()) {
        fun color(hex: String) = Color(android.graphics.Color.parseColor(hex))
        fun stroke(width: Float) = Stroke(width.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
        val box = checkNotNull(RouteMapStyle.bounds(airports)) { "the sample has routes" }
        val northWest = onWorld(GeoPoint(box.north, box.west))
        val southEast = onWorld(GeoPoint(box.south, box.east))
        val padding = size.minDimension * 0.12f
        val world = minOf((size.width - 2 * padding) / (southEast.x - northWest.x), (size.height - 2 * padding) / (southEast.y - northWest.y))
            .coerceAtLeast(512.dp.toPx())
        val middle = (northWest + southEast) / 2f
        val halfHeight = size.height / 2 / world
        val origin = center - Offset(middle.x, middle.y.coerceIn(halfHeight, 1 - halfHeight)) * world
        fun Path.line(points: List<GeoPoint>) = points.forEachIndexed { i, point ->
            val at = origin + onWorld(point) * world
            if (i == 0) moveTo(at.x, at.y) else lineTo(at.x, at.y)
        }
        val graticule = Path().apply {
            (-180..180 step 10).forEach { line(listOf(GeoPoint(-80.0, it.toDouble()), GeoPoint(80.0, it.toDouble()))) }
            (-80..80 step 10).forEach { line(listOf(GeoPoint(it.toDouble(), -180.0), GeoPoint(it.toDouble(), 180.0))) }
        }
        val land = Path().apply {
            fillType = PathFillType.EvenOdd
            landRings.forEach { line(it); close() }
        }
        val arcs = routes.map { route -> route.n to Path().apply { routeArc(route.depPoint, route.arrPoint).forEach { line(it) } } }
        drawRect(color(palette.ocean))
        // The world repeats sideways, as in MapLibre.
        for (copy in -1..1) translate(left = copy * world) {
            drawPath(graticule, color(palette.graticule), style = stroke(0.65f))
            drawPath(land, color(palette.land))
            drawPath(land, color(palette.landOutline), style = stroke(0.5f))
            arcs.forEach { (n, arc) -> drawPath(arc, color(palette.route), alpha = RouteMapStyle.routeOpacity(n).toFloat(), style = stroke(1.5f)) }
            airports.forEach { airport ->
                val at = origin + onWorld(airport.point) * world
                val radius = if (airport.count >= RouteMapStyle.BUSY_AIRPORT_VISITS) 3.dp.toPx() else 2.dp.toPx()
                drawCircle(color(palette.airportRing), radius + 1.dp.toPx(), at)
                drawCircle(color(palette.airportFill), radius, at)
            }
        }
    }
}
private val NOW = Instant.parse("2026-11-25T12:10:00Z")

private val del = Airport("DEL", "Indira Gandhi International Airport", "New Delhi", "Asia/Kolkata", 28.5665, 77.1031)
private val bom = Airport("BOM", "Chhatrapati Shivaji Maharaj International Airport", "Mumbai", "Asia/Kolkata", 19.0887, 72.8679)
private val blr = Airport("BLR", "Kempegowda International Airport", "Bengaluru", "Asia/Kolkata", 13.1979, 77.7063)
private val goi = Airport("GOX", "Manohar International Airport", "Goa", "Asia/Kolkata", 15.7300, 73.8600)
private val ccu = Airport("CCU", "Netaji Subhas Chandra Bose International Airport", "Kolkata", "Asia/Kolkata", 22.6547, 88.4467)

private fun flight(
    id: String, carrier: String, number: String, airline: String, date: String, from: Airport, to: Airport,
    status: FlightStatus, schedDep: String, schedArr: String,
    estDep: String? = null, actDep: String? = null, estArr: String? = null, actArr: String? = null,
    depTerminal: String? = null, depGate: String? = null,
) = Flight(
    id = id, carrierIata = carrier, flightNumber = number, flightDate = LocalDate.parse(date),
    depIata = from.iata, arrIata = to.iata, airlineName = airline, status = status,
    schedDep = Instant.parse(schedDep), estDep = estDep?.let(Instant::parse), actDep = actDep?.let(Instant::parse),
    depTerminal = depTerminal, depGate = depGate, depCheckin = null,
    schedArr = Instant.parse(schedArr), estArr = estArr?.let(Instant::parse), actArr = actArr?.let(Instant::parse),
    arrTerminal = null, arrGate = null, baggageBelt = null,
    aircraftModel = "Airbus A320neo", aircraftReg = null, delayReason = null,
    live = null, lastPolledAt = NOW, updatedAt = NOW,
    depAirport = from, arrAirport = to, inboundFlightId = null, prediction = null, hasProInsight = false,
)

private val delayedFlight = flight(
    "preview-delayed", "6E", "2341", "IndiGo", "2026-11-25", del, bom, FlightStatus.CHECK_IN,
    "2026-11-25T12:55:00Z", "2026-11-25T15:10:00Z", estDep = "2026-11-25T13:20:00Z", estArr = "2026-11-25T15:35:00Z",
    depTerminal = "1", depGate = "42B",
)

private val searchLeg = flight(
    "search-6e2341", "6E", "2341", "IndiGo", "2026-11-27", del, bom, FlightStatus.SCHEDULED,
    "2026-11-27T12:55:00Z", "2026-11-27T15:10:00Z", depTerminal = "1",
)

private val friendFlights = listOf(
    FriendFlight(
        "f1", "Asha Iyer",
        flight(
            "friend-1", "QP", "1104", "Akasa Air", "2026-11-25", bom, goi, FlightStatus.EN_ROUTE,
            "2026-11-25T11:30:00Z", "2026-11-25T12:40:00Z", actDep = "2026-11-25T11:41:00Z", estArr = "2026-11-25T12:47:00Z",
        ),
    ),
    FriendFlight(
        "f2", "Rohan (Papa)",
        flight(
            "friend-2", "AI", "763", "Air India", "2026-11-25", ccu, del, FlightStatus.SCHEDULED,
            "2026-11-25T14:15:00Z", "2026-11-25T16:40:00Z", depTerminal = "2",
        ),
    ),
)

private fun addFlightState() = AddFlightUiState(
    date = LocalDate(2026, 11, 27),
    today = LocalDate(2026, 11, 25),
    firstSelectableDate = LocalDate(2026, 11, 24),
    lastSelectableDate = LocalDate(2027, 11, 25),
)

/** The spec's example answers (8.2 and 8.3), with the old stats sections filled from [samplePassport]. */
private val sampleAirTime: AirTime = parseAirTime(AirTimeFixtures.airTime, 2026).let { parsed ->
    parsed.copy(
        core = samplePassport(PassportScope.ALL).copy(
            flights = parsed.core.flights, distanceKm = parsed.core.distanceKm, airborneMinutes = parsed.core.airborneMinutes,
            countries = parsed.core.countries,
        ),
    )
}

private val samplePastFlights = parsePastFlights(AirTimeFixtures.pastFlights)

private fun AirTime.forYear(year: Int) = copy(core = core.copy(scope = PassportScope.YEAR, year = year))

private fun samplePassport(scope: PassportScope) = Passport(
    scope = scope,
    year = 2026,
    proLimited = false,
    flights = 23,
    distanceKm = 31_480,
    airborneMinutes = 2_870,
    airports = listOf(
        CountedAirport("DEL", 14), CountedAirport("BOM", 9), CountedAirport("BLR", 7),
        CountedAirport("DXB", 4), CountedAirport("GOX", 3), CountedAirport("CCU", 2),
    ),
    countries = listOf("IN", "AE", "SG"),
    airlines = listOf(
        CountedAirline("6E", "IndiGo", 11), CountedAirline("AI", "Air India", 6),
        CountedAirline("EK", "Emirates", 4), CountedAirline("QP", "Akasa Air", 2),
    ),
    aircraft = listOf(CountedAircraft("Airbus A320neo", 9), CountedAircraft("Airbus A321neo", 7), CountedAircraft("Boeing 777-300ER", 4)),
    longest = LongestFlight(null, "SQ", "403", "DEL", "SIN", 4_150),
    topRoute = TopRoute("DEL", "BOM", 6),
    delay = DelayStats(totalMin = 412, onTimePct = 68, worst = WorstDelay("6E", "2341", 145)),
    co2Kg = 3_940,
    co2Method = "distance_economy",
    byMonth = listOf(
        MonthCount("2026-01", 2), MonthCount("2026-02", 1), MonthCount("2026-03", 3), MonthCount("2026-04", 2),
        MonthCount("2026-05", 4), MonthCount("2026-06", 1), MonthCount("2026-07", 0), MonthCount("2026-08", 2),
        MonthCount("2026-09", 1), MonthCount("2026-10", 3), MonthCount("2026-11", 4),
    ),
    firstFlightDate = "2026-01-06",
)

private val PRO = ProState(
    isPro = true,
    proUntil = Instant.parse("2027-11-25T00:00:00Z"),
    source = ProSource.SUBSCRIPTION,
    confirmedByServer = true,
    trialFlightId = null,
    subscriptionActive = true,
)
