package app.flytrack.feature.flights.presentation

import app.flytrack.core.model.FlightStatus
import app.flytrack.testing.TestData
import org.junit.Assert.assertEquals
import org.junit.Test
import kotlin.time.Instant

/** docs/UI_LIVELY_SPEC.md section 9, cases A1-A7 (same cases as iOS UILivelyTests). */
class ArrivalMomentTest {
    private fun at(s: String) = Instant.parse(s)
    private val landed = at("2026-12-12T07:52:00Z")
    private val onBlock = at("2026-12-12T07:58:00Z")

    private fun inputs(
        landedAt: Instant? = landed,
        onBlockAt: Instant? = null,
        atGate: Boolean = false,
        belt: String? = null,
        beltIsNew: Boolean = false,
        terminal: String? = null,
        excluded: Boolean = false,
    ) = ArrivalInputs(landedAt, onBlockAt, atGate, belt, beltIsNew, terminal, excluded)

    @Test
    fun `A1 landed, not at the gate, no belt is taxiing`() {
        assertEquals(ArrivalMoment.Taxiing(landed), arrivalMoment(inputs(), at("2026-12-12T08:00:00Z")))
    }

    @Test
    fun `A2 at the gate, bags expected ten minutes after on-block`() {
        assertEquals(
            ArrivalMoment.AwaitingBelt(landed, at("2026-12-12T08:08:00Z")),
            arrivalMoment(inputs(onBlockAt = onBlock, atGate = true), at("2026-12-12T08:05:00Z")),
        )
    }

    @Test
    fun `A3 the belt is known`() {
        assertEquals(
            ArrivalMoment.Belt("7", terminal = "1", isNew = true, landedAt = landed),
            arrivalMoment(inputs(onBlockAt = onBlock, atGate = true, belt = "7", beltIsNew = true, terminal = "1"), at("2026-12-12T08:05:00Z")),
        )
    }

    @Test
    fun `A4 the moment ends 45 minutes after on-block`() {
        assertEquals(
            ArrivalMoment.None,
            arrivalMoment(inputs(onBlockAt = onBlock, atGate = true, belt = "7", beltIsNew = true, terminal = "1"), at("2026-12-12T08:43:00Z")),
        )
    }

    @Test
    fun `A5 without on-block it ends 60 minutes after landing`() {
        val input = inputs(belt = "7")
        assertEquals(ArrivalMoment.Belt("7", null, false, landed), arrivalMoment(input, at("2026-12-12T08:51:00Z")))
        assertEquals(ArrivalMoment.None, arrivalMoment(input, at("2026-12-12T08:52:00Z")))
    }

    @Test
    fun `A6 a diverted flight has no arrival moment`() {
        assertEquals(ArrivalMoment.None, arrivalMoment(inputs(excluded = true), at("2026-12-12T08:00:00Z")))
    }

    @Test
    fun `before touchdown there is no arrival moment`() {
        assertEquals(ArrivalMoment.None, arrivalMoment(inputs(), at("2026-12-12T07:50:00Z")))
        assertEquals(ArrivalMoment.None, arrivalMoment(inputs(landedAt = null), at("2026-12-12T08:00:00Z")))
    }

    @Test
    fun `A7 a landed flight without an actual time lands at its estimate`() {
        val flight = TestData.flight(
            status = FlightStatus.LANDED,
            schedArr = at("2026-12-12T07:40:00Z"),
            estArr = at("2026-12-12T07:50:00Z"),
            actArr = null,
        )
        assertEquals(at("2026-12-12T07:50:00Z"), flight.arrivalInputs().landedAt)
    }

    @Test
    fun `the flight extension reads the belt, terminal, gate and the change tracker`() {
        val flight = TestData.flight(status = FlightStatus.ARRIVED, actArr = landed, baggageBelt = " 7 ", arrTerminal = "1")
        val input = flight.arrivalInputs(setOf(FlightField.BAGGAGE_BELT))
        assertEquals(ArrivalInputs(landed, null, atGate = true, belt = "7", beltIsNew = true, arrTerminal = "1", excluded = false), input)
        assertEquals(ArrivalInputs(null, null, false, null, false, "2", excluded = true), TestData.flight(status = FlightStatus.CANCELLED).arrivalInputs())
    }

    @Test
    fun `the card carries the moment`() {
        val flight = TestData.flight(status = FlightStatus.LANDED, actArr = landed, baggageBelt = "7", arrTerminal = "1")
        val card = flight.toCardUiModel(at("2026-12-12T08:00:00Z"), setOf(FlightField.BAGGAGE_BELT))
        assertEquals(ArrivalMoment.Belt("7", "1", true, landed), card.arrivalMoment)
    }
}
