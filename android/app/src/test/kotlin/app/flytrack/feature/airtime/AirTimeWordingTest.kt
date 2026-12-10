package app.flytrack.feature.airtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Wording guards of docs/AIR_TIME_SPEC.md 9.3 and 11.2 (W1, W2): the feature is called Air Time, the old
 * name appears in no text a user can read, and the app ships English only. Reads the modules' own files;
 * the working directory of a unit test is the module directory.
 */
class AirTimeWordingTest {

    private data class Entry(val file: String, val name: String, val quantity: String?, val text: String)

    private val resDirs = listOf(File("src/main/res"), File("../wear/src/main/res"))

    private fun entries(res: File): List<Entry> {
        val builder = DocumentBuilderFactory.newInstance().newDocumentBuilder()
        val folders = res.listFiles { f -> f.isDirectory && f.name.startsWith("values") }.orEmpty()
        return folders.sortedBy { it.name }.flatMap { folder ->
            folder.listFiles { f -> f.name.startsWith("strings") && f.extension == "xml" }.orEmpty().sortedBy { it.name }.flatMap { file ->
                val children = builder.parse(file).documentElement.childNodes
                (0 until children.length).mapNotNull { children.item(it) as? Element }.flatMap { element ->
                    val name = element.getAttribute("name")
                    when (element.tagName) {
                        "string" -> listOf(Entry(file.path, name, null, element.textContent))
                        "plurals", "string-array" -> {
                            val items = element.getElementsByTagName("item")
                            (0 until items.length).map {
                                val item = items.item(it) as Element
                                Entry(file.path, name, item.getAttribute("quantity").ifEmpty { null }, item.textContent)
                            }
                        }
                        else -> emptyList()
                    }
                }
            }
        }
    }

    private val app: List<Entry> by lazy { entries(resDirs[0]) }

    private fun text(name: String): String = unescape(app.single { it.name == name && it.quantity == null }.text)

    /** Android resource escapes the tests care about. */
    private fun unescape(text: String): String = text.replace("\\'", "'").replace("\\\"", "\"")

    @Test
    fun `W1 no text says Passport`() {
        resDirs.forEach { assertTrue("${it.path} not found", it.isDirectory) }
        val all = resDirs.flatMap(::entries)
        assertTrue("no strings found", all.size > 500)
        val hits = all.filter { Regex("(?i)passport").containsMatchIn(it.text) }
        assertTrue("user-facing text still says Passport:\n" + hits.joinToString("\n") { "${it.file} ${it.name}: ${it.text}" }, hits.isEmpty())
    }

    @Test
    fun `W1 there is no Hindi folder and no other translation`() {
        resDirs.forEach { res ->
            assertFalse("${res.path}/values-hi must not exist", File(res, "values-hi").exists())
            val translated = res.listFiles { f -> f.isDirectory && Regex("values-[a-z]{2}(-r[A-Z]{2})?").matches(f.name) }.orEmpty()
            assertTrue("translated resources found: ${translated.toList()}", translated.isEmpty())
        }
    }

    @Test
    fun `W2 the renamed strings say Air Time`() {
        val expected = mapOf(
            "passport_title" to "Air Time",
            "passport_heading_all" to "Your Air Time",
            "passport_error_title" to "Couldn't load your Air Time",
            "billing_benefit_more_body" to
                "When to leave, connection help, airport trends, terminal maps, planes near me, plane change alerts, your full Air Time history and email import.",
            "calendarimport_section_past" to "Past · for your Air Time",
            "calendarimport_row_in_passport" to "In your Air Time",
            "calendarimport_progress_passport" to "Adding past flights to your Air Time…",
            "calendarimport_status_added" to "Added to Air Time",
            "calendarimport_done_passport_caption" to "Your Air Time",
            "calendarimport_done_open_passport" to "See my Air Time",
            "calendarimport_passport_remove" to "Remove from Air Time",
            "calendarimport_passport_remove_confirm" to "Remove this flight from your Air Time?",
            "calendarimport_passport_removed" to "Removed from your Air Time",
            "calendarimport_add_failed" to "Couldn't add to your Air Time. Check your connection and try again.",
            "search_past_title" to "Add a past flight (for Air Time)",
            "search_past_message" to "Search flights from the last 12 months. They go straight into your Air Time, without alerts.",
            "search_past_add" to "Add to Air Time",
            "search_past_add_description" to "Add %1\$s from %2\$s to %3\$s to your Air Time",
            "settings_sum_privacy" to "Flight sharing, Pro and Air Time",
            "social_share_passport_title" to "Share my Air Time with connections",
            "social_compare_action" to "Compare Air Time",
            "social_compare_not_shared_title" to "%1\$s isn't sharing their Air Time",
            "social_compare_not_shared_message" to "%1\$s can turn on \"Share my Air Time with connections\" in Settings. Then you can compare.",
        )
        expected.forEach { (name, english) -> assertEquals(name, english, text(name)) }
        val plurals = mapOf(
            "calendarimport_add_past" to ("Add %1\$d past flight to Air Time" to "Add %1\$d past flights to Air Time"),
            "calendarimport_done_added" to ("%1\$d flight added to your Air Time" to "%1\$d flights added to your Air Time"),
        )
        plurals.forEach { (name, forms) ->
            assertEquals(name, forms.first, app.single { it.name == name && it.quantity == "one" }.text)
            assertEquals(name, forms.second, app.single { it.name == name && it.quantity == "other" }.text)
        }
        // The rows of the removed Settings entry and the old Pro card are gone.
        listOf("settings_open_passport", "settings_open_passport_message", "passport_pro_title", "passport_pro_body").forEach { gone ->
            assertTrue("$gone should be deleted", app.none { it.name == gone })
        }
    }

    @Test
    fun `W2 the new strings exist with the agreed English text`() {
        val expected = mapOf(
            "shell_search" to "Search",
            "shell_search_a11y" to "Search or add a flight",
            "shell_profile_a11y" to "Profile and settings",
            "shell_profile_add_name" to "Add your name",
            "profile_edit_title" to "Edit profile",
            "shell_menu_manage_friends" to "Manage flight sharing",
            "shell_share_airtime_a11y" to "Share my Air Time",
            "flights_empty_title" to "Where to next?",
            "flights_empty_message" to "Tap Search and add your flight number. FlightNudge will watch the gate, delays and baggage belt for you.",
            "profile_name_label" to "Your name",
            "profile_name_helper" to "People you connect with see this name.",
            "profile_name_too_long" to "Use 40 characters or fewer",
            "profile_save" to "Save",
            "profile_saved" to "Saved",
            "profile_save_failed" to "Couldn't save your name. Try again.",
            "friendstab_add" to "Invite someone",
            "friendstab_empty_title" to "No shared flights yet",
            "friendstab_empty_body" to "Connect with the person flying to see when they take off and land. Shared flights appear here.",
            "friendstab_enter_code" to "Enter invite code",
            "airtime_chip_locked_a11y" to "%1\$d, older flights need Pro",
            "airtime_time_label" to "Time in the air",
            "airtime_field_distance" to "Distance",
            "airtime_distance_km" to "%1\$s km",
            "airtime_earth_laps" to "%1\$s× around the world",
            "airtime_open_routemap" to "Route map and all stats",
            "airtime_delay_avg" to "Late flights arrived %1\$s late on average",
            "airtime_delay_none" to "Every flight arrived on time",
            "airtime_delay_unknown" to "No arrival times yet. Delays show up after flights you track have landed.",
            "airtime_plane_caption" to "Most-flown plane",
            "airtime_pro_title" to "See your full Air Time",
            "airtime_pro_body" to "The free plan covers your last 12 months. FlightNudge Pro adds every older flight to your map and numbers.",
            "airtime_log_title" to "Flight log",
            "airtime_log_see_all" to "See all",
            "airtime_share_text" to "My Air Time on FlightNudge: %1\$s flights, %2\$s km.",
            "airtime_card_in_the_air" to "in the air",
            "flightlog_search_hint" to "Search flights, cities, airlines",
            "flightlog_sort_date" to "Date",
            "flightlog_sort_from" to "From",
            "flightlog_sort_to" to "To",
            "flightlog_sort_airline" to "Airline",
            "flightlog_sort_plane" to "Plane",
            "flightlog_sort_reg" to "Plane registration",
            "flightlog_sort_newest_a11y" to "Date, newest first",
            "flightlog_sort_oldest_a11y" to "Date, oldest first",
            "flightlog_group_unknown" to "Not known",
            "flightlog_group_place" to "%1\$s · %2\$s",
            "flightlog_row_cities" to "%1\$s to %2\$s",
            "flightlog_row_a11y" to "%1\$s, %2\$s to %3\$s, %4\$s",
            "flightlog_from_calendar_a11y" to "added from your calendar",
            "flightlog_no_results_title" to "No flights match",
            "flightlog_no_results_body" to "Try a flight number, a city or an airline.",
            "flightlog_more_failed" to "Couldn't load more flights.",
            "routemap_title" to "Route map",
            "routemap_countries_a11y" to "Countries: %1\$s",
            "routemap_more" to "+%1\$d",
            "routemap_since" to "Flying with FlightNudge since %1\$s",
            "routemap_map_a11y" to "Map of your routes: %1\$d routes between %2\$d airports",
            "routemap_capped" to "Showing your %1\$d most-flown routes",
            "routemap_empty" to "Routes show up here after your first flight.",
            "routemap_year_section" to "Year in the air",
            "delayreport_title" to "Delay report",
            "delayreport_pct" to "%1\$d%%",
            "delayreport_pct_caption" to "of your flights arrived late",
            "delayreport_pct_detail" to "%1\$d of %2\$d flights arrived 15 minutes or more after the planned time",
            "delayreport_share_of_air" to "That is %1\$d%% of your time in the air",
            "delayreport_share_small" to "That is less than 1% of your time in the air",
            "delayreport_worst_detail" to "%1\$s · %2\$s → %3\$s · %4\$s",
            "delayreport_airlines_title" to "Airlines by time lost",
            "delayreport_airline_detail" to "%1\$d of %2\$d flights late",
            "delayreport_airline_a11y" to "%1\$s, %2\$s lost, %3\$d of %4\$d flights late",
            "delayreport_empty_title" to "No delays to report",
            "delayreport_empty_body" to "Delays show up after flights you track have landed.",
            // Reused keys the new screens depend on.
            "flights_title" to "My flights",
            "friends_title" to "Family flights",
            "passport_tab_overview_all" to "All time",
            "passport_tab_overview_last12" to "Last 12 months",
            "passport_total_delay" to "Time lost to delays",
            "passport_worst_delay" to "Longest delay",
            "passport_card_footer" to "Tracked with FlightNudge",
            "passport_pro_action" to "See plans",
            "action_retry" to "Try again",
        )
        expected.forEach { (name, english) -> assertEquals(name, english, text(name)) }
    }

    @Test
    fun `W2 plurals have one and other`() {
        val expected = mapOf(
            "airtime_long_haul" to ("%1\$d long-haul" to "%1\$d long-haul"),
            "airtime_flights_count" to ("%1\$d flight" to "%1\$d flights"),
            "flightlog_hidden" to ("%1\$d older flight is in Pro" to "%1\$d older flights are in Pro"),
            "delayreport_unknown" to
                ("%1\$d flight has no arrival time and is left out." to "%1\$d flights have no arrival time and are left out."),
        )
        expected.forEach { (name, forms) ->
            val items = app.filter { it.name == name }
            assertEquals(name, setOf("one", "other"), items.mapNotNull { it.quantity }.toSet())
            assertEquals(name, forms.first, items.single { it.quantity == "one" }.text)
            assertEquals(name, forms.second, items.single { it.quantity == "other" }.text)
        }
    }

    @Test
    fun `the unit strings match the English words the formatters are tested with`() {
        fun fill(name: String, vararg args: Int): String =
            args.foldIndexed(text(name)) { i, acc, value -> acc.replace("%${i + 1}\$d", value.toString()) }
        val words = AirTimeWords.English
        assertEquals(words.daysHours(11, 15), fill("airtime_time_dh", 11, 15))
        assertEquals(words.hoursMinutes(21, 24), fill("airtime_time_hm", 21, 24))
        assertEquals(words.minutesOnly(45), fill("airtime_time_m", 45))
        assertEquals(words.unitHours(12), fill("airtime_unit_h", 12))
        assertEquals(words.unitMinutes(52), fill("airtime_unit_min", 52))
        assertEquals(words.hoursAndMinutes(1, 12), fill("airtime_duration_h_min", 1, 12))
    }

    @Test
    fun `no string key is defined twice`() {
        val twice = app.filter { it.quantity == null }.groupBy { it.name }.filterValues { it.size > 1 }.keys
        assertTrue("duplicate keys: $twice", twice.isEmpty())
    }
}
