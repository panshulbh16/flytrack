import Foundation

/// Matches adjacent tracked legs by timetable. Live delays affect the displayed layover, not membership.
public func flightJourney(containing flightID: String, tracked: [TrackedFlightDetails]) -> [Flight] {
    guard let selected = tracked.first(where: { $0.flight.id == flightID }) else { return [] }
    let legs = tracked.filter {
        $0.tracking.userId == selected.tracking.userId && !$0.tracking.isArchived && $0.flight.status != .cancelled
    }

    func connects(_ inbound: TrackedFlightDetails, _ outbound: TrackedFlightDetails) -> Bool {
        let a = inbound.flight, b = outbound.flight
        guard a.id != b.id, !a.arrIata.isEmpty, a.arrIata == b.depIata, a.depIata != b.arrIata,
              let arrival = a.schedArr, let departure = b.schedDep,
              let start = a.schedDep, start < arrival, let end = b.schedArr, departure < end else { return false }
        let references = [inbound.tracking.pnr, outbound.tracking.pnr].compactMap {
            $0?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }.filter { !$0.isEmpty }
        return Set(references).count <= 1 && (0...86_400).contains(departure.timeIntervalSince(arrival))
    }

    func neighbor(_ leg: TrackedFlightDetails, forward: Bool) -> TrackedFlightDetails? {
        let matches = legs.filter { forward ? connects(leg, $0) : connects($0, leg) }
        guard matches.count == 1, let candidate = matches.first else { return nil }
        let reverse = legs.filter { forward ? connects($0, candidate) : connects(candidate, $0) }
        return reverse.count == 1 ? candidate : nil
    }

    guard legs.contains(where: { $0.flight.id == flightID }) else { return [] }
    var chain = [selected]
    while let first = chain.first, let previous = neighbor(first, forward: false) { chain.insert(previous, at: 0) }
    while let last = chain.last, let next = neighbor(last, forward: true) { chain.append(next) }
    return chain.count > 1 ? chain.map(\.flight) : []
}
