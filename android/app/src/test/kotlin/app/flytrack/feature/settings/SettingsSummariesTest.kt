package app.flytrack.feature.settings

import app.flytrack.feature.flights.presentation.AlertGroup
import app.flytrack.feature.flights.presentation.AlertJourney
import app.flytrack.feature.flights.presentation.AlertToggleUiModel
import app.flytrack.feature.flights.presentation.byJourney
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** docs/UI_LIVELY_SPEC.md 7.3 / 7.4 and section 9, cases G1-G3. */
class SettingsSummariesTest {
    @Test
    fun `G1 every alert group belongs to exactly one journey, journeys in order`() {
        assertEquals(
            listOf(AlertJourney.BEFORE_YOU_FLY, AlertJourney.IN_THE_AIR, AlertJourney.AFTER_LANDING, AlertJourney.DISRUPTIONS, AlertJourney.PRO),
            AlertJourney.entries.toList(),
        )
        val grouped = AlertGroup.entries.map { AlertToggleUiModel(it, enabled = true) }.byJourney()
        assertEquals(AlertJourney.entries.toList(), grouped.map { it.first })
        assertEquals(AlertGroup.entries.toSet(), grouped.flatMap { it.second }.map { it.group }.toSet())
        assertEquals(AlertGroup.entries.size, grouped.sumOf { it.second.size })
        assertEquals(
            listOf(AlertGroup.CHECK_IN, AlertGroup.GATE, AlertGroup.BOARDING, AlertGroup.DELAYS),
            grouped.first { it.first == AlertJourney.BEFORE_YOU_FLY }.second.map { it.group },
        )
        AlertGroup.entries.forEach { group ->
            assertEquals(listOf(group.journey), AlertJourney.entries.filter { group in it.groups })
        }
        assertEquals(listOf(AlertGroup.BAGGAGE), grouped.first { it.first == AlertJourney.AFTER_LANDING }.second.map { it.group })
        assertTrue("belt alerts are critical", AlertGroup.BAGGAGE.alwaysSounds)
    }

    @Test
    fun `G2 alerts summary`() {
        assertEquals(AlertsSummary.On(8, 11, "23:00" to "07:00"), alertsSummary(8, 11, "23:00", "07:00", notificationsOff = false))
        assertEquals(AlertsSummary.Off, alertsSummary(8, 11, "23:00", "07:00", notificationsOff = true))
        assertEquals(AlertsSummary.On(8, 11, null), alertsSummary(8, 11, null, null, notificationsOff = false))
    }

    @Test
    fun `G3 imports summary lists the connected sources in order`() {
        assertEquals(listOf(ImportSource.CALENDAR, ImportSource.TRIPIT), importsSummary(true, false, true, false))
        assertEquals(emptyList<ImportSource>(), importsSummary(false, false, false, false))
    }

    @Test
    fun `account plan badge and page routes`() {
        assertEquals(PlanBadge.PRO, accountSummary(true))
        assertEquals(PlanBadge.FREE, accountSummary(false))
        SettingsPageKind.entries.forEach { assertEquals(it, SettingsPageKind.fromRoute(it.route)) }
    }
}
