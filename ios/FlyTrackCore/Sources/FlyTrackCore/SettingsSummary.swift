import Foundation

// One-line summaries under the six Settings rows (docs/UI_LIVELY_SPEC.md 7.3). Pure: the screen passes what its
// already-loaded stores know, and `false` / nil for the rest (no network calls at the top level).

public struct QuietRange: Hashable, Sendable {
    /// "23:00"
    public var from: String
    /// "07:00"
    public var until: String

    public init(from: String, until: String) {
        self.from = from
        self.until = until
    }
}

public enum AlertsSummary: Hashable, Sendable {
    /// Notifications are off for the app: shown as a problem.
    case off
    /// `enabled` of `total` alert groups on, and the quiet hours when they are on.
    case on(enabled: Int, total: Int, quiet: QuietRange?)
}

public func alertsSummary(enabled: Int, total: Int, quietFrom: String?, quietUntil: String?, notificationsOff: Bool) -> AlertsSummary {
    if notificationsOff { return .off }
    let quiet: QuietRange? = if let quietFrom, let quietUntil { QuietRange(from: quietFrom, until: quietUntil) } else { nil }
    return .on(enabled: enabled, total: total, quiet: quiet)
}

public enum ImportSource: String, CaseIterable, Sendable {
    case calendar, gmail, tripIt, email
}

/// The connected import sources in display order; empty means the screen shows its default line.
public func importsSummary(calendarAutoCheck: Bool, gmailConnected: Bool, tripItConnected: Bool, emailForwarding: Bool) -> [ImportSource] {
    var sources: [ImportSource] = []
    if calendarAutoCheck { sources.append(.calendar) }
    if gmailConnected { sources.append(.gmail) }
    if tripItConnected { sources.append(.tripIt) }
    if emailForwarding { sources.append(.email) }
    return sources
}

public enum PlanBadge: String, Sendable {
    case free, pro
}

public func accountSummary(isPro: Bool) -> PlanBadge { isPro ? .pro : .free }
