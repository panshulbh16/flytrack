import Foundation

// Provider quota protection as the app sees it (docs/LAUNCH_CORE_SPEC.md A.9). The server decides: the app only
// reads the `provider_budget` error of the search functions and the RPC `provider_status`, and shows what they
// say. It counts nothing and no numbers leave the server.

// MARK: - search errors

/// Maps an error answer of `search-flight` / `search-route` to a result.
/// - Parameters:
///   - status: the HTTP status.
///   - code: the `error` field of the function's JSON body, when there is one.
///   - message: the `message` field (technical English; only read to tell which input was refused).
///
/// `provider_budget` (HTTP 503) is checked before the generic server-error answer, so paused lookups never look
/// like a broken search and never like the user's own daily limit.
public func searchFailureResult(status: Int, code: String?, message: String?) -> SearchResult {
    if code == "not_found" { return .notFound }
    if code == "provider_budget" { return .providerBudget }
    if code == "rate_limited" || status == 429 { return .rateLimited }
    if code == "bad_input" {
        let text = (message ?? "").lowercased()
        if text.contains("date") { return .badInput(.date) }
        if text.contains("flight") { return .badInput(.flightNumber) }
        return .badInput(.other)
    }
    return .providerError
}

// MARK: - provider_status (after the MVP line)

/// `provider_status().state`.
public enum ProviderState: String, Sendable, Equatable {
    case ok
    /// Free polls are stretched or paused: "Live updates are slower than usual right now."
    case limited
    /// Every poll is paused: "Live updates are paused for now. Times may be out of date."
    case paused
}

/// Reads `{ "state": "ok" | "limited" | "paused", ... }`. Anything unreadable or unknown is `.ok`: no notice.
public func parseProviderState(_ data: Data) -> ProviderState {
    guard let object = JSON.object(from: data), let state = JSON.string(object["state"]) else { return .ok }
    switch state {
    case "limited": return .limited
    case "paused": return .paused
    default: return .ok
    }
}

/// At most one `provider_status` call per ten minutes per app session.
public let providerStatusMinGap: TimeInterval = 600

/// True when a new check may start: never checked, at least `minGap` after the last one began, or the clock went
/// backwards.
public func providerStatusDue(lastCheck: Date?, now: Date, minGap: TimeInterval = providerStatusMinGap) -> Bool {
    guard let lastCheck else { return true }
    return now.timeIntervalSince(lastCheck) >= minGap || now < lastCheck
}

/// The RPC `provider_status`. Nil for every failure (offline, not configured, an old server): failures are ignored.
@MainActor
public protocol ProviderStatusSource: AnyObject {
    func providerState() async -> ProviderState?
}

/// Holds the last known state for the whole app session. `checkIfDue()` is called when My flights refreshes and
/// when a flight detail opens; it asks the server at most once per ten minutes, and a failure changes nothing.
@MainActor
public final class ProviderStatusModel {
    public private(set) var state: ProviderState = .ok
    public var onChange: ((ProviderState) -> Void)?

    private let source: ProviderStatusSource
    private let clock: FlyClock
    private var lastCheck: Date?
    private var generation = 0

    public init(source: ProviderStatusSource, clock: FlyClock) {
        self.source = source
        self.clock = clock
    }

    public func checkIfDue() async {
        let now = clock.now()
        guard providerStatusDue(lastCheck: lastCheck, now: now) else { return }
        // Stamped before the call: a failing server is not asked again for ten minutes either.
        lastCheck = now
        let mine = generation
        guard let answer = await source.providerState() else { return }
        // The account changed while the call ran: the answer still describes the same shared budget, but a reset
        // must leave the notice hidden until the next check.
        guard mine == generation else { return }
        if answer != state {
            state = answer
            onChange?(answer)
        }
    }

    /// Sign-out, a user switch or account deletion: hide the notice and allow a fresh check.
    public func reset() {
        generation += 1
        lastCheck = nil
        if state != .ok {
            state = .ok
            onChange?(.ok)
        }
    }
}
