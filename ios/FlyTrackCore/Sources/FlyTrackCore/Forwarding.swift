import Foundation

// Import by email (docs/LAUNCH_CORE_SPEC.md C.7 and C.9). The server decides everything; the app only shows what
// `my_forwarding_status()` says. Same rules as Android's ForwardingRepository.kt.

/// Gmail asked "may I forward to this address?" and is waiting for the user to confirm.
public struct ForwardingConfirmation: Hashable, Sendable, Identifiable {
    public var id: Int
    /// 6 to 12 digits, or nil when the email carried none.
    public var code: String?
    public var link: String
    /// The Gmail account, already masked by the server ("as•••@gmail.com"), or nil.
    public var account: String?
    public var receivedAt: Date?
    public var expiresAt: Date?

    public init(id: Int, code: String?, link: String, account: String?, receivedAt: Date? = nil, expiresAt: Date? = nil) {
        self.id = id
        self.code = code
        self.link = link
        self.account = account
        self.receivedAt = receivedAt
        self.expiresAt = expiresAt
    }

    /// The link may be opened: only Google's own two mail hosts, over https.
    public var canOpenLink: Bool { isGmailConfirmLink(link) }
}

/// One forwarded email and what became of it.
public struct ForwardingImport: Hashable, Sendable, Identifiable {
    public var id: Int
    public var receivedAt: Date?
    public var fromDomain: String?
    public var status: String
    public var flightsAdded: Int
    /// `email_imports.error`, passed through by the server.
    public var reason: String?

    public init(id: Int, receivedAt: Date?, fromDomain: String?, status: String, flightsAdded: Int, reason: String?) {
        self.id = id
        self.receivedAt = receivedAt
        self.fromDomain = fromDomain
        self.status = status
        self.flightsAdded = flightsAdded
        self.reason = reason
    }

    public var outcome: ForwardingOutcome { forwardingOutcome(status: status, reason: reason, flightsAdded: flightsAdded) }
}

/// `my_forwarding_status()`.
public struct ForwardingStatus: Hashable, Sendable {
    public var address: String
    public var confirmation: ForwardingConfirmation?
    public var imports: [ForwardingImport]
    /// False when the server does not have `my_forwarding_status` yet and only the address could be read: the
    /// confirmation card and the recent imports are then not drawn at all.
    public var detailsAvailable: Bool

    public init(address: String, confirmation: ForwardingConfirmation? = nil, imports: [ForwardingImport] = [], detailsAvailable: Bool = true) {
        self.address = address
        self.confirmation = confirmation
        self.imports = imports
        self.detailsAvailable = detailsAvailable
    }
}

/// What one row of "Recent imports" says.
public enum ForwardingOutcome: Hashable, Sendable {
    case added(Int)
    case alreadyTracked
    case noFlights
    case notPro
    case trackingLimit
    case tooLarge
    /// The check could not be done (paused lookups, search trouble, too many emails, unknown): forward it again later.
    case retry
}

/// The table of C.9. Unknown statuses and reasons end in `.retry`.
public func forwardingOutcome(status: String?, reason: String?, flightsAdded: Int) -> ForwardingOutcome {
    switch status {
    case "added": return flightsAdded >= 1 ? .added(flightsAdded) : .alreadyTracked
    case "no_flights": return .noFlights
    case "not_pro": return .notPro
    case "error":
        switch reason {
        case "tracking_limit": return .trackingLimit
        case "too_large": return .tooLarge
        default: return .retry
        }
    default: return .retry
    }
}

private let gmailLinkPrefixes = ["https://mail.google.com/", "https://mail-settings.google.com/"]

/// The link-host guard of C.9: the app opens a confirmation link only on Google's two mail hosts. A prefix check
/// on the whole origin including the slash, so "https://mail.google.com.evil.example/" does not pass.
public func isGmailConfirmLink(_ link: String?) -> Bool {
    guard let link, !link.isEmpty else { return false }
    if link.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) { return false }
    return gmailLinkPrefixes.contains { link.hasPrefix($0) }
}

/// At most this many rows of "Recent imports".
public let forwardingMaxRecentImports = 10

/// Reads the JSON of `my_forwarding_status()`. Unknown fields are ignored; a confirmation or an import row the app
/// cannot read is left out, not fatal. Nil when the body is not an object or has no usable address.
public func parseForwardingStatus(_ data: Data) -> ForwardingStatus? {
    guard let root = JSON.object(from: data) else { return nil }
    func text(_ value: Any?) -> String? {
        guard let trimmed = JSON.string(value)?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
    /// A JSON integer: not a string, not a boolean, not a fraction.
    func whole(_ value: Any?) -> Int? {
        if value is String { return nil }
        return JSON.int(value)
    }
    guard let address = text(root["address"]), isForwardingAddress(address) else { return nil }

    var confirmation: ForwardingConfirmation?
    if let c = JSON.object(root["confirmation"]), let id = whole(c["id"]), let link = text(c["link"]) {
        let code = text(c["code"]).flatMap { RE.contains("^[0-9]{6,12}$", in: $0) ? $0 : nil }
        confirmation = ForwardingConfirmation(
            id: id, code: code, link: link, account: text(c["account"]),
            receivedAt: parseInstant(text(c["received_at"])), expiresAt: parseInstant(text(c["expires_at"]))
        )
    }

    var imports: [ForwardingImport] = []
    for item in root["imports"] as? [Any] ?? [] {
        guard let row = item as? [String: Any], let id = whole(row["id"]), let status = text(row["status"]) else { continue }
        imports.append(ForwardingImport(
            id: id, receivedAt: parseInstant(text(row["received_at"])), fromDomain: text(row["from_domain"]),
            status: status, flightsAdded: max(0, whole(row["flights_added"]) ?? 0), reason: text(row["reason"])
        ))
        if imports.count == forwardingMaxRecentImports { break }
    }
    return ForwardingStatus(address: address, confirmation: confirmation, imports: imports)
}

/// PostgREST answers 404 with code PGRST202 for a function it does not know.
public func isMissingRpc(status: Int?, code: String?) -> Bool {
    code == "PGRST202" || status == 404
}

// MARK: - loading

/// `my_forwarding_status()` and `dismiss_forwarding_confirmation(p_id)`. Never throws.
@MainActor
public protocol ForwardingStatusSource: AnyObject {
    /// One call. When the server does not have the RPC yet (HTTP 404 / PGRST202) the adapter falls back to
    /// `my_forwarding_address` and answers with `detailsAvailable = false`.
    func status() async -> RemoteResult<ForwardingStatus>
    /// "I've confirmed".
    func dismissConfirmation(id: Int) async -> RemoteResult<Bool>
}

/// What the forwarding screen shows.
public enum ForwardingLoad: Equatable, Sendable {
    case loading
    case ready(ForwardingStatus)
    case offline
    case notConfigured
    case failed
}

public func forwardingLoad(_ result: RemoteResult<ForwardingStatus>) -> ForwardingLoad {
    switch result {
    case .ok(let status): return .ready(status)
    case .offline: return .offline
    case .notConfigured: return .notConfigured
    case .refused, .failed: return .failed
    }
}

/// The state behind the forwarding screen: one call on open and on refresh; "I've confirmed" removes the card.
@MainActor
public final class ForwardingModel {
    public private(set) var load: ForwardingLoad = .loading
    /// A refresh is running over content that is already on screen.
    public private(set) var isRefreshing = false
    public var onChange: (() -> Void)?

    private let source: ForwardingStatusSource
    private var generation = 0

    public init(source: ForwardingStatusSource) {
        self.source = source
    }

    /// On open and on "Try again": the loading state shows unless something is already on screen.
    public func reload() async {
        generation += 1
        let mine = generation
        if case .ready = load {
            isRefreshing = true
        } else {
            load = .loading
        }
        onChange?()
        let result = forwardingLoad(await source.status())
        guard mine == generation else { return }
        isRefreshing = false
        // A refresh that fails keeps what is on screen.
        if case .ready = load {
            if case .ready = result { load = result }
        } else {
            load = result
        }
        onChange?()
    }

    /// "I've confirmed": the card goes at once; the server is told, and a failure only means the card comes back
    /// with the next refresh.
    public func dismissConfirmation() async {
        guard case .ready(var status) = load, let confirmation = status.confirmation else { return }
        status.confirmation = nil
        load = .ready(status)
        onChange?()
        _ = await source.dismissConfirmation(id: confirmation.id)
    }
}
