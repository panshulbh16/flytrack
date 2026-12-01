package app.flytrack.data.repo

import app.flytrack.core.model.TrackingQuota
import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.feature.passport.FakeTravelApi
import app.flytrack.testing.FakeAuthRepository
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class TrackingQuotaRepositoryTest {
    private val api = FakeTravelApi()
    private val auth = FakeAuthRepository()
    private val repo = SupabaseTrackingQuotaRepository(api, auth, UnconfinedTestDispatcher())

    private fun obj(text: String) = Json.parseToJsonElement(text).jsonObject

    @Test
    fun `the free quota is read from tracking_quota`() = runTest {
        api.quotaAnswer = obj("""{"plan":"free","limit":5,"active":3,"remaining":2,"over_limit":false}""")
        val quota = repo.quota()
        assertEquals(TrackingQuota("free", 5, 3, 2, false), quota)
        assertTrue(quota!!.isFree)
        assertEquals(listOf("trackingQuota"), api.calls)
    }

    @Test
    fun `a grandfathered user is over the limit, a pro user is not free`() {
        val over = parseTrackingQuota(obj("""{"plan":"free","limit":5,"active":7,"remaining":0,"over_limit":true}"""))!!
        assertTrue(over.overLimit)
        assertEquals(0, over.remaining)
        val pro = parseTrackingQuota(obj("""{"plan":"pro","limit":300,"active":7,"remaining":293,"over_limit":false}"""))!!
        assertFalse(pro.isFree)
    }

    @Test
    fun `missing fields are derived, an unreadable answer is null`() {
        assertEquals(TrackingQuota("free", 5, 6, 0, true), parseTrackingQuota(obj("""{"plan":"free","limit":5,"active":6}""")))
        assertNull(parseTrackingQuota(obj("""{"limit":5,"active":6}""")))
        assertNull(parseTrackingQuota(obj("""{}""")))
    }

    @Test
    fun `offline, an old server and a failed sign-in are unknown`() = runTest {
        api.failure = BackendException.Network(IOException("down"))
        assertNull(repo.quota())
        api.failure = BackendException.Http(404, "PGRST202", "Could not find the function public.tracking_quota")
        assertNull(repo.quota())
        api.failure = null
        auth.nextResult = AuthResult.Offline
        assertNull(repo.quota())
        assertEquals(2, api.calls.size)
    }
}
