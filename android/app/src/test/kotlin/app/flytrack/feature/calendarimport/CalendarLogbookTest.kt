package app.flytrack.feature.calendarimport

import app.flytrack.core.result.ActionResult
import app.flytrack.data.remote.BackendException
import app.flytrack.testing.FakeAuthRepository
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.LocalDate
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

/** Section 4 and 5.2: what is sent to the logbook, how its answers are read and how past finds are chunked. */
class CalendarLogbookTest {
    private val date = LocalDate.parse("2026-03-12")

    @Test
    fun `the request has only the allowed fields`() {
        val json = logbookRequestJson(
            listOf(
                LogbookLegRequest("6E", "2341", "DEL", "BOM", date, "06:00"),
                LogbookLegRequest(null, null, "BLR", "COK", LocalDate.parse("2026-02-01"), null),
            ),
        )
        val first = json[0].jsonObject
        assertEquals(setOf("carrier", "number", "dep", "arr", "date", "dep_time"), first.keys)
        assertEquals("6E", first["carrier"]!!.jsonPrimitive.content)
        assertEquals("2026-03-12", first["date"]!!.jsonPrimitive.content)
        assertEquals("06:00", first["dep_time"]!!.jsonPrimitive.content)
        val second = json[1].jsonObject
        assertEquals(JsonNull, second["carrier"])
        assertEquals(JsonNull, second["number"])
        assertEquals(JsonNull, second["dep_time"])
    }

    @Test
    fun `results map to row statuses`() {
        val answer = Json.parseToJsonElement(
            """{"inserted":1,"skipped":3,"results":[{"status":"inserted","id":"8b6f"},{"status":"skipped","reason":"duplicate"},
               {"status":"skipped","reason":"tracked"},{"status":"skipped","reason":"unknown_airport"}],"distance_km":1138}""",
        ).jsonObject
        val done = parseAddLegsResult(answer, sent = 5)
        assertEquals(1138, done.distanceKm)
        assertEquals(LogbookLegResult.Inserted("8b6f"), done.results[0])
        assertEquals(
            listOf(RowStatus.ADDED, RowStatus.IN_PASSPORT, RowStatus.IN_PASSPORT, RowStatus.FAILED_PAST, RowStatus.FAILED_PAST),
            done.results.map { it.toRowStatus() },
        )
    }

    private fun pastFind(n: Int) = CalendarFind(
        id = "p$n", kind = FindKind.PAST, flight = "6E $n", carrier = "6E", number = "$n",
        from = CalendarFlightParserTest.catalog["DEL"], to = CalendarFlightParserTest.catalog["BOM"],
        date = date, dateInherited = false, departTime = null, issues = emptyList(), leg = null, legCount = null,
        confidence = FindConfidence.CONFIDENT, state = FindState.NEW, selected = true, action = FindAction.None,
    )

    private class ChunkLogbook(val answers: ArrayDeque<(List<LogbookLegRequest>) -> AddLegsResult>) : LogbookRepository {
        val sizes = mutableListOf<Int>()
        override suspend fun addLegs(legs: List<LogbookLegRequest>): AddLegsResult {
            sizes += legs.size
            return answers.removeFirst()(legs)
        }
        override suspend fun deleteLeg(id: String): ActionResult = ActionResult.Success
        override suspend fun myLogbook(): LogbookResult = LogbookResult.Loaded(Logbook.Empty)
    }

    @Test
    fun `past finds go in calls of at most 200, one after the other`() = runTest {
        val inserted: (List<LogbookLegRequest>) -> AddLegsResult = { legs -> AddLegsResult.Done(legs.map { LogbookLegResult.Inserted("x") }, 10) }
        val offline: (List<LogbookLegRequest>) -> AddLegsResult = { AddLegsResult.Offline }
        val failed: (List<LogbookLegRequest>) -> AddLegsResult = { AddLegsResult.Failed("boom") }
        val logbook = ChunkLogbook(ArrayDeque(listOf(inserted, offline, failed)))
        val statuses = LinkedHashMap<String, RowStatus>()
        val km = CalendarBulkRunner(app.flytrack.testing.FakeFlightRepository(), logbook)
            .addPast((1..450).map(::pastFind)) { id, s -> statuses[id] = s }
        assertEquals(listOf(200, 200, 50), logbook.sizes)
        assertEquals(10, km)
        assertEquals(RowStatus.ADDED, statuses["p1"])
        assertEquals(RowStatus.ADDED, statuses["p200"])
        assertEquals(RowStatus.OFFLINE, statuses["p201"])
        assertEquals(RowStatus.FAILED_PAST, statuses["p450"])
        assertEquals(450, statuses.size)
    }

    @Test
    fun `my_logbook is read with its nulls`() {
        val json = Json.parseToJsonElement(
            """{"legs":[
                {"id":"8b6f","carrier":"6E","number":"2341","flight":"6E 2341","dep":"DEL","arr":"BOM","date":"2026-03-12","dep_time":"06:00","distance_km":1138,"source":"calendar"},
                {"id":"1c2d","carrier":null,"number":null,"flight":null,"dep":"BLR","arr":"COK","date":"2026-02-01","dep_time":null,"distance_km":351,"source":"calendar"},
                {"id":null,"dep":"BLR","arr":"COK","date":"2026-02-01"}
              ],
              "known":{"n":["n:6E2341:2026-03-12"],"r_any":["r:DEL-BOM:2026-03-12","r:BLR-COK:2026-02-01"],"r_unnumbered":["r:BLR-COK:2026-02-01"]}}""",
        ).jsonObject
        val logbook = parseLogbook(json)
        assertEquals(2, logbook.legs.size)
        val numbered = logbook.legs[0]
        assertEquals("6E 2341", numbered.flight)
        assertEquals("06:00", numbered.depTime)
        assertEquals(1138, numbered.distanceKm)
        val unnumbered = logbook.legs[1]
        assertNull(unnumbered.carrier)
        assertNull(unnumbered.flight)
        assertNull(unnumbered.depTime)
        assertEquals("BLR → COK", unnumbered.label())
        assertEquals("6E 2341 · DEL → BOM", numbered.label())
        assertEquals(setOf("n:6E2341:2026-03-12"), logbook.known.n)
        assertEquals(setOf("r:BLR-COK:2026-02-01"), logbook.known.rUnnumbered)
        assertEquals(2, logbook.known.rAny.size)
        assertEquals(Logbook(emptyList(), LogbookKnown.Empty), parseLogbook(JsonObject(emptyMap())))
    }

    private class FakeApi : LogbookApi {
        var error: BackendException? = null
        var sent: JsonArray? = null
        var deleted = true
        override suspend fun addLogbookLegs(legs: JsonArray): JsonObject {
            error?.let { throw it }
            sent = legs
            return Json.parseToJsonElement("""{"inserted":1,"skipped":0,"results":[{"status":"inserted","id":"a"}],"distance_km":5}""").jsonObject
        }
        override suspend fun deleteLogbookLeg(id: String): Boolean {
            error?.let { throw it }
            return deleted
        }
        override suspend fun myLogbook(): JsonObject {
            error?.let { throw it }
            return JsonObject(emptyMap())
        }
    }

    @Test
    fun `the repository maps errors to typed results`() = runTest {
        val api = FakeApi()
        val repo = SupabaseLogbookRepository(api, FakeAuthRepository(), UnconfinedTestDispatcher(testScheduler))
        val one = listOf(LogbookLegRequest("6E", "2341", "DEL", "BOM", date, null))
        assertEquals(AddLegsResult.Done(listOf(LogbookLegResult.Inserted("a")), 5), repo.addLegs(one))
        assertEquals(1, api.sent!!.size)
        assertEquals(ActionResult.Success, repo.deleteLeg("a"))
        api.deleted = false
        assertEquals(ActionResult.NotFound, repo.deleteLeg("someone-elses"))
        assertTrue(repo.myLogbook() is LogbookResult.Loaded)
        api.error = BackendException.Network(IOException("down"))
        assertEquals(AddLegsResult.Offline, repo.addLegs(one))
        assertEquals(ActionResult.Offline, repo.deleteLeg("a"))
        assertEquals(LogbookResult.Offline, repo.myLogbook())
        api.error = BackendException.Http(400, "22023", "batch_too_large")
        assertTrue(repo.addLegs(one) is AddLegsResult.Failed)
    }
}
