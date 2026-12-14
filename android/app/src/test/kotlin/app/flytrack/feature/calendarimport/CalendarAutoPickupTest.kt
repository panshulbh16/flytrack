package app.flytrack.feature.calendarimport

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import app.flytrack.feature.addflight.HomeTimeZone
import app.flytrack.feature.airports.AirportCatalog
import app.flytrack.feature.airports.AirportList
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeFlightRepository
import app.flytrack.testing.TestData
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.DatePeriod
import kotlinx.datetime.LocalDate
import kotlinx.datetime.plus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

/** Section 6: when auto-pickup runs, what counts as new, the banner and the store. */
class CalendarAutoPickupTest {
    @get:Rule val folder = TemporaryFolder()

    private val today = LocalDate.parse("2026-12-01")
    private val now = Instant.parse("2026-12-01T04:30:00Z").epochSeconds

    // ---- calendarAutoScanDue ----------------------------------------------------------------------

    @Test
    fun `due at most every 12 hours, with the switch on and the permission granted`() {
        assertTrue(calendarAutoScanDue(true, true, null, now))
        assertFalse(calendarAutoScanDue(false, true, null, now))
        assertFalse(calendarAutoScanDue(true, false, null, now))
        assertFalse(calendarAutoScanDue(true, true, now - 12 * 3600 + 60, now))
        assertTrue(calendarAutoScanDue(true, true, now - 12 * 3600, now))
        // A clock set back (last scan "in the future") does not block it.
        assertTrue(calendarAutoScanDue(true, true, now + 3600, now))
    }

    // ---- newness ----------------------------------------------------------------------------------

    private fun find(id: String, number: String, date: LocalDate = LocalDate.parse("2026-12-12"), kind: FindKind = FindKind.UPCOMING) = CalendarFind(
        id = id, kind = kind, flight = "6E $number", carrier = "6E", number = number,
        from = CalendarFlightParserTest.catalog["DEL"], to = CalendarFlightParserTest.catalog["BOM"],
        date = date, dateInherited = false, departTime = "06:00", issues = emptyList(), leg = null, legCount = null,
        confidence = FindConfidence.CONFIDENT, state = FindState.NEW, selected = true, action = FindAction.ByNumber("6E $number", date),
    )

    @Test
    fun `only upcoming confident new numbered finds can be new`() {
        val finds = listOf(
            find("a", "1"),
            find("b", "2").copy(confidence = FindConfidence.UNSURE),
            find("c", "3").copy(state = FindState.TRACKED),
            find("d", "4", LocalDate.parse("2026-11-01"), FindKind.PAST),
            find("e", "5").copy(carrier = null, number = null, flight = null, confidence = FindConfidence.NEEDS_DETAILS),
        )
        assertEquals(listOf("a"), newCalendarFinds(finds, CalendarPickupState()).map { it.id })
    }

    @Test
    fun `a find seen by id or by key is not new again`() {
        val seen = CalendarPickupState(seen = listOf(PickupEntry("a", "n:6E1:2026-12-12", LocalDate.parse("2026-12-12"))))
        // Same event id.
        assertTrue(newCalendarFinds(listOf(find("a", "9")), seen).isEmpty())
        // Event edited (new id) but the same flight.
        assertTrue(newCalendarFinds(listOf(find("a-moved", "1")), seen).isEmpty())
        assertEquals(1, newCalendarFinds(listOf(find("z", "7")), seen).size)
    }

    @Test
    fun `an auto scan adds new finds to pending and seen once`() {
        val first = CalendarPickupState().withAutoScan(listOf(find("a", "1"), find("b", "2")), now)
        assertEquals(listOf("a", "b"), first.pending.map { it.id })
        assertEquals(2, first.seen.size)
        assertEquals(now, first.lastScanAt)
        assertEquals("n:6E1:2026-12-12", first.pending[0].key)
        assertEquals("DEL", first.pending[0].fromIata)
        val second = first.withAutoScan(listOf(find("a", "1"), find("b", "2")), now + 1)
        assertEquals(2, second.pending.size)
        assertEquals(2, second.seen.size)
    }

    @Test
    fun `dismissed never comes back`() {
        val state = CalendarPickupState().withAutoScan(listOf(find("a", "1")), now)
        val dismissed = state.dismiss(state.pending)
        assertTrue(dismissed.pending.isEmpty())
        // Even with "seen" forgotten, the dismissed list keeps it out (by id and by key).
        val forgotten = dismissed.copy(seen = emptyList())
        assertTrue(forgotten.withAutoScan(listOf(find("a", "1")), now).pending.isEmpty())
        assertTrue(forgotten.withAutoScan(listOf(find("other-id", "1")), now).pending.isEmpty())
    }

    @Test
    fun `a full scan marks everything seen and clears pending entries it lists`() {
        val state = CalendarPickupState().withAutoScan(listOf(find("a", "1"), find("b", "2")), now)
        val after = state.withFullScan(listOf(find("a-new-id", "1"), find("c", "3")), now + 10)
        assertEquals(listOf("b"), after.pending.map { it.id })
        assertTrue(after.seen.any { it.id == "c" })
        assertTrue(newCalendarFinds(listOf(find("c", "3")), after).isEmpty())
    }

    @Test
    fun `prune drops old entries and caps the lists`() {
        val old = LocalDate.parse("2026-11-28")
        val keep = LocalDate.parse("2026-11-29")
        val many = (0 until 2_100).map { PickupEntry("s$it", "k$it", today.plus(DatePeriod(days = it % 300))) }
        val pending = (0 until 25).map { i ->
            PendingFind("p$i", "n:6E$i:x", "6E $i", "6E", "$i", "DEL", "BOM", today.plus(DatePeriod(days = i)), null)
        }
        val state = CalendarPickupState(
            seen = many + PickupEntry("old", "old", old) + PickupEntry("keep", "keep", keep),
            dismissed = listOf(PickupEntry("d-old", "d", old), PickupEntry("d-keep", "d2", keep)),
            pending = pending,
        ).pruned(today)
        assertEquals(MAX_SEEN, state.seen.size)
        assertTrue(state.seen.none { it.id == "old" })
        assertEquals(listOf("d-keep"), state.dismissed.map { it.id })
        assertEquals(MAX_PENDING, state.pending.size)
        // Pending finds are upcoming flights: the soonest 20 stay, the furthest away are dropped.
        assertEquals(today, state.pending.minOf { it.date })
        assertEquals(today.plus(DatePeriod(days = 19)), state.pending.maxOf { it.date })
    }

    // ---- banner -----------------------------------------------------------------------------------

    @Test
    fun `the banner hides past days and flights tracked another way`() {
        val state = CalendarPickupState().withAutoScan(listOf(find("a", "2341"), find("b", "2"), find("c", "3", LocalDate.parse("2026-12-05"))), now)
        val tracked = TestData.flight(flightDate = LocalDate.parse("2026-12-12")) // 6E 2341
        assertEquals(listOf("c", "b"), visibleBannerEntries(state.pending, today, listOf(tracked)).map { it.id }.sortedDescending())
        assertEquals(listOf("a", "b"), visibleBannerEntries(state.pending, LocalDate.parse("2026-12-06"), emptyList()).map { it.id }.sorted())
    }

    // ---- store ------------------------------------------------------------------------------------

    @Test
    fun `the DataStore keeps the state and a wipe goes back to the defaults`() = runBlocking {
        val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        try {
            val store = DataStoreCalendarImportStore(PreferenceDataStoreFactory.create(scope = scope) { folder.newFile("calendar_import.preferences_pb") })
            assertEquals(CalendarPickupState(), store.state.first())
            store.update(today) { it.copy(autoPickup = false, promoDone = true).withAutoScan(listOf(find("a", "1")), now) }
            val saved = store.state.first()
            assertFalse(saved.autoPickup)
            assertTrue(saved.promoDone)
            assertEquals(listOf("a"), saved.pending.map { it.id })
            assertEquals(LocalDate.parse("2026-12-12"), saved.pending.single().date)
            store.clear()
            val wiped = store.state.first()
            assertTrue(wiped.autoPickup)
            assertFalse(wiped.promoDone)
            assertTrue(wiped.pending.isEmpty())
            assertNull(wiped.lastScanAt)
        } finally {
            scope.cancel()
        }
    }

    // ---- the foreground hook ----------------------------------------------------------------------

    private class Calendar(var granted: Boolean, val events: List<CalendarEvent>, val readable: Boolean = true) : DeviceCalendar {
        var reads = 0
        override fun hasPermission(): Boolean = granted
        override suspend fun events(from: Instant, to: Instant, limit: Int, newestFirst: Boolean): DeviceCalendarResult {
            // One scan reads the part ahead of now first (and the part before now, newest first, second).
            if (!newestFirst) reads++
            if (!readable) return DeviceCalendarResult.Unavailable
            return DeviceCalendarResult.Events(events, truncated = false)
        }
    }

    @Test
    fun `the foreground hook scans quietly at most every 12 hours`() = runTest {
        val clock = FakeClock(Instant.parse("2026-12-01T04:30:00Z"))
        val calendar = Calendar(
            granted = true,
            events = listOf(
                CalendarEvent(id = "e1", summary = "6E 2341 DEL → BOM", start = EventTime(dateTime = "2026-12-12T06:00:00+05:30"), end = EventTime(dateTime = "2026-12-12T08:00:00+05:30")),
                // Past events are outside the auto window.
                CalendarEvent(id = "e0", summary = "6E 99 DEL → BOM", start = EventTime(dateTime = "2026-10-12T06:00:00+05:30"), end = EventTime(dateTime = "2026-10-12T08:00:00+05:30")),
            ),
        )
        val catalog = object : AirportCatalog {
            override suspend fun load(): AirportList = CalendarFlightParserTest.catalog
        }
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scanner = CalendarScanner(calendar, catalog, FakeFlightRepository(), clock, HomeTimeZone { "Asia/Kolkata" }, UnconfinedTestDispatcher(testScheduler))
        val store = InMemoryCalendarImportStore()
        val pickup = CalendarAutoPickup(scanner, store, flights, clock, CoroutineScope(dispatcher))

        pickup.onForeground()
        advanceUntilIdle()
        assertEquals(1, calendar.reads)
        assertEquals(listOf("device:e1"), store.current.pending.map { it.id })

        clock.advance(11.hours + 59.minutes)
        pickup.onForeground()
        advanceUntilIdle()
        assertEquals(1, calendar.reads)

        clock.advance(1.minutes)
        pickup.onForeground()
        advanceUntilIdle()
        assertEquals(2, calendar.reads)
        assertEquals(1, store.current.pending.size)

        store.update(today) { it.copy(autoPickup = false, lastAutoScanAt = null) }
        pickup.onForeground()
        advanceUntilIdle()
        assertEquals(2, calendar.reads)
    }

    // ---- Re-fetch (scanNow) -----------------------------------------------------------------------

    private val store = InMemoryCalendarImportStore()
    private val flights = FakeFlightRepository()
    private val booked = LocalDate.parse("2026-12-12")

    private fun TestScope.pickup(
        calendar: DeviceCalendar = Calendar(
            granted = true,
            events = listOf(
                CalendarEvent(id = "e1", summary = "6E 2341 DEL → BOM", start = EventTime(dateTime = "2026-12-12T06:00:00+05:30"), end = EventTime(dateTime = "2026-12-12T08:00:00+05:30")),
            ),
        ),
    ): CalendarAutoPickup {
        val catalog = object : AirportCatalog {
            override suspend fun load(): AirportList = CalendarFlightParserTest.catalog
        }
        val clock = FakeClock(Instant.parse("2026-12-01T04:30:00Z"))
        val scanner = CalendarScanner(calendar, catalog, flights, clock, HomeTimeZone { "Asia/Kolkata" }, UnconfinedTestDispatcher(testScheduler))
        return CalendarAutoPickup(scanner, store, flights, clock, CoroutineScope(StandardTestDispatcher(testScheduler)))
    }

    /** "Find my flights" listed the booked flight and the user did not add it. */
    private suspend fun listOnce() {
        store.update(today) { it.withFullScan(listOf(find("device:e1", "2341")), now) }
        assertEquals(1, store.current.seen.size)
    }

    @Test
    fun `re-fetch offers a flight that was listed but not added`() = runTest {
        listOnce()
        assertEquals(1, pickup().scanNow())
        assertEquals(listOf("6E 2341"), store.current.pending.map { it.flight })
        assertEquals(1, store.current.seen.size)
    }

    @Test
    fun `the quiet scan does not offer a listed flight again`() = runTest {
        listOnce()
        pickup().onForeground()
        advanceUntilIdle()
        assertEquals("the scan ran", now, store.current.lastAutoScanAt)
        assertTrue(store.current.pending.isEmpty())
    }

    @Test
    fun `re-fetch twice keeps one entry and still counts it`() = runTest {
        val pickup = pickup()
        assertEquals(1, pickup.scanNow())
        assertEquals("still waiting on the banner", 1, pickup.scanNow())
        assertEquals(1, store.current.pending.size)
        assertEquals(1, store.current.seen.size)
    }

    @Test
    fun `re-fetch does not offer again an event whose flight number changed while it waits`() {
        val waiting = CalendarPickupState().withAutoScan(listOf(find("a", "1")), now)
        assertTrue(newCalendarFinds(listOf(find("a", "9")), waiting, manual = true).isEmpty())
    }

    @Test
    fun `re-fetch never offers a dismissed flight`() = runTest {
        val pickup = pickup()
        pickup.scanNow()
        store.update(today) { it.dismiss(it.pending) }
        assertEquals(0, pickup.scanNow())
        assertTrue(store.current.pending.isEmpty())
    }

    @Test
    fun `re-fetch does not count a waiting flight that was tracked another way`() = runTest {
        val pickup = pickup()
        pickup.scanNow()
        flights.setTracked(TestData.tracked(flight = TestData.flight(flightDate = booked))) // 6E 2341
        assertEquals(0, pickup.scanNow())
    }

    @Test
    fun `no scan offers an archived flight`() = runTest {
        flights.setTracked(
            TestData.tracked(flight = TestData.flight(flightDate = booked), tracking = TestData.tracking(archivedAt = TestData.NOW)),
        )
        pickup().onForeground()
        advanceUntilIdle()
        assertTrue(store.current.pending.isEmpty())
        assertEquals(0, pickup().scanNow())
        assertTrue(store.current.pending.isEmpty())
    }

    @Test
    fun `re-fetch says when the calendar could not be read`() = runTest {
        assertNull(pickup(Calendar(granted = true, events = emptyList(), readable = false)).scanNow())
    }

    @Test
    fun `sign-out clears the in-memory store too`() = runTest {
        val store = InMemoryCalendarImportStore(CalendarPickupState(autoPickup = false, promoDone = true))
        store.clear()
        assertEquals(CalendarPickupState(), store.current)
    }
}
