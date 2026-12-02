package app.flytrack.feature.settings

import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.AlertPrefsDto
import app.flytrack.data.remote.BackendException
import app.flytrack.feature.passport.FakeTravelApi
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.MainDispatcherRule
import app.flytrack.testing.TestData
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.io.IOException
import java.time.LocalTime

@OptIn(ExperimentalCoroutinesApi::class)
class AlertPrefsTest {
    @get:Rule val main = MainDispatcherRule()

    private val scope = TestScope()
    private val api = FakeTravelApi()
    private val auth = FakeAuthRepository()
    private val device = object : DeviceLocale {
        override var timeZone = "Asia/Dubai"
    }

    private fun repo() = SupabaseAlertPrefsRepository(api, auth, device, UnconfinedTestDispatcher(scope.testScheduler))

    // ---- pure helpers -------------------------------------------------------------------------

    @Test
    fun `postgres times parse to the minute and format as HH mm`() {
        assertEquals(LocalTime.of(23, 0), parsePgTime("23:00:00"))
        assertEquals(LocalTime.of(7, 30), parsePgTime("07:30"))
        assertEquals(LocalTime.of(6, 15), parsePgTime("06:15:00.5"))
        assertNull(parsePgTime("24:00:00"))
        assertNull(parsePgTime("noon"))
        assertNull(parsePgTime(null))
        assertEquals("07:05", formatPgTime(LocalTime.of(7, 5)))
    }

    @Test
    fun `the server row maps to prefs with the contract defaults`() {
        assertEquals(AlertPrefs(), AlertPrefsDto().toAlertPrefs())
        assertEquals(
            AlertPrefs(true, LocalTime.of(22, 30), LocalTime.of(6, 0), "Europe/London"),
            AlertPrefsDto(true, "22:30:00", "06:00:00", "Europe/London").toAlertPrefs(),
        )
    }

    @Test
    fun `patches touch only user columns and quiet-hours changes carry the phone's zone`() {
        assertEquals(
            buildJsonObject { put("quiet_hours_enabled", true); put("quiet_tz", "Asia/Kolkata") },
            alertPrefsPatch(AlertPrefsChange.QuietHoursEnabled(true), "Asia/Kolkata"),
        )
        assertEquals(
            buildJsonObject { put("quiet_start", "22:15"); put("quiet_tz", "Asia/Kolkata") },
            alertPrefsPatch(AlertPrefsChange.QuietStart(LocalTime.of(22, 15)), "Asia/Kolkata"),
        )
        assertEquals(
            buildJsonObject { put("quiet_end", "06:45"); put("quiet_tz", "Asia/Kolkata") },
            alertPrefsPatch(AlertPrefsChange.QuietEnd(LocalTime.of(6, 45)), "Asia/Kolkata"),
        )
    }

    @Test
    fun `quiet start and end are written with ASCII digits whatever the phone's locale`() {
        val saved = java.util.Locale.getDefault()
        try {
            // Marathi and Nepali default to Devanagari digits; Postgres would reject "२२:१५".
            for (tag in listOf("mr-IN", "ne-NP", "ar-EG", "hi-IN")) {
                java.util.Locale.setDefault(java.util.Locale.forLanguageTag(tag))
                assertEquals(tag, "22:15", formatPgTime(LocalTime.of(22, 15)))
                assertEquals(
                    tag,
                    JsonPrimitive("06:05"),
                    alertPrefsPatch(AlertPrefsChange.QuietEnd(LocalTime.of(6, 5)), "Asia/Kolkata")["quiet_end"],
                )
            }
        } finally {
            java.util.Locale.setDefault(saved)
        }
    }

    @Test
    fun `a phone zone the server would reject is not sent and the old zone stays`() {
        assertEquals("Asia/Kolkata", acceptableQuietTz("Asia/Kolkata"))
        assertEquals("Asia/Calcutta", acceptableQuietTz("Asia/Calcutta"))
        assertEquals("America/Argentina/Buenos_Aires", acceptableQuietTz("America/Argentina/Buenos_Aires"))
        assertEquals("UTC", acceptableQuietTz("UTC"))
        assertNull(acceptableQuietTz("GMT+05:30"))
        assertNull(acceptableQuietTz("GMT+5"))
        assertNull(acceptableQuietTz("Etc/GMT-5"))
        assertNull(acceptableQuietTz("posix/Asia/Kolkata"))
        assertNull(acceptableQuietTz("localtime"))
        assertNull(acceptableQuietTz(""))
        assertNull(acceptableQuietTz(null))

        assertEquals(
            buildJsonObject { put("quiet_hours_enabled", true) },
            alertPrefsPatch(AlertPrefsChange.QuietHoursEnabled(true), "GMT+05:30"),
        )
        val before = AlertPrefs(quietTz = "Asia/Dubai")
        val after = before.apply(AlertPrefsChange.QuietHoursEnabled(true), "GMT+05:30")
        assertEquals("Asia/Dubai", after.quietTz)
        assertTrue(after.quietHoursEnabled)
        assertEquals("Asia/Kolkata", before.apply(AlertPrefsChange.QuietStart(LocalTime.NOON), "Asia/Kolkata").quietTz)
    }

    /** Every column the app writes must be one migration 15 grants to authenticated users. */
    @Test
    fun `patched columns are granted by the migration`() {
        val migrations = File("../../supabase/migrations")
        org.junit.Assume.assumeTrue(migrations.isDirectory)
        val sql = migrations.listFiles()!!.sortedBy { it.name }.joinToString("\n") { it.readText() }
        val granted = Regex("""grant update \(([^)]*)\) on public\.profiles to authenticated""").findAll(sql)
            .flatMap { m -> m.groupValues[1].split(',').map { it.trim() } }.toSet()
        val written = listOf(
            AlertPrefsChange.QuietHoursEnabled(true),
            AlertPrefsChange.QuietStart(LocalTime.NOON),
            AlertPrefsChange.QuietEnd(LocalTime.NOON),
        ).flatMap { alertPrefsPatch(it, "Asia/Kolkata").keys }.toSet()
        assertTrue("not granted: ${written - granted}", granted.containsAll(written))
        // Alerts are English only: the app no longer writes the language column.
        assertFalse("alert_language" in written)
    }

    // ---- repository ---------------------------------------------------------------------------

    @Test
    fun `refresh loads the row and update writes it`() = scope.runTest {
        val repo = repo()
        assertNull(repo.prefs.value)
        assertTrue(repo.refresh() is AlertPrefsResult.Loaded)
        assertEquals(AlertPrefs(), repo.prefs.value)

        val result = repo.update(AlertPrefsChange.QuietStart(LocalTime.of(22, 0)))
        assertTrue(result is AlertPrefsResult.Loaded)
        assertEquals(LocalTime.of(22, 0), repo.prefs.value!!.quietStart)
        assertEquals("Asia/Dubai", repo.prefs.value!!.quietTz)
        assertEquals(JsonPrimitive("22:00"), api.patches.single()["quiet_start"])
        assertTrue(api.calls.contains("updateAlertPrefs(${TestData.USER_ID})"))
    }

    @Test
    fun `a failed write rolls back to the server's value`() = scope.runTest {
        val repo = repo()
        repo.refresh()
        api.updateFailure = BackendException.Network(IOException("down"))
        assertEquals(AlertPrefsResult.Offline, repo.update(AlertPrefsChange.QuietStart(LocalTime.of(21, 0))))
        assertEquals(LocalTime.of(23, 0), repo.prefs.value!!.quietStart)

        auth.nextResult = AuthResult.NotConfigured
        assertEquals(AlertPrefsResult.NotConfigured, repo.update(AlertPrefsChange.QuietHoursEnabled(true)))
        assertFalse(repo.prefs.value!!.quietHoursEnabled)
    }

    @Test
    fun `view model shows problems until the row loads and reports failed saves once`() = scope.runTest {
        api.failure = BackendException.Network(IOException("down"))
        val repo = repo()
        val vm = AlertPrefsViewModel(repo)
        assertEquals(AlertPrefsProblem.OFFLINE, vm.uiState.value.problem)
        assertFalse(vm.uiState.value.editable)
        vm.setQuietHoursEnabled(true) // ignored while nothing is loaded
        assertTrue(api.patches.isEmpty())

        api.failure = null
        vm.refresh()
        assertTrue(vm.uiState.value.editable)
        assertNull(vm.uiState.value.problem)

        vm.setQuietHoursEnabled(true)
        assertTrue(vm.uiState.value.prefs!!.quietHoursEnabled)

        api.updateFailure = BackendException.Http(500, null, "boom")
        vm.setQuietEnd(LocalTime.of(8, 0))
        assertTrue(vm.uiState.value.saveFailed)
        assertEquals(LocalTime.of(7, 0), vm.uiState.value.prefs!!.quietEnd)
        vm.saveFailedShown()
        assertFalse(vm.uiState.value.saveFailed)
    }
}
