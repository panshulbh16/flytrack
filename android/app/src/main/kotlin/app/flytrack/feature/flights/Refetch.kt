package app.flytrack.feature.flights

import android.util.Log
import app.flytrack.data.repo.SettingsStore
import app.flytrack.feature.calendarimport.CalendarAutoPickup
import app.flytrack.feature.gmailimport.GMAIL_LOG_TAG
import app.flytrack.feature.gmailimport.GmailNotifier
import app.flytrack.feature.gmailimport.GmailScanner
import app.flytrack.feature.gmailimport.GmailSuggestionStore
import app.flytrack.feature.gmailimport.GmailSuggestions
import app.flytrack.feature.gmailimport.ScanResult
import app.flytrack.feature.gmailimport.TrackedKeysSource
import app.flytrack.feature.gmailimport.isGmailImportAvailable
import app.flytrack.feature.importticket.ImportToday
import dagger.Binds
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.first
import javax.inject.Inject

// Re-fetch on My flights (same as iOS refreshFlights): after the flights refresh, scan Gmail and the calendar now,
// ignoring their app-open throttles, and say what came of it in one line under the top bar.

/** One part of the Re-fetch line; the screen joins them with " · " (strings_flights.xml, same words as iOS). */
sealed interface RefetchPart {
    data object GmailReconnect : RefetchPart
    data object GmailUnavailable : RefetchPart
    data object GmailMoreToScan : RefetchPart
    data class GmailToReview(val count: Int) : RefetchPart
    data object GmailNoNew : RefetchPart
    data object GmailPending : RefetchPart
    data class CalendarToReview(val count: Int) : RefetchPart
    data object CalendarNoNew : RefetchPart
    data object CalendarUnavailable : RefetchPart
}

/**
 * The Re-fetch result line. No [parts]: neither Gmail nor the calendar is connected, so it reads "Flights updated.
 * Connect Gmail or your calendar…" and a tap opens the import screen ([asksToConnect]).
 */
data class RefetchSummary(val parts: List<RefetchPart>, val flightsFailed: Boolean = false) {
    val asksToConnect: Boolean get() = parts.isEmpty()
}

/**
 * The text decision. [gmail] is null when Gmail is not connected; [gmailToReview] counts the suggestions waiting on the
 * Found in Gmail card; [calendarToReview] counts the flights waiting on the calendar banner, earlier finds included, so
 * the line never says "no new flights" under a banner that has one. It is null when the calendar could not be read.
 */
fun refetchSummary(gmail: ScanResult?, gmailToReview: Int, calendarGranted: Boolean, calendarToReview: Int?): RefetchSummary {
    if (gmail == null && !calendarGranted) return RefetchSummary(emptyList())
    val gmailPart = when (gmail) {
        null -> null
        ScanResult.NeedsReconnect -> RefetchPart.GmailReconnect
        ScanResult.Offline -> RefetchPart.GmailUnavailable
        // As iOS: suggestions waiting come first, then "stopped early".
        ScanResult.Completed, ScanResult.Partial -> when {
            gmailToReview > 0 -> RefetchPart.GmailToReview(gmailToReview)
            gmail == ScanResult.Partial -> RefetchPart.GmailMoreToScan
            else -> RefetchPart.GmailNoNew
        }
        ScanResult.NotConnected -> RefetchPart.GmailPending
    }
    val calendarPart = when {
        !calendarGranted -> null
        calendarToReview == null -> RefetchPart.CalendarUnavailable
        calendarToReview == 0 -> RefetchPart.CalendarNoNew
        else -> RefetchPart.CalendarToReview(calendarToReview)
    }
    return RefetchSummary(listOfNotNull(gmailPart, calendarPart))
}

/** Steps 2 and 3 of Re-fetch: the Gmail and calendar scans. A seam so [FlightsViewModel] tests need no device. */
fun interface RefetchSources {
    suspend fun scan(): RefetchSummary
}

class DeviceRefetchSources @Inject constructor(
    private val gmail: GmailScanner,
    private val settings: SettingsStore,
    private val notifier: GmailNotifier,
    private val gmailStore: GmailSuggestionStore,
    private val trackedKeys: TrackedKeysSource,
    private val today: ImportToday,
    private val calendar: CalendarAutoPickup,
) : RefetchSources {
    override suspend fun scan(): RefetchSummary {
        val gmailResult = if (isGmailImportAvailable) scanGmail() else null
        val toReview = if (gmailResult == ScanResult.Completed || gmailResult == ScanResult.Partial) {
            GmailSuggestions.visible(gmailStore.all(), today.today(), trackedKeys.current()).size
        } else {
            0
        }
        val granted = calendar.hasPermission
        return refetchSummary(gmailResult, toReview, granted, if (granted) calendar.scanNow() else null)
    }

    /** As GmailAppOpenCheck, without its hourly throttle; null when not connected. Access lost: no scan. */
    private suspend fun scanGmail(): ScanResult? = try {
        when {
            settings.gmailAccountEmail.first() == null -> null
            settings.gmailNeedsReconnect.first() -> ScanResult.NeedsReconnect
            else -> {
                gmail.cleanup(notifier)
                gmail.scan().result
            }
        }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        // Class name only: a message could carry mail text.
        Log.w(GMAIL_LOG_TAG, "re-fetch scan failed: ${e.javaClass.simpleName}")
        ScanResult.Offline
    }
}

@Module
@InstallIn(SingletonComponent::class)
abstract class RefetchModule {
    @Binds
    abstract fun bindRefetchSources(impl: DeviceRefetchSources): RefetchSources
}
