package app.flytrack.feature.settings

// One-line summaries under the six top-level Settings rows (docs/UI_LIVELY_SPEC.md 7.3). Pure: the screen only
// words them. Values the top-level screen does not already have are passed as false/null, which falls back to
// the default line; the top level never asks the network for a summary.

/** "Alerts & notifications" row. */
sealed interface AlertsSummary {
    /** The phone blocks FlightNudge's notifications. */
    data object Off : AlertsSummary

    /** [enabled] of [total] alert switches on; [quiet] = (from, until) when quiet hours are set. */
    data class On(val enabled: Int, val total: Int, val quiet: Pair<String, String>?) : AlertsSummary
}

fun alertsSummary(enabled: Int, total: Int, quietFrom: String?, quietUntil: String?, notificationsOff: Boolean): AlertsSummary =
    if (notificationsOff) {
        AlertsSummary.Off
    } else {
        AlertsSummary.On(enabled, total, if (quietFrom != null && quietUntil != null) quietFrom to quietUntil else null)
    }

/** Where flights are imported from, in the order the summary lists them. */
enum class ImportSource { CALENDAR, GMAIL, TRIPIT, EMAIL }

/** The connected import sources; empty = the default line ("Calendar, Gmail, TripIt and email"). */
fun importsSummary(calendarAutoCheck: Boolean, gmailConnected: Boolean, tripItConnected: Boolean, emailForwarding: Boolean): List<ImportSource> =
    buildList {
        if (calendarAutoCheck) add(ImportSource.CALENDAR)
        if (gmailConnected) add(ImportSource.GMAIL)
        if (tripItConnected) add(ImportSource.TRIPIT)
        if (emailForwarding) add(ImportSource.EMAIL)
    }

enum class PlanBadge { PRO, FREE }

fun accountSummary(isPro: Boolean): PlanBadge = if (isPro) PlanBadge.PRO else PlanBadge.FREE

/** The six subcategory screens; [route] is the navigation argument. */
enum class SettingsPageKind(val route: String) {
    ACCOUNT("account"),
    ALERTS("alerts"),
    IMPORTS("imports"),
    PRIVACY("privacy"),
    TRAVEL("travel"),
    APPEARANCE("appearance");

    companion object {
        fun fromRoute(route: String?): SettingsPageKind? = entries.firstOrNull { it.route == route }
    }
}
