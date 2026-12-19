package app.flytrack.feature.terminalmap

import app.flytrack.core.estimate.GeoPoint
import app.flytrack.testing.Fixtures
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeClock
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import org.junit.rules.TemporaryFolder
import kotlin.time.Duration.Companion.days
import kotlin.time.Duration.Companion.hours
import app.flytrack.testing.MainDispatcherRule
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class TerminalMapParserTest {
    private val data = TerminalMapParser.parse(Fixtures.read("p4/terminal_map_test.geojson"))

    @Test
    fun readsHeaderAndSplitsFeatures() {
        assertEquals("DEL", data.iata)
        assertEquals(TerminalMapContract.ATTRIBUTION, data.attribution)
        assertEquals("2026-11-26T12:00:00Z", data.generatedAt)
        assertEquals(listOf("42B", "7", null), data.gates.map { it.ref })
        assertEquals(5, data.pois.size)
        assertEquals(listOf("way/4"), data.beltAreas.map { it.id })
        assertEquals(13, data.featureCount)
        assertEquals("1", data.gates.first().level)
    }

    @Test
    fun unknownKindsAreIgnoredAndBoundsSkipThem() {
        val bounds = data.bounds!!
        assertEquals(28.55, bounds.south, 1e-9)
        assertEquals(28.575, bounds.north, 1e-9)
        assertEquals(77.08, bounds.west, 1e-9)
        assertEquals(77.12, bounds.east, 1e-9)
        val terminal = data.terminalBounds!!
        assertEquals(77.085, terminal.west, 1e-9)
        assertEquals(28.559, terminal.north, 1e-9)
    }

    @Test
    fun polygonCentroidIgnoresTheClosingPoint() {
        val belt = data.beltAreas.single()
        assertEquals(28.5565, belt.point.lat, 1e-9)
        assertEquals(77.0865, belt.point.lon, 1e-9)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsANonCollection() {
        TerminalMapParser.parse("""{"type":"Feature"}""")
    }

    @Test
    fun iataHintIsUsedWhenTheFileHasNone() {
        val parsed = TerminalMapParser.parse("""{"type":"FeatureCollection","features":[]}""", "bom")
        assertEquals("BOM", parsed.iata)
        assertNull(parsed.bounds)
        assertEquals(TerminalMapContract.ATTRIBUTION, parsed.attribution)
    }
}

class TerminalMapLogicTest {
    private val data = TerminalMapParser.parse(Fixtures.read("p4/terminal_map_test.geojson"))
    private val labels: (TerminalKind) -> String = { it.wire.replace('_', ' ').replaceFirstChar(Char::uppercase) }

    @Test
    fun normalisesGateAndBeltRefs() {
        assertEquals("42B", TerminalMapLogic.normalizeRef("Gate 42B"))
        assertEquals("42B", TerminalMapLogic.normalizeRef(" 42 b "))
        assertEquals("42B", TerminalMapLogic.normalizeRef("042B"))
        assertEquals("7", TerminalMapLogic.normalizeRef("Gate No. 07"))
        assertEquals("5", TerminalMapLogic.normalizeRef("Belt 5"))
        assertEquals("0", TerminalMapLogic.normalizeRef("0"))
        assertEquals("A12", TerminalMapLogic.normalizeRef("A-12"))
        assertNull(TerminalMapLogic.normalizeRef("Gate"))
        assertNull(TerminalMapLogic.normalizeRef(null))
    }

    @Test
    fun findsTheUsersGate() {
        assertEquals("node/10", TerminalMapLogic.findGate(data.gates, "42b")?.id)
        assertEquals("node/11", TerminalMapLogic.findGate(data.gates, "07")?.id)
        // Mapped by name only.
        assertEquals("node/12", TerminalMapLogic.findGate(data.gates, "12")?.id)
        assertNull(TerminalMapLogic.findGate(data.gates, "99"))
        assertNull(TerminalMapLogic.findGate(data.gates, null))
    }

    @Test
    fun findsTheBelt() {
        assertEquals("way/4", TerminalMapLogic.findBelt(data.beltAreas, "Belt 5")?.id)
        assertNull(TerminalMapLogic.findBelt(data.beltAreas, "6"))
        val unnamed = listOf(data.beltAreas.single().copy(ref = null, name = null))
        // A single unnamed belt hall is the place to go, whatever the belt number.
        assertEquals("way/4", TerminalMapLogic.findBelt(unnamed, "6")?.id)
        assertNull(TerminalMapLogic.findBelt(unnamed, null))
    }

    @Test
    fun poiListByCategoryOrderThenName() {
        val all = TerminalMapLogic.filterPois(data.pois, "", null, labels)
        assertEquals(listOf("Burger Singh", "Chaayos", null, "Encalm Lounge", null), all.map { it.name })
        assertEquals(TerminalKind.TOILETS, all[2].kind)
        assertEquals(TerminalKind.PRAYER_ROOM, all[4].kind)
    }

    @Test
    fun searchMatchesNamesAndCategoryWords() {
        assertEquals(listOf("Chaayos"), TerminalMapLogic.filterPois(data.pois, "chaa", null, labels).map { it.name })
        assertEquals(listOf(TerminalKind.TOILETS), TerminalMapLogic.filterPois(data.pois, "toil", null, labels).map { it.kind })
        assertEquals(listOf(TerminalKind.PRAYER_ROOM), TerminalMapLogic.filterPois(data.pois, "prayer", null, labels).map { it.kind })
        assertEquals(2, TerminalMapLogic.filterPois(data.pois, "", TerminalKind.FOOD, labels).size)
        assertTrue(TerminalMapLogic.filterPois(data.pois, "pizza", null, labels).isEmpty())
        // The localised word counts too.
        val custom: (TerminalKind) -> String = { if (it == TerminalKind.FOOD) "Eat & drink" else it.wire }
        assertEquals(2, TerminalMapLogic.filterPois(data.pois, "eat & dr", null, custom).size)
    }

    @Test
    fun nearestToTheGateFirstWhenTheGateIsKnown() {
        val gate = TerminalMapLogic.findGate(data.gates, "42B")!!
        val near = TerminalMapLogic.filterPois(data.pois, "", null, labels, gate.point)
        assertEquals("Chaayos", near.first().name)
        assertTrue(TerminalMapLogic.metresBetween(gate.point, near.first().point) in 10..40)
    }

    @Test
    fun categoriesPresentInOrder() {
        assertEquals(
            listOf(TerminalKind.FOOD, TerminalKind.TOILETS, TerminalKind.LOUNGE, TerminalKind.PRAYER_ROOM),
            TerminalMapLogic.categories(data.pois),
        )
    }
}

class TerminalMapStyleTest {
    private fun layerIds(json: String) =
        Json.parseToJsonElement(json).jsonObject.getValue("layers").jsonArray.map { it.jsonObject.getValue("id").jsonPrimitive.content }

    @Test
    fun readsTheBundledAssetAndStaysOffline() {
        val style = Json.parseToJsonElement(TerminalMapStyle.styleJson("del", TerminalPalette.Light, null, null)).jsonObject
        val data = style.getValue("sources").jsonObject.getValue(TerminalMapStyle.SOURCE).jsonObject.getValue("data").jsonPrimitive.content
        assertEquals("asset://terminal-maps/DEL.geojson", data)
        assertFalse("glyphs" in style || "sprite" in style)
    }

    @Test
    fun gateHighlightOnlyWhenTheGateIsOnTheMap() {
        assertFalse(TerminalMapStyle.LAYER_MY_GATE in layerIds(TerminalMapStyle.styleJson("DEL", TerminalPalette.Light, null, null)))
        val json = TerminalMapStyle.styleJson("DEL", TerminalPalette.Dark, "42B", "way/4")
        val ids = layerIds(json)
        assertTrue(ids.containsAll(listOf(TerminalMapStyle.LAYER_MY_GATE_HALO, TerminalMapStyle.LAYER_MY_GATE, TerminalMapStyle.LAYER_MY_GATE_LABEL)))
        // The user's gate is drawn above the other gates.
        assertTrue(ids.indexOf(TerminalMapStyle.LAYER_MY_GATE) > ids.indexOf(TerminalMapStyle.LAYER_GATES))
        assertTrue(json.contains("\"tm-gate:42B\""))
        assertTrue(json.contains("\"way/4\""))
        assertTrue(json.contains(TerminalPalette.Dark.highlight))
    }

    @Test
    fun drawingOrderGroundToGates() {
        val ids = layerIds(TerminalMapStyle.styleJson("DEL", TerminalPalette.Light, null, null))
        val order = listOf(
            TerminalMapStyle.LAYER_BACKGROUND, TerminalMapStyle.LAYER_APRON, TerminalMapStyle.LAYER_RUNWAY,
            TerminalMapStyle.LAYER_TAXIWAY, TerminalMapStyle.LAYER_TERMINAL, TerminalMapStyle.LAYER_GATES, TerminalMapStyle.LAYER_GATE_LABELS,
        ).map(ids::indexOf)
        assertTrue(order.none { it < 0 })
        assertEquals(order.sorted(), order)
    }

    @Test
    fun selectedPoint() {
        val json = TerminalMapStyle.selectedGeoJson(GeoPoint(28.5, 77.1))
        assertTrue(json.contains("[77.1,28.5]"))
        assertTrue(TerminalMapStyle.selectedGeoJson(null).contains("\"features\":[]"))
    }
}

private class FakeSource(val files: Map<String, String>) : TerminalMapSource {
    var reads = 0
    override fun availableAirports(): Set<String> = files.keys
    override fun read(iata: String): String? {
        reads++
        return files[iata.uppercase()]
    }
}

/** Answers queued per call; records the If-None-Match sent. Throws a queued exception the same way. */
private class FakeTerminalApi : TerminalMapApi {
    val answers = ArrayDeque<() -> TerminalMapHttp>()
    val calls = mutableListOf<Pair<String, String?>>()
    fun answer(http: TerminalMapHttp) = answers.addLast { http }
    fun fail(e: Exception) = answers.addLast { throw e }
    val flightIds = mutableListOf<String?>()
    override suspend fun get(iata: String, ifNoneMatch: String?, flightId: String?): TerminalMapHttp {
        flightIds += flightId
        calls += iata to ifNoneMatch
        return answers.removeFirstOrNull()?.invoke() ?: TerminalMapHttp(500, """{"error":"internal"}""")
    }
}

/** Bodies as supabase/functions/terminal-map/handler.ts builds them. */
private object TerminalBodies {
    val geojson: String get() = Fixtures.read("p4/terminal_map_test.geojson")
    fun ok(etag: String = "e1", stale: Boolean = false) = TerminalMapHttp(
        200,
        """{"iata":"DEL","icao":"VIDP","status":"ok","attribution":"© OpenStreetMap contributors (ODbL)","license":"ODbL-1.0",""" +
            """"etag":"$etag","bytes":1234,"feature_counts":{"terminals":1,"gates":2,"pois":3},"fetched_at":"2026-11-20T00:00:00Z",""" +
            """"osm_timestamp":null,"stale":$stale,"refreshing":$stale,"geojson":$geojson}""",
        etag = "\"$etag\"",
    )
    val empty = TerminalMapHttp(
        200,
        """{"iata":"GOI","icao":"VOGO","status":"empty","available":false,"feature_counts":null,"empty_reason":"no_terminals",""" +
            """"fetched_at":"2026-11-20T00:00:00Z","stale":false,"attribution":"© OpenStreetMap contributors (ODbL)","refreshing":false}""",
    )
    val building = TerminalMapHttp(202, """{"iata":"PNQ","status":"building","retry_after_s":10,"attribution":"x"}""", retryAfterS = 10)
    val pro = TerminalMapHttp(402, """{"error":"pro_required"}""")
    val unknown = TerminalMapHttp(404, """{"error":"not_found"}""")
    val unavailable = TerminalMapHttp(503, """{"error":"map_unavailable","iata":"DEL","status":"error","retry_after_s":120,"detail":"x"}""", retryAfterS = 120)
    val notModified = TerminalMapHttp(304, null, etag = "\"e1\"")
}

class TerminalMapAnswersTest {
    @Test
    fun parsesEveryAnswerOfTheContract() {
        val map = TerminalMapAnswers.parse(TerminalBodies.ok()) as TerminalMapAnswer.Map
        assertEquals("e1", map.etag)
        assertEquals("FeatureCollection", Json.parseToJsonElement(map.geojson).jsonObject.getValue("type").jsonPrimitive.content)
        assertFalse(map.serverStale)
        assertTrue((TerminalMapAnswers.parse(TerminalBodies.ok(stale = true)) as TerminalMapAnswer.Map).serverStale)
        assertEquals(TerminalMapAnswer.Empty, TerminalMapAnswers.parse(TerminalBodies.empty))
        assertEquals(TerminalMapAnswer.Building(10), TerminalMapAnswers.parse(TerminalBodies.building))
        assertEquals(TerminalMapAnswer.ProRequired, TerminalMapAnswers.parse(TerminalBodies.pro))
        assertEquals(TerminalMapAnswer.UnknownAirport, TerminalMapAnswers.parse(TerminalBodies.unknown))
        assertEquals(TerminalMapAnswer.UnknownAirport, TerminalMapAnswers.parse(TerminalMapHttp(400, """{"error":"bad_input"}""")))
        assertEquals(TerminalMapAnswer.Unavailable(120), TerminalMapAnswers.parse(TerminalBodies.unavailable))
        assertEquals(TerminalMapAnswer.NotModified, TerminalMapAnswers.parse(TerminalBodies.notModified))
        assertTrue(TerminalMapAnswers.parse(TerminalMapHttp(401, """{"error":"unauthorized"}""")) is TerminalMapAnswer.Failed)
        assertTrue(TerminalMapAnswers.parse(TerminalMapHttp(503, """{"error":"not_configured"}""")) is TerminalMapAnswer.Failed)
        assertTrue(TerminalMapAnswers.parse(TerminalMapHttp(200, "<html>")) is TerminalMapAnswer.Failed)
        // 202 without a body still retries, after the header's wait or 10 s.
        assertEquals(TerminalMapAnswer.Building(7), TerminalMapAnswers.parse(TerminalMapHttp(202, null, retryAfterS = 7)))
        assertEquals(TerminalMapAnswer.Building(10), TerminalMapAnswers.parse(TerminalMapHttp(202, "")))
    }

    @Test
    fun backoffHonoursRetryAfterAndStopsAfterAboutAMinute() {
        var waited = 0L
        val delays = mutableListOf<Long>()
        var attempt = 0
        while (true) {
            val d = TerminalMapBackoff.nextDelayMs(attempt++, retryAfterS = 10, waitedMs = waited) ?: break
            delays += d
            waited += d
        }
        assertEquals(listOf(10_000L, 10_000L, 10_000L, 15_000L, 15_000L), delays)
        assertTrue(waited <= TerminalMapContract.BUILDING_BUDGET_MS)
        assertEquals(3_000L, TerminalMapBackoff.nextDelayMs(0, retryAfterS = 0, waitedMs = 0))
        assertEquals(20_000L, TerminalMapBackoff.nextDelayMs(0, retryAfterS = 300, waitedMs = 0))
    }
}

class FileTerminalMapCacheTest {
    @get:Rule val folder = TemporaryFolder()

    @Test
    fun savesReadsTouchesAndExpires() {
        val cache = FileTerminalMapCache(folder.newFolder("terminal-maps"))
        assertNull(cache.read("DEL"))
        cache.saveMap("del", "{\"type\":\"FeatureCollection\",\"features\":[]}", "e1", checkedAtMs = 1_000)
        val saved = cache.read("DEL")!!
        assertFalse(saved.empty)
        assertEquals("e1", saved.etag)
        assertTrue(saved.dataUrl!!.startsWith("file://") && saved.dataUrl!!.endsWith("/DEL.geojson"))
        assertTrue(saved.isFresh(1_000 + TerminalMapContract.CACHE_TTL_MS - 1))
        assertFalse(saved.isFresh(1_000 + TerminalMapContract.CACHE_TTL_MS))
        cache.touch("DEL", 5_000)
        assertEquals(5_000L, cache.read("DEL")!!.checkedAtMs)

        cache.saveEmpty("GOI", 2_000)
        val empty = cache.read("goi")!!
        assertTrue(empty.empty)
        assertNull(empty.geojson)
        assertTrue(empty.isFresh(2_000 + TerminalMapContract.EMPTY_TTL_MS - 1))
        assertFalse(empty.isFresh(2_000 + TerminalMapContract.EMPTY_TTL_MS))
        // A bad code never reaches the file system.
        assertNull(cache.read("../x"))
    }

    @Test
    fun brokenMetaIsAMissAndOldestAirportsArePruned() {
        val dir = folder.newFolder("terminal-maps")
        val cache = FileTerminalMapCache(dir, maxAirports = 2)
        java.io.File(dir, "BOM.meta.json").writeText("{ nope")
        assertNull(cache.read("BOM"))
        cache.saveMap("DEL", "{}", null, 1)
        cache.saveMap("BLR", "{}", null, 3)
        cache.saveMap("HYD", "{}", null, 2)
        assertNull(cache.read("DEL"))
        assertTrue(cache.read("BLR") != null && cache.read("HYD") != null)
    }

    @Test
    fun theAirportJustSavedIsNeverPrunedEvenWhenBackDated() {
        val dir = folder.newFolder("terminal-maps")
        val cache = FileTerminalMapCache(dir, maxAirports = 2)
        cache.saveMap("DEL", "{}", null, 100)
        cache.saveMap("BLR", "{}", null, 200)
        // A map the server called stale is saved with checked_at far in the past: it must still be on disk.
        cache.saveMap("HYD", "{}", null, 1)
        assertTrue(cache.read("HYD") != null)
        assertNull(cache.read("DEL"))
        assertTrue(cache.read("BLR") != null)
        cache.saveEmpty("GOI", 0)
        assertTrue(cache.read("GOI")?.empty == true)
    }
}

class TerminalMapRepositoryTest {
    @get:Rule val main = MainDispatcherRule()
    @get:Rule val folder = TemporaryFolder()

    private val clock = FakeClock()
    private val api = FakeTerminalApi()
    private val auth = FakeAuthRepository()

    private fun repo(
        scheduler: kotlinx.coroutines.test.TestCoroutineScheduler,
        source: TerminalMapSource = FakeSource(emptyMap()),
        cache: TerminalMapCache = FileTerminalMapCache(folder.root),
    ) = TerminalMapRepository(source, cache, api, auth, clock, UnconfinedTestDispatcher(scheduler))

    @Test
    fun trialAndPassRequireFlightAuthorizationEvenWithBundledOrSavedMap() = runTest {
        val repo = repo(testScheduler, FakeSource(mapOf("DEL" to TerminalBodies.geojson)))
        api.answer(TerminalBodies.ok())
        api.answer(TerminalBodies.ok())
        api.answer(TerminalBodies.pro)
        assertTrue(repo.load("DEL", "trial") is TerminalMapLoad.Ready)
        assertTrue(repo.load("DEL", "pass") is TerminalMapLoad.Ready)
        assertEquals(TerminalMapLoad.ProRequired, repo.load("DEL", "other"))
        assertEquals(listOf("trial", "pass", "other"), api.flightIds)
    }

    @Test
    fun bundledFileWinsAndNeverTouchesTheNetwork() = runTest {
        val source = FakeSource(mapOf("DEL" to Fixtures.read("p4/terminal_map_test.geojson"), "BOM" to "{ not json"))
        val repo = repo(testScheduler, source)
        val ready = repo.load("del") as TerminalMapLoad.Ready
        assertEquals(TerminalMapOrigin.BUNDLED, ready.origin)
        assertEquals("asset://terminal-maps/DEL.geojson", ready.data.dataUrl)
        assertTrue(repo.load("DEL") is TerminalMapLoad.Ready)
        assertEquals(1, source.reads)
        assertEquals(TerminalMapLoad.Broken, repo.load("BOM"))
        assertTrue(api.calls.isEmpty())
        assertTrue(repo.isAvailable("del"))
        assertFalse(repo.isAvailable("BLR"))
        // Every airport is offered now: maps are built on demand.
        assertTrue(repo.isOffered("JFK"))
        assertFalse(repo.isOffered("not-an-airport"))
        assertEquals(TerminalMapLoad.NotAvailable, repo.load("x"))
    }

    @Test
    fun downloadsSavesAndServesTheCopyFor30Days() = runTest {
        val repo = repo(testScheduler)
        api.answer(TerminalBodies.ok())
        val first = repo.load("DEL") as TerminalMapLoad.Ready
        assertEquals(TerminalMapOrigin.NETWORK, first.origin)
        assertTrue(first.data.dataUrl.startsWith("file://"))
        assertEquals(listOf("DEL" to null), api.calls)
        assertTrue(java.io.File(folder.root, "DEL.geojson").isFile)

        clock.advance(29.days)
        val cached = repo.load("DEL") as TerminalMapLoad.Ready
        assertEquals(TerminalMapOrigin.CACHE, cached.origin)
        assertFalse(cached.stale)
        assertEquals(1, api.calls.size)

        // Past 30 days: revalidated with the ETag; a 304 makes the copy fresh again.
        clock.advance(2.days)
        api.answer(TerminalBodies.notModified)
        val revalidated = repo.load("DEL") as TerminalMapLoad.Ready
        assertEquals(TerminalMapOrigin.CACHE, revalidated.origin)
        assertEquals("DEL" to "e1", api.calls.last())
        assertTrue(repo.load("DEL") is TerminalMapLoad.Ready)
        assertEquals(2, api.calls.size)

        // A fresh process (new repository) reads the saved file without the network.
        val again = repo(testScheduler).load("DEL") as TerminalMapLoad.Ready
        assertEquals(TerminalMapOrigin.CACHE, again.origin)
        assertEquals(2, api.calls.size)
    }

    @Test
    fun aStaleServerCopyIsAskedForAgainAfterADay() = runTest {
        val repo = repo(testScheduler)
        api.answer(TerminalBodies.ok(stale = true))
        assertTrue(repo.load("DEL") is TerminalMapLoad.Ready)
        clock.advance(23.hours)
        assertTrue(repo.load("DEL") is TerminalMapLoad.Ready)
        assertEquals(1, api.calls.size)
        clock.advance(2.hours)
        api.answer(TerminalBodies.ok(etag = "e2"))
        assertEquals(TerminalMapOrigin.NETWORK, (repo.load("DEL") as TerminalMapLoad.Ready).origin)
        assertEquals(2, api.calls.size)
    }

    @Test
    fun offlineOrServerTroubleFallsBackToAnOldCopy() = runTest {
        val repo = repo(testScheduler)
        api.answer(TerminalBodies.ok())
        repo.load("DEL")
        clock.advance(31.days)
        api.fail(BackendException.Network(java.io.IOException("no route")))
        val offline = repo.load("DEL") as TerminalMapLoad.Ready
        assertTrue(offline.stale)
        api.answer(TerminalBodies.unavailable)
        assertTrue((repo.load("DEL") as TerminalMapLoad.Ready).stale)
        api.answer(TerminalBodies.building)
        assertTrue((repo.load("DEL") as TerminalMapLoad.Ready).stale)
        auth.nextResult = AuthResult.Offline
        assertTrue((repo.load("DEL") as TerminalMapLoad.Ready).stale)
    }

    @Test
    fun statesWithoutACopy() = runTest {
        val repo = repo(testScheduler)
        api.answer(TerminalBodies.building)
        assertEquals(TerminalMapLoad.Building(10), repo.load("PNQ"))
        api.answer(TerminalBodies.pro)
        assertEquals(TerminalMapLoad.ProRequired, repo.load("PNQ"))
        api.answer(TerminalBodies.unknown)
        assertEquals(TerminalMapLoad.NotAvailable, repo.load("ZZZ"))
        api.answer(TerminalBodies.unavailable)
        assertEquals(TerminalMapLoad.Unavailable, repo.load("PNQ"))
        api.fail(BackendException.Network(java.io.IOException("offline")))
        assertEquals(TerminalMapLoad.Offline, repo.load("PNQ"))
        api.fail(BackendException.NotConfigured())
        assertEquals(TerminalMapLoad.NotAvailable, repo.load("PNQ"))
        // A body the app cannot read never replaces anything and is not saved.
        api.answer(TerminalMapHttp(200, """{"status":"ok","geojson":{"type":"Feature"}}"""))
        assertEquals(TerminalMapLoad.Unavailable, repo.load("PNQ"))
        assertFalse(java.io.File(folder.root, "PNQ.geojson").exists())
    }

    @Test
    fun emptyIsRememberedForAWeek() = runTest {
        val repo = repo(testScheduler)
        api.answer(TerminalBodies.empty)
        assertEquals(TerminalMapLoad.Empty, repo.load("GOI"))
        clock.advance(6.days)
        assertEquals(TerminalMapLoad.Empty, repo.load("GOI"))
        assertEquals(1, api.calls.size)
        clock.advance(2.days)
        api.answer(TerminalBodies.ok())
        assertTrue(repo.load("GOI") is TerminalMapLoad.Ready)
        assertEquals(2, api.calls.size)
    }

    @Test
    fun viewModelMatchesGateAndBeltAndFilters() = runTest {
        val source = FakeSource(mapOf("DEL" to Fixtures.read("p4/terminal_map_test.geojson")))
        val vm = TerminalMapViewModel(repo(testScheduler, source))
        vm.start("del", "42B", "Belt 5")
        val content = vm.uiState.value.content as TerminalMapContent.Ready
        assertEquals("node/10", content.myGate?.id)
        assertEquals("way/4", content.myBelt?.id)
        vm.setCategory(TerminalKind.FOOD)
        assertEquals(TerminalKind.FOOD, vm.uiState.value.category)
        vm.setCategory(TerminalKind.FOOD)
        assertNull(vm.uiState.value.category)
        vm.select("node/20")
        assertEquals("node/20", vm.uiState.value.selectedId)

        api.answer(TerminalBodies.unknown)
        vm.start("JFK", null, null)
        assertEquals(TerminalMapContent.NotAvailable, vm.uiState.value.content)
    }

    @Test
    fun gateNotOnTheMapStaysKnownToTheScreen() = runTest {
        val source = FakeSource(mapOf("DEL" to Fixtures.read("p4/terminal_map_test.geojson")))
        val vm = TerminalMapViewModel(repo(testScheduler, source))
        vm.start("DEL", "99", null)
        val content = vm.uiState.value.content as TerminalMapContent.Ready
        assertNull(content.myGate)
        assertEquals("99", vm.uiState.value.gate)
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class TerminalMapBuildingViewModelTest {
    private val dispatcher = StandardTestDispatcher()
    @get:Rule val main = MainDispatcherRule(dispatcher)
    @get:Rule val folder = TemporaryFolder()

    private val api = FakeTerminalApi()
    private fun vm() = TerminalMapViewModel(
        TerminalMapRepository(FakeSource(emptyMap()), FileTerminalMapCache(folder.root), api, FakeAuthRepository(), FakeClock(), dispatcher),
    )

    @Test
    fun buildingRetriesUntilTheMapIsReady() = runTest(dispatcher) {
        api.answer(TerminalBodies.building)
        api.answer(TerminalBodies.building)
        api.answer(TerminalBodies.ok())
        val vm = vm()
        vm.start("DEL", "42B", null)
        runCurrent()
        assertEquals(TerminalMapContent.Building, vm.uiState.value.content)
        advanceTimeBy(10_001)
        assertEquals(TerminalMapContent.Building, vm.uiState.value.content)
        advanceTimeBy(10_001)
        val ready = vm.uiState.value.content as TerminalMapContent.Ready
        assertEquals("node/10", ready.myGate?.id)
        assertEquals(3, api.calls.size)
    }

    @Test
    fun buildingGivesUpAfterAboutAMinuteAndRetryStartsOver() = runTest(dispatcher) {
        repeat(10) { api.answer(TerminalBodies.building) }
        val vm = vm()
        vm.start("PNQ", null, null)
        advanceUntilIdle()
        assertEquals(TerminalMapContent.BuildingSlow, vm.uiState.value.content)
        assertEquals(6, api.calls.size)
        assertTrue(currentTime in 59_000..61_000)
        api.answers.clear()
        api.answer(TerminalBodies.empty)
        vm.retry()
        advanceUntilIdle()
        assertEquals(TerminalMapContent.Empty, vm.uiState.value.content)
    }

    @Test
    fun offlineAndProRequiredStates() = runTest(dispatcher) {
        api.fail(BackendException.Network(java.io.IOException("offline")))
        val vm = vm()
        vm.start("PNQ", null, null)
        advanceUntilIdle()
        assertEquals(TerminalMapContent.Offline, vm.uiState.value.content)
        api.answer(TerminalBodies.pro)
        vm.retry()
        advanceUntilIdle()
        assertEquals(TerminalMapContent.ProRequired, vm.uiState.value.content)
    }
}

class TerminalMapPrefetchPlannerTest {
    private val now = TestData.NOW

    private fun tracked(id: String, dep: String, arr: String, departsIn: kotlin.time.Duration, archived: Boolean = false) = TestData.tracked(
        flight = TestData.flight(id = id, depIata = dep, arrIata = arr, schedDep = now + departsIn, schedArr = now + departsIn + 2.hours),
        tracking = TestData.tracking(id, archivedAt = if (archived) now else null),
    )

    @Test
    fun upcomingAirportsSoonestFirstProOnly() {
        val list = listOf(
            tracked("a", "BOM", "BLR", 3.days),
            tracked("b", "DEL", "BOM", 10.hours),
            tracked("c", "HYD", "MAA", 10.days), // too far ahead
            tracked("d", "CCU", "COK", (-5).hours), // landed
            tracked("e", "AMD", "GOI", 1.days, archived = true),
        )
        val plan = TerminalMapPrefetchPlanner.plan(list, isPro = true, now = now)
        assertEquals(listOf("DEL", "BOM", "BLR"), plan.airports)
        assertTrue(plan.urgent)
        assertEquals(TerminalMapPrefetchPlan.NONE, TerminalMapPrefetchPlanner.plan(list, isPro = false, now = now))
        val later = TerminalMapPrefetchPlanner.plan(list.take(1), isPro = true, now = now)
        assertEquals(listOf("BOM", "BLR"), later.airports)
        assertFalse(later.urgent)
    }

    @Test
    fun atMostSixAirports() {
        val list = (1..5).map { tracked("f$it", "A${it}A", "B${it}B", it.hours) }
        assertEquals(TerminalMapPrefetchPlanner.MAX_AIRPORTS, TerminalMapPrefetchPlanner.plan(list, isPro = true, now = now).airports.size)
    }
}
