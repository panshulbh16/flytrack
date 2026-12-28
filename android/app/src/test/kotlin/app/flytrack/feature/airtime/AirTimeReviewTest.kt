package app.flytrack.feature.airtime

import android.content.Context
import app.flytrack.feature.airtime.AirTimeFixtures.with
import app.flytrack.feature.passport.PassportScope
import java.time.LocalDate
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class AirTimeReviewTest {
    private val today = LocalDate.of(2026, 12, 28)
    private val year = 2025
    private val annual = parseAirTime(
        AirTimeFixtures.airTime.with(
            "year" to JsonPrimitive(year), "scope" to JsonPrimitive("year"),
            "completed_only" to JsonPrimitive(true), "pnr" to JsonPrimitive("SECRET"),
            "full_name" to JsonPrimitive("Private Name"),
        ), 2026,
    )

    @Test
    fun onlyMatchingCompletedYearCanBeExported() {
        val context: Context = RuntimeEnvironment.getApplication()
        assertEquals(year, annual.reviewYear(year, today))
        val invalid = listOf(
            annual.copy(completedOnly = false), annual.copy(core = annual.core.copy(year = 2026)),
            annual.copy(core = annual.core.copy(scope = PassportScope.ALL)),
            annual.copy(core = annual.core.copy(proLimited = true)), annual.copy(lockedYears = listOf(year)),
            annual.copy(core = annual.core.copy(flights = 0)), annual.copy(years = emptyList()),
        )
        invalid.forEach { assertNull(reviewContent(context, it, year, today, ReviewFormat.FEED)) }
        assertEquals(year, annual.copy(years = listOf(2027, 2026, year), lockedYears = listOf(2026)).reviewYear(null, today))
    }

    @Test
    fun storyAndFeedContainOnlyAggregateHighlightsAtExactResolution() {
        val context: Context = RuntimeEnvironment.getApplication()
        for (format in ReviewFormat.entries) {
            val content = checkNotNull(reviewContent(context, annual, year, today, format))
            assertEquals("2025", content.scope)
            assertEquals(listOf("BLR → DEL", "IndiGo"), content.highlights.map { it.value })
            assertEquals("29 / 49", content.fields.last().value)
            assertEquals(annual.routes, content.routes)
            listOf("SECRET", "Private Name", "9a1e77b0", "5f0c2a9e", "2024-02-23", "2025-03-14").forEach {
                assertFalse(content.toString().contains(it))
            }
            val bitmap = drawShareCard(content)
            assertEquals(1080, bitmap.width)
            assertEquals(if (format == ReviewFormat.STORY) 1920 else 1350, bitmap.height)
            bitmap.recycle()
        }
    }

    @Test
    fun missingMetricsDoNotTurnIntoFacts() {
        val context: Context = RuntimeEnvironment.getApplication()
        val partial = annual.copy(
            core = annual.core.copy(topRoute = null, airlines = emptyList(), distanceKm = 0, airborneMinutes = 0),
            delayed = ArrivalDelays.None, routes = emptyList(),
        )
        val content = checkNotNull(reviewContent(context, partial, year, today, ReviewFormat.FEED))
        assertEquals(0, content.highlights.size)
        assertEquals(5, content.fields.size)
        assertEquals(listOf("—", "—"), content.fields.drop(1).take(2).map { it.value })
        assertNull(partial.reviewDelay)
    }
}
