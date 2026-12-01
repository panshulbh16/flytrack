import Foundation

// Calendar import v2 bulk add (docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 5): past finds to the logbook in one call
// per 200, then upcoming finds through the normal search-and-track path, strictly one at a time. Same rules as
// Android's CalendarBulk.kt.

/// At most this many upcoming flights are searched per run (the soonest selected ones).
public let calendarMaxTrackPerRun = 20

/// Three provider errors in a row stop a run.
let calendarMaxFailuresInARow = 3

/// The live status of a row during and after a run.
public enum CalendarRowStatus: String, Sendable, Equatable {
    case searching
    case trackedNow
    case added
    case inPassport
    case pickOne
    case notFound
    case limit
    case offline
    case failed
    case trackingLimit
    case failedPast

    /// Finished for good: no longer selectable.
    public var isDone: Bool { self == .trackedNow || self == .added || self == .inPassport }

    /// The row now opens Add flight by number.
    public var needsPick: Bool { self == .pickOne || self == .notFound }

    /// The row can be retried with the primary button.
    public var isRetry: Bool {
        self == .limit || self == .offline || self == .failed || self == .trackingLimit || self == .failedPast
    }
}

/// What the resolver needs of an upcoming row (a `CalendarFind` or a banner entry).
public struct CalendarUpcomingRow: Hashable, Sendable {
    public var id: String
    public var flight: String
    public var date: LocalDate
    public var fromIata: String?
    public var toIata: String?

    public init(id: String, flight: String, date: LocalDate, fromIata: String?, toIata: String?) {
        self.id = id
        self.flight = flight
        self.date = date
        self.fromIata = fromIata
        self.toIata = toIata
    }

    /// Add flight by number (section 3.5, after `pickOne` / `notFound`).
    public var numberPrefill: AddFlightPrefill { AddFlightPrefill(flight: flight, date: date.iso, source: .calendar) }
}

extension CalendarFind {
    public var upcomingRow: CalendarUpcomingRow? {
        flight.map { CalendarUpcomingRow(id: id, flight: $0, date: date, fromIata: from?.iata, toIata: to?.iata) }
    }
}

/// Maps one `add_logbook_legs` result to a row status (section 5.2).
public func calendarRowStatus(_ result: LogbookLegResult) -> CalendarRowStatus {
    switch result {
    case .inserted: return .added
    case .skipped(let reason): return reason == "duplicate" || reason == "tracked" ? .inPassport : .failedPast
    }
}

/// Runs the two parts of a bulk add. Statuses are reported through callbacks as they change.
@MainActor
public final class CalendarBulkRunner {
    private let flights: FlightRepository
    private let logbook: LogbookRepository

    public init(flights: FlightRepository, logbook: LogbookRepository) {
        self.flights = flights
        self.logbook = logbook
    }

    /// Past finds, `logbookBatchSize` per call, one call after the other. Finds without both airports are skipped
    /// (they are never selectable). Returns the km added.
    @discardableResult
    public func addPast(_ finds: [CalendarFind], onStatus: (String, CalendarRowStatus) -> Void) async -> Int {
        var km = 0
        let sendable = finds.compactMap { f in f.logbookRequest.map { (f.id, $0) } }
        var start = 0
        while start < sendable.count {
            let chunk = Array(sendable[start..<min(start + logbookBatchSize, sendable.count)])
            start += logbookBatchSize
            switch await logbook.addLegs(chunk.map { $0.1 }) {
            case .ok(let answer):
                km += answer.distanceKm
                for (i, item) in chunk.enumerated() {
                    onStatus(item.0, i < answer.results.count ? calendarRowStatus(answer.results[i]) : .failedPast)
                }
            case .offline:
                for item in chunk { onStatus(item.0, .offline) }
            case .notConfigured, .refused, .failed:
                for item in chunk { onStatus(item.0, .failedPast) }
            }
        }
        return km
    }

    /// Section 5.3: `rows` in order (the caller passes at most `calendarMaxTrackPerRun`, soonest first). `shouldStop`
    /// is checked before each row: a Stop ends the run after the current row and leaves the rest untouched.
    /// `onProgress` gets the rows done of the rows in the run.
    public func trackUpcoming(
        _ rows: [CalendarUpcomingRow],
        shouldStop: () -> Bool = { false },
        onProgress: (Int, Int) -> Void = { _, _ in },
        onStatus: (String, CalendarRowStatus) -> Void
    ) async {
        var failures = 0
        onProgress(0, rows.count)
        for (index, row) in rows.enumerated() {
            if shouldStop() { return }
            onStatus(row.id, .searching)
            let outcome = await resolveOutcome(row)
            let rest = rows[(index + 1)...]
            switch outcome {
            case .row(let status):
                onStatus(row.id, status)
                failures = status == .failed ? failures + 1 : 0
            case .stopAll(let status):
                onStatus(row.id, status)
                for r in rest { onStatus(r.id, status) }
                onProgress(rows.count, rows.count)
                return
            }
            onProgress(index + 1, rows.count)
            if failures >= calendarMaxFailuresInARow {
                for r in rest { onStatus(r.id, .failed) }
                onProgress(rows.count, rows.count)
                return
            }
        }
    }

    /// One row on its own (the banner's Track): the status it ends with.
    public func resolve(_ row: CalendarUpcomingRow) async -> CalendarRowStatus {
        switch await resolveOutcome(row) {
        case .row(let status), .stopAll(let status): return status
        }
    }

    private enum Outcome {
        case row(CalendarRowStatus)
        /// This row and every later row of the run get the status; the run stops.
        case stopAll(CalendarRowStatus)
    }

    private func resolveOutcome(_ row: CalendarUpcomingRow) async -> Outcome {
        let leg: Flight
        switch await flights.search(flightText: row.flight, date: row.date) {
        case .found(let legs):
            if legs.isEmpty { return .row(.notFound) }
            guard let picked = pickCalendarLeg(legs, date: row.date, fromIata: row.fromIata, toIata: row.toIata) else {
                return .row(.pickOne)
            }
            leg = picked
        case .notFound: return .row(.notFound)
        case .rateLimited: return .stopAll(.limit)
        case .offline: return .stopAll(.offline)
        case .providerError, .badInput: return .row(.failed)
        case .notConfigured: return .stopAll(.failed)
        }
        switch await flights.track(flightId: leg.id, extras: TrackExtras(source: .calendar)) {
        case .tracked, .alreadyTracked: return .row(.trackedNow)
        case .trackingLimitReached: return .stopAll(.trackingLimit)
        case .flightNotFound: return .row(.notFound)
        case .offline: return .stopAll(.offline)
        case .invalidInput, .notConfigured, .failed: return .row(.failed)
        }
    }
}

/// The finish lines of section 5.5.
public struct CalendarFinishCounts: Hashable, Sendable {
    public var tracked: Int
    public var added: Int
    public var pick: Int
    public var retry: Int

    public init(tracked: Int, added: Int, pick: Int, retry: Int) {
        self.tracked = tracked
        self.added = added
        self.pick = pick
        self.retry = retry
    }

    public init<S: Sequence>(statuses: S) where S.Element == CalendarRowStatus {
        var t = 0, a = 0, p = 0, r = 0
        for s in statuses {
            if s == .trackedNow { t += 1 }
            if s == .added { a += 1 }
            if s.needsPick { p += 1 }
            if s.isRetry { r += 1 }
        }
        self.init(tracked: t, added: a, pick: p, retry: r)
    }

    /// "You're all set!" rather than "Nothing new to add".
    public var anything: Bool { tracked > 0 || added > 0 }
    /// "Review the rest" is offered.
    public var hasRest: Bool { pick > 0 || retry > 0 }
}

/// The sticky primary button of the results screen (section 5.1).
public enum CalendarPrimaryAction: Hashable, Sendable {
    /// "Track all (U)".
    case trackAll(Int)
    /// "Add P past flights to Passport".
    case addPast(Int)
    /// "Add all (U + P)".
    case addAll(Int)
    /// "Choose flights to add", disabled.
    case nothingSelected

    public init(upcoming: Int, past: Int) {
        switch (upcoming > 0, past > 0) {
        case (true, false): self = .trackAll(upcoming)
        case (false, true): self = .addPast(past)
        case (true, true): self = .addAll(upcoming + past)
        case (false, false): self = .nothingSelected
        }
    }
}

/// The teaser numbers of the finish state, from `my_passport(null)`.
public struct CalendarPassportTeaser: Hashable, Sendable {
    public var flights: Int
    public var distanceKm: Int
    public var airports: Int

    public init(flights: Int, distanceKm: Int, airports: Int) {
        self.flights = flights
        self.distanceKm = distanceKm
        self.airports = airports
    }

    public init(_ passport: Passport) {
        self.init(flights: passport.flights, distanceKm: passport.distanceKm, airports: passport.airports.count)
    }
}
