package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.FlightPhase
import app.flytrack.feature.flights.presentation.DetailSection.AIRPORT_HEALTH
import app.flytrack.feature.flights.presentation.DetailSection.AIRPORT_LINKS
import app.flytrack.feature.flights.presentation.DetailSection.ALERTS
import app.flytrack.feature.flights.presentation.DetailSection.ARRIVAL
import app.flytrack.feature.flights.presentation.DetailSection.CHECKIN
import app.flytrack.feature.flights.presentation.DetailSection.INSIGHTS
import app.flytrack.feature.flights.presentation.DetailSection.LEGS
import app.flytrack.feature.flights.presentation.DetailSection.MAP
import app.flytrack.feature.flights.presentation.DetailSection.PREPARE
import app.flytrack.feature.flights.presentation.DetailSection.STATUS
import app.flytrack.feature.flights.presentation.DetailSection.TIMELINE
import app.flytrack.feature.flights.presentation.DetailSection.YOUR_TRIP
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** docs/UI_LIVELY_SPEC.md 7.1 and section 9, cases L1-L3. */
class DetailSectionsTest {
    @Test
    fun `L1 upcoming`() {
        assertEquals(
            listOf(STATUS, CHECKIN, TIMELINE, LEGS, PREPARE, AIRPORT_HEALTH, MAP, AIRPORT_LINKS, INSIGHTS, YOUR_TRIP, ALERTS),
            detailSectionOrder(FlightPhase.UPCOMING, arrivalActive = false, isCancelled = false),
        )
        assertEquals(
            detailSectionOrder(FlightPhase.UPCOMING, false, false),
            detailSectionOrder(FlightPhase.CHECK_IN, false, false),
        )
    }

    @Test
    fun `L2 the arrival moment comes first`() {
        assertEquals(listOf(ARRIVAL, STATUS, TIMELINE), detailSectionOrder(FlightPhase.LANDED, arrivalActive = true, isCancelled = false).take(3))
    }

    @Test
    fun `L3 cancelled`() {
        assertEquals(listOf(STATUS, TIMELINE, LEGS, YOUR_TRIP, ALERTS), detailSectionOrder(FlightPhase.CANCELLED, arrivalActive = false, isCancelled = true))
    }

    @Test
    fun `other phases follow the table`() {
        assertEquals(
            listOf(STATUS, PREPARE, MAP, TIMELINE, LEGS, AIRPORT_LINKS, INSIGHTS, YOUR_TRIP, ALERTS),
            detailSectionOrder(FlightPhase.IN_AIR, false, false),
        )
        assertEquals(
            listOf(STATUS, TIMELINE, AIRPORT_LINKS, LEGS, AIRPORT_HEALTH, MAP, INSIGHTS, YOUR_TRIP, ALERTS),
            detailSectionOrder(FlightPhase.BOARDING, false, false),
        )
        assertEquals(listOf(STATUS, TIMELINE, LEGS, MAP, YOUR_TRIP, INSIGHTS, ALERTS), detailSectionOrder(FlightPhase.LANDED, false, false))
    }

    @Test
    fun `no section appears twice`() {
        FlightPhase.entries.forEach { phase ->
            listOf(true, false).forEach { arrival ->
                val order = detailSectionOrder(phase, arrival, phase == FlightPhase.CANCELLED)
                assertTrue("$phase $arrival", order.size == order.toSet().size)
            }
        }
    }
}
