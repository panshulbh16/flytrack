import Foundation

public enum TrackField: String, Sendable, Equatable {
    case pnr, seat, note
}

public enum ActionResult: Sendable, Equatable {
    case success
    case offline
    case notConfigured
    case notFound
    case trackingLimitReached
    case invalidInput(TrackField)
    case failed(String?)

    public var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

public enum BadInputReason: String, Sendable, Equatable {
    case flightNumber, date, other
}

public enum SearchResult: Sendable, Equatable {
    case found([Flight])
    case notFound
    case rateLimited
    /// The server's shared flight-data budget is paused for searches (`provider_budget`, HTTP 503;
    /// docs/LAUNCH_CORE_SPEC.md A.9). Nothing the user did and not their own limit: worth trying again later.
    case providerBudget
    case badInput(BadInputReason)
    case providerError
    case offline
    case notConfigured
}

public enum TrackResult: Sendable, Equatable {
    case tracked(TrackedFlight)
    case alreadyTracked(TrackedFlight)
    case trackingLimitReached(String?)
    case invalidInput(TrackField)
    case flightNotFound
    case offline
    case notConfigured
    case failed(String?)
}

public enum AuthResult: Sendable, Equatable {
    case success
    case offline
    case notConfigured
    /// The Apple or Google identity already belongs to another FlightNudge account.
    case identityInUse
    case failed(String?)

    public var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

public enum SessionState: Sendable, Equatable {
    case loading
    case notConfigured
    case signedOut
    case signedIn(userId: String, isAnonymous: Bool, email: String?)
}
