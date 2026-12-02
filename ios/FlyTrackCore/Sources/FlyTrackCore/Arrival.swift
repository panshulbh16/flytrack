import Foundation

// The landed / baggage-belt moment (docs/UI_LIVELY_SPEC.md section 6): from touchdown until 45 minutes after the
// plane reaches the gate, the home hero and the top of the detail screen show the belt big. Same rules as Android's
// ArrivalMoment.kt.

/// How long after on-block the bags usually reach the belt.
public let arrivalBagsDelay: TimeInterval = 10 * 60
/// The moment ends this long after on-block...
public let arrivalWindowAfterOnBlock: TimeInterval = 45 * 60
/// ...or, when on-block is unknown, this long after landing.
public let arrivalWindowAfterLanding: TimeInterval = 60 * 60

public struct ArrivalInputs: Hashable, Sendable {
    /// Touchdown: runway time, else the actual arrival, else (status landed / arrived) the expected arrival.
    public var landedAt: Date?
    /// At the arrival gate (on-block).
    public var onBlockAt: Date?
    public var atGate: Bool
    public var belt: String?
    /// The belt was just announced (the change tracker reports it).
    public var beltIsNew: Bool
    public var arrTerminal: String?
    /// Cancelled or diverted flights have no belt moment.
    public var excluded: Bool

    public init(
        landedAt: Date?, onBlockAt: Date?, atGate: Bool, belt: String?, beltIsNew: Bool = false,
        arrTerminal: String? = nil, excluded: Bool = false
    ) {
        self.landedAt = landedAt
        self.onBlockAt = onBlockAt
        self.atGate = atGate
        self.belt = belt
        self.beltIsNew = beltIsNew
        self.arrTerminal = arrTerminal
        self.excluded = excluded
    }
}

public enum ArrivalMoment: Hashable, Sendable {
    case none
    /// Landed, not at the gate yet.
    case taxiing(landedAt: Date)
    /// At the gate, no belt yet. `bagsExpectedAt` is on-block + 10 min (nil when on-block is unknown).
    case awaitingBelt(landedAt: Date, bagsExpectedAt: Date?)
    case belt(String, terminal: String?, isNew: Bool, landedAt: Date)

    public var landedAt: Date? {
        switch self {
        case .none: nil
        case .taxiing(let at): at
        case .awaitingBelt(let at, _): at
        case .belt(_, _, _, let at): at
        }
    }

    public var isActive: Bool {
        if case .none = self { return false }
        return true
    }
}

public func arrivalMoment(_ input: ArrivalInputs, now: Date) -> ArrivalMoment {
    guard !input.excluded, let landedAt = input.landedAt, now >= landedAt else { return .none }
    let end = input.onBlockAt.map { $0.addingTimeInterval(arrivalWindowAfterOnBlock) }
        ?? landedAt.addingTimeInterval(arrivalWindowAfterLanding)
    if now >= end { return .none }
    if let belt = input.belt {
        return .belt(belt, terminal: input.arrTerminal, isNew: input.beltIsNew, landedAt: landedAt)
    }
    if input.atGate {
        return .awaitingBelt(landedAt: landedAt, bagsExpectedAt: input.onBlockAt.map { $0.addingTimeInterval(arrivalBagsDelay) })
    }
    return .taxiing(landedAt: landedAt)
}

public extension Flight {
    func arrivalInputs(newFields: Set<FlightField>) -> ArrivalInputs {
        let landedStatus = status == .landed || status == .arrived
        let landedAt = arrRunwayAt ?? actArr ?? (landedStatus ? (estArr ?? schedArr) : nil)
        return ArrivalInputs(
            landedAt: landedAt,
            onBlockAt: arrOnblockAt,
            atGate: arrOnblockAt != nil || status == .arrived,
            belt: value(of: .baggageBelt),
            beltIsNew: newFields.contains(.baggageBelt),
            arrTerminal: value(of: .arrTerminal),
            excluded: status == .cancelled || status == .diverted
        )
    }
}
