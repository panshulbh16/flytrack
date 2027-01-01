import Foundation

// docs/UI_FRIENDLY_PASS.md 7.4: the first-run tour (3 cards, shown once). Eligibility is shared with Android.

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
    /// Open a blank flight-number form.
    case addByNumber
}

public func tourPrimaryAction(page: Int) -> TourPrimaryAction {
    page >= tourPages - 1 ? .addByNumber : .next
}

/// Cards 1-2 show "Skip"; the last card has "Not now" instead.
public func tourShowsSkip(page: Int) -> Bool {
    page < tourPages - 1
}

public enum TourExit: Sendable, Equatable {
    case addByNumber, findMyFlights, dismissed
}

/// One cover, one exit. The presenting screen owns navigation after dismissal.
public struct TourPresentation: Sendable {
    private var owner: String?
    private var pending: TourExit?

    public init() {}

    public mutating func begin(owner: String) {
        self.owner = owner
        pending = nil
    }

    public mutating func finish(_ exit: TourExit) -> Bool {
        guard owner != nil, pending == nil else { return false }
        pending = exit
        return true
    }

    public mutating func consume(currentOwner: String?, atFlightsRoot: Bool) -> TourExit? {
        defer { owner = nil; pending = nil }
        guard let owner, owner == currentOwner, atFlightsRoot else { return nil }
        return pending ?? .dismissed
    }
}

/// A number search from this tour, never a restored or already tracked result.
@MainActor
public final class FirstSaveAlerts {
    public struct Receipt: Hashable, Sendable {
        public let token: UUID
        public let owner: String
        public let flight: String
        public let tracking: String
    }

    private var entry: (UUID, String)?
    public private(set) var receipt: Receipt?
    private var offered = false
    private var used = false
    private var busy = false
    public init() {}

    public func begin(exit: TourExit, owner: String?, newAccount: Bool, priorChoice: Bool) -> UUID? {
        guard !used else { return nil }
        used = true
        guard exit == .addByNumber, newAccount, !priorChoice, let owner, !owner.isEmpty else { return nil }
        let token = UUID()
        entry = (token, owner)
        return token
    }

    public private(set) var managementEpoch = UUID()

    public func invalidate() {
        managementEpoch = UUID()
        entry = nil
        receipt = nil
    }

    /// A deliberate action from an owned saved detail. Never creates a first-save receipt.
    public func enableManaged(_ target: SavedAlertTarget, current: () -> SavedAlertTarget?,
                              priorChoice alreadyRequested: () -> Bool, read: () async -> NotificationHealth.Authorization,
                              persist: () -> Void, request: () async -> Void) async {
        guard !busy, target.epoch == managementEpoch, current() == target, !alreadyRequested() else { return }
        busy = true
        defer { busy = false }
        guard await read() == .notDetermined, !Task.isCancelled, target.epoch == managementEpoch,
              current() == target, !alreadyRequested() else { return }
        invalidate()
        persist()
        await request()
    }

    public func inserted(token: UUID?, proof: FlightReconciliation.Proof?, row: TrackedFlight,
                         flight: Flight?, now: Date) {
        guard let (expected, owner) = entry else { return }
        entry = nil
        guard token == expected, proof?.owner == owner, proof?.total == 0,
              row.userId.lowercased() == owner, !row.isArchived, row.source == .manual,
              !row.id.isEmpty, let flight, flight.id == row.flightId, Self.upcoming(flight, now: now) else { return }
        receipt = Receipt(token: expected, owner: owner, flight: flight.id, tracking: row.id)
    }

    public static func upcoming(_ flight: Flight, now: Date) -> Bool {
        [.scheduled, .checkIn, .boarding].contains(flight.status) && flight.actDep == nil &&
            flight.actArr == nil && (flight.bestDeparture ?? .distantPast) > now
    }

    public func show(_ item: Receipt, stable: Bool, undecided: Bool, priorChoice: Bool) -> Bool {
        guard receipt == item, !offered, !busy, stable, undecided, !priorChoice else { return false }
        offered = true
        return true
    }

    public func deferOffer(_ item: Receipt, persist: () -> Void) {
        guard receipt == item, offered else { return }
        invalidate()
        persist()
    }

    /// All device prompts share one reservation across suspension points.
    public func enable(_ item: Receipt, valid: () -> Bool, undecided: () async -> Bool,
                       persist: () -> Void, request: () async -> Void) async {
        guard !busy, offered, receipt == item, valid() else { return }
        busy = true
        defer { busy = false }
        guard await undecided(), !Task.isCancelled, receipt == item, valid() else { invalidate(); return }
        invalidate()
        persist()
        await request()
    }

    public func pickup(_ operation: () async throws -> Bool) async rethrows -> Bool {
        guard !busy else { return false }
        invalidate()
        busy = true
        defer { busy = false }
        return try await operation()
    }
}

/// A view-scoped identity. Restoration is allowed for manual management, never credited as a save.
public struct SavedAlertTarget: Equatable, Sendable {
    let epoch: UUID
    private let owner: String
    private let row: String
    private let flight: String
    private let screen: UUID

    public init?(session: SessionState, verifiedOwner: String?, flight: String, rows: [TrackedFlight],
                 epoch: UUID, screen: UUID) {
        let matches = rows.filter { $0.flightId == flight }
        guard case let .signedIn(id, false, _) = session, !id.isEmpty, !flight.isEmpty,
              verifiedOwner?.lowercased() == id.lowercased(), matches.count == 1,
              let record = matches.first, !record.isArchived, !record.id.isEmpty,
              record.userId.lowercased() == id.lowercased() else { return nil }
        self.epoch = epoch
        self.screen = screen
        self.owner = id.lowercased()
        self.row = record.id
        self.flight = flight
    }
}
