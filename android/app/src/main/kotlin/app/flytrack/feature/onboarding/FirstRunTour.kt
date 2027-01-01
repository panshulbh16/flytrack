package app.flytrack.feature.onboarding

/**
 * The first-run tour: three cards shown once per install, over the Flights screen
 * (docs/UI_FRIENDLY_PASS.md section 7). Pure decisions only; the UI is in FirstRunTourScreen.kt.
 */
enum class TourDecision {
    /** Not known yet (the cached flight count has not loaded): show nothing, decide again later. */
    WAIT,

    /** Show the tour now. */
    SHOW,

    /** The user already has flights (an upgrade): never show it, and remember that. */
    MARK_SEEN_SILENTLY,

    /** Show nothing (already seen, or this launch came from a link or notification). */
    NONE,
}

/** What the big button on a card does. */
enum class TourPrimaryAction { ADD_BY_NUMBER, NEXT, FIND_MY_FLIGHTS }

/** The number of cards. */
const val TOUR_PAGES = 3

/**
 * Whether to show the tour. A launch from a link or notification ([openedFromLink]) does not mark
 * it seen, so it waits for the next plain launch.
 */
fun tourDecision(seen: Boolean, trackedFlightCount: Int?, openedFromLink: Boolean): TourDecision = when {
    seen -> TourDecision.NONE
    trackedFlightCount == null -> TourDecision.WAIT
    trackedFlightCount > 0 -> TourDecision.MARK_SEEN_SILENTLY
    openedFromLink -> TourDecision.NONE
    else -> TourDecision.SHOW
}

/** The last card's button opens Find my flights; the others go to the next card. */
fun tourPrimaryAction(page: Int): TourPrimaryAction =
    when {
        page == 0 -> TourPrimaryAction.ADD_BY_NUMBER
        page >= TOUR_PAGES - 1 -> TourPrimaryAction.FIND_MY_FLIGHTS
        else -> TourPrimaryAction.NEXT
    }

/** "Skip" is on every card but the last, which has "Not now" instead. */
fun tourShowsSkip(page: Int): Boolean = page < TOUR_PAGES - 1

/**
 * Whether a launch came from a link or a notification rather than the launcher icon: anything but a
 * plain `MAIN` intent, an intent with data (friend invite, gift, TripIt), or one naming a flight or a
 * Gmail suggestion (push and notification taps).
 */
fun isLinkLaunch(action: String?, data: String?, flightId: String?, gmailSuggestionId: String?): Boolean =
    (action != null && action != ACTION_MAIN) || !data.isNullOrBlank() || flightId != null || gmailSuggestionId != null

private const val ACTION_MAIN = "android.intent.action.MAIN"

/**
 * How the current launch started, set by MainActivity for each new intent. Process-wide on purpose:
 * the tour only needs to know about this launch, and a new process starts with a plain launch.
 */
internal class TourExitGate(private val generation: Any) {
    private var consumed = false
    fun take(current: Any?, atRoot: Boolean): Boolean {
        if (consumed || current !== generation || !atRoot) return false
        consumed = true
        return true
    }
}

object FirstRunLaunch {
    @Volatile internal var closed = false
    @Volatile
    var openedFromLink: Boolean = false
        private set

    fun noteLaunch(action: String?, data: String?, flightId: String?, gmailSuggestionId: String?) {
        openedFromLink = isLinkLaunch(action, data, flightId, gmailSuggestionId)
    }
}
