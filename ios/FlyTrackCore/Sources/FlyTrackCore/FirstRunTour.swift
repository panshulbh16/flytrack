import Foundation

// docs/UI_FRIENDLY_PASS.md 7.4: the first-run tour (3 cards, shown once). Pure logic, the same as Android's
// `feature/onboarding/FirstRunTour.kt`.

/// What the Flights screen does about the tour on this appearance.
public enum TourDecision: String, Sendable, Equatable {
    /// The tracked-flight cache isn't loaded yet: decide later.
    case wait
    /// Show the tour now.
    case show
    /// The person already has flights (an upgrade): set the flag without showing the tour.
    case markSeenSilently
    /// Nothing to do: already seen, or this launch came from a link or notification (show it next time).
    case none
}

/// - Parameters:
///   - seen: the `first_run_tour_seen` flag.
///   - trackedFlightCount: the cached number of tracked flights, or nil while the cache is loading.
///   - openedFromLink: this launch came from a link or a notification tap.
public func tourDecision(seen: Bool, trackedFlightCount: Int?, openedFromLink: Bool) -> TourDecision {
    if seen { return .none }
    guard let count = trackedFlightCount else { return .wait }
    if count > 0 { return .markSeenSilently }
    if openedFromLink { return .none }
    return .show
}

/// The number of tour cards.
public let tourPages = 3

/// The primary button of a tour card.
public enum TourPrimaryAction: String, Sendable, Equatable {
    /// "Next": go to the following card.
    case next
    /// "Find my flights": the last card opens the calendar finder.
    case findMyFlights
}

public func tourPrimaryAction(page: Int) -> TourPrimaryAction {
    page >= tourPages - 1 ? .findMyFlights : .next
}

/// Cards 1-2 show "Skip"; the last card has "Not now" instead.
public func tourShowsSkip(page: Int) -> Bool {
    page < tourPages - 1
}
