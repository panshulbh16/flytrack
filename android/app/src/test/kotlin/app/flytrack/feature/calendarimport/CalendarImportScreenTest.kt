package app.flytrack.feature.calendarimport

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.feature.billing.ui.PaywallLauncher
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.datetime.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The results screen renders for everyone: no Pro state is provided (calendar import is free). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w411dp-h891dp-xxhdpi")
class CalendarImportScreenTest {
    @get:Rule val compose = createComposeRule()

    private fun find(id: String, number: String, date: String, kind: FindKind, selected: Boolean = true) = CalendarFind(
        id = id, kind = kind, flight = "6E $number", carrier = "6E", number = number,
        from = CalendarFlightParserTest.catalog["DEL"], to = CalendarFlightParserTest.catalog["BOM"],
        date = LocalDate.parse(date), dateInherited = false, departTime = "06:00", issues = emptyList(), leg = null, legCount = null,
        confidence = FindConfidence.CONFIDENT, state = FindState.NEW, selected = selected,
        action = FindAction.ByNumber("6E $number", LocalDate.parse(date)),
    )

    @Test
    fun `results show the summary, both sections and one primary button`() {
        var added = 0
        val state = CalendarImportState.Results(
            upcoming = listOf(find("u", "2341", "2026-12-12", FindKind.UPCOMING)),
            past = listOf(find("p1", "101", "2026-03-03", FindKind.PAST), find("p2", "102", "2026-02-03", FindKind.PAST)),
            eventsRead = 40,
            truncated = false,
        )
        compose.setContent {
            FlyTrackTheme(darkTheme = false) {
                CalendarImportScreen(
                    state = state, onScan = {}, onOpenAppSettings = {}, onToggle = {}, onSelectAll = { _, _ -> },
                    onAdd = { added++ }, onStop = {}, onOpen = {}, onOpenPassport = {}, onDone = {}, onReviewRest = {}, onBack = {},
                )
            }
        }
        compose.onNodeWithText("We found 1 upcoming flight and 2 past flights").assertExists()
        compose.onNodeWithText("Upcoming").assertExists()
        compose.onNodeWithText("Past · for your Air Time").assertExists()
        compose.onNodeWithText("Add all (3)").assertIsEnabled().performClick()
        assertEquals(1, added)
    }

    @Test
    fun `nothing selected disables the button`() {
        val state = CalendarImportState.Results(
            upcoming = listOf(find("u", "2341", "2026-12-12", FindKind.UPCOMING, selected = false)),
            past = emptyList(),
            eventsRead = 3,
            truncated = false,
        )
        compose.setContent {
            FlyTrackTheme(darkTheme = false) {
                CalendarImportScreen(
                    state = state, onScan = {}, onOpenAppSettings = {}, onToggle = {}, onSelectAll = { _, _ -> },
                    onAdd = {}, onStop = {}, onOpen = {}, onOpenPassport = {}, onDone = {}, onReviewRest = {}, onBack = {},
                )
            }
        }
        compose.onNodeWithText("We found 1 upcoming flight").assertExists()
        compose.onNodeWithText("Choose flights to add").assertIsNotEnabled()
    }

    @Test
    fun `the finish state shows the counts and the Air Time teaser`() {
        val state = CalendarImportState.Results(
            upcoming = emptyList(),
            past = listOf(find("p1", "101", "2026-03-03", FindKind.PAST)),
            eventsRead = 3,
            truncated = false,
            finish = FinishState(FinishCounts(tracked = 2, added = 1, pick = 1, retry = 0), PassportTeaser(47, 82_000, 19)),
        )
        compose.setContent {
            FlyTrackTheme(darkTheme = false) {
                CalendarImportScreen(
                    state = state, onScan = {}, onOpenAppSettings = {}, onToggle = {}, onSelectAll = { _, _ -> },
                    onAdd = {}, onStop = {}, onOpen = {}, onOpenPassport = {}, onDone = {}, onReviewRest = {}, onBack = {},
                )
            }
        }
        compose.onNodeWithText("You're all set!").assertExists()
        compose.onNodeWithText("Tracking 2 new flights").assertExists()
        compose.onNodeWithText("1 flight added to your Air Time").assertExists()
        compose.onNodeWithText("1 flight needs a quick pick").assertExists()
        compose.onNodeWithText("Review the rest").assertExists()
        compose.waitForIdle()
        compose.onNodeWithText("47 flights · 82,000 km · 19 airports").assertExists()
    }

    private fun finishWaiting(crew: Boolean, onPaywall: () -> Unit) {
        val state = CalendarImportState.Results(
            upcoming = listOf(find("u3", "2343", "2026-12-12", FindKind.UPCOMING), find("u4", "2344", "2026-12-13", FindKind.UPCOMING)),
            past = emptyList(),
            eventsRead = 4,
            truncated = false,
            finish = FinishState(FinishCounts(tracked = 2, added = 0, pick = 0, retry = 0, needsPro = 2), null, moreLeft = true),
        )
        compose.setContent {
            CompositionLocalProvider(LocalUpsellsHidden provides crew, LocalPaywallLauncher provides PaywallLauncher(onPaywall)) {
                FlyTrackTheme(darkTheme = false) {
                    CalendarImportScreen(
                        state = state, onScan = {}, onOpenAppSettings = {}, onToggle = {}, onSelectAll = { _, _ -> },
                        onAdd = {}, onStop = {}, onOpen = {}, onOpenPassport = {}, onDone = {}, onReviewRest = {}, onBack = {},
                    )
                }
            }
        }
    }

    @Test
    fun `the free limit ends the run with an upsell that opens the paywall`() {
        var paywall = 0
        finishWaiting(crew = false) { paywall++ }
        compose.onNodeWithText("Tracking 2 new flights").assertExists()
        compose.onNodeWithText("2 flights not tracked yet").assertExists()
        compose.onNodeWithText(
            "The free plan tracks 5 upcoming flights at a time, so we stopped there. Go Pro to track the rest now, or come back when a flight lands.",
        ).assertExists()
        compose.onNodeWithText("Review the rest").assertExists()
        compose.onNodeWithText("2 flights couldn't be added yet").assertDoesNotExist()
        compose.onNodeWithText("See Pro plans").performClick()
        assertEquals(1, paywall)
    }

    @Test
    fun `crew mode shows no free-limit upsell`() {
        finishWaiting(crew = true) {}
        compose.onNodeWithText("Tracking 2 new flights").assertExists()
        compose.onNodeWithText("2 flights not tracked yet").assertDoesNotExist()
        compose.onNodeWithText("See Pro plans").assertDoesNotExist()
        // The waiting rows are still accounted for, without mentioning Pro.
        compose.onNodeWithText("2 flights couldn't be added yet").assertExists()
    }

    @Test
    fun `a NEEDS_PRO row says the free plan is full, in crew mode the stop-tracking text`() {
        val rows = listOf(find("u1", "2341", "2026-12-12", FindKind.UPCOMING))
        val state = CalendarImportState.Results(
            upcoming = rows, past = emptyList(), eventsRead = 1, truncated = false,
            statuses = mapOf("u1" to RowStatus.NEEDS_PRO),
        )
        var crew by mutableStateOf(false)
        compose.setContent {
            CompositionLocalProvider(LocalUpsellsHidden provides crew) {
                FlyTrackTheme(darkTheme = false) {
                    CalendarImportScreen(
                        state = state, onScan = {}, onOpenAppSettings = {}, onToggle = {}, onSelectAll = { _, _ -> },
                        onAdd = {}, onStop = {}, onOpen = {}, onOpenPassport = {}, onDone = {}, onReviewRest = {}, onBack = {},
                    )
                }
            }
        }
        compose.onNodeWithText("Free plan is full. Go Pro to track this one.").assertExists()
        crew = true
        compose.waitForIdle()
        compose.onNodeWithText("Free plan is full. Go Pro to track this one.").assertDoesNotExist()
        compose.onNodeWithText("You're tracking the most flights allowed. Stop tracking one first.").assertExists()
    }
}
