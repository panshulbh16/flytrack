package app.flytrack.feature.calendarimport

import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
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
        compose.onNodeWithText("UPCOMING").assertExists()
        compose.onNodeWithText("PAST · FOR YOUR PASSPORT").assertExists()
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
    fun `the finish state shows the counts and the Passport teaser`() {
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
        compose.onNodeWithText("1 flight added to your Passport").assertExists()
        compose.onNodeWithText("1 flight needs a quick pick").assertExists()
        compose.onNodeWithText("Review the rest").assertExists()
        compose.waitForIdle()
        compose.onNodeWithText("47 flights · 82,000 km · 19 airports").assertExists()
    }
}
