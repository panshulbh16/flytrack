import Foundation

// Full timeline (docs/P3_CONTRACTS.md A2 and section E): `flight_timeline(p_flight_id)` and an offline fallback built
// from the cached flight row. Same model as Android's timeline screen.

/// `flight_timeline` keys, in the server's order.
public enum TimelineKey: String, CaseIterable, Sendable, Equatable {
    case scheduled
    case checkinOpen = "checkin_open"
    case gateAssigned = "gate_assigned"
    case boarding
    case gateClosed = "gate_closed"
    case pushback
    case takeoff
    case diverted
    case landing
    case atGate = "at_gate"
    case belt
    case cancelled

    public var wire: String { rawValue }

    /// Milestones at the arrival airport are shown in its time zone, the rest in the departure airport's.
    public var isArrivalSide: Bool {
        switch self {
        case .landing, .atGate, .belt: return true
        default: return false
        }
    }
}

public enum TimelineState: String, Sendable, Equatable {
    case done, current, next

    /// Unknown values read as next (nothing claimed).
    public static func fromWire(_ value: String?) -> TimelineState {
        value.flatMap(TimelineState.init(rawValue:)) ?? .next
    }
}

/// Pro `detail` of one milestone (section E). Every field is optional; which ones are set depends on the key.
public struct TimelineDetail: Hashable, Sendable {
    public var schedDep: Date?
    public var schedArr: Date?
    public var closesAt: Date?
    public var gate: String?
    public var terminal: String?
    public var delayMin: Int?
    public var taxiOutMin: Int?
    public var taxiInMin: Int?
    public var fromArr: String?
    public var toArr: String?
    public var belt: String?

    public init(
        schedDep: Date? = nil, schedArr: Date? = nil, closesAt: Date? = nil, gate: String? = nil, terminal: String? = nil,
        delayMin: Int? = nil, taxiOutMin: Int? = nil, taxiInMin: Int? = nil, fromArr: String? = nil, toArr: String? = nil,
        belt: String? = nil
    ) {
        self.schedDep = schedDep
        self.schedArr = schedArr
        self.closesAt = closesAt
        self.gate = gate
        self.terminal = terminal
        self.delayMin = delayMin
        self.taxiOutMin = taxiOutMin
        self.taxiInMin = taxiInMin
        self.fromArr = fromArr
        self.toArr = toArr
        self.belt = belt
    }
}

public struct TimelineItem: Hashable, Sendable {
    public var key: TimelineKey
    /// When it happened (done / current), or the expected time (next); nil when unknown.
    public var at: Date?
    public var state: TimelineState
    /// Pro only; nil for everyone else and for the offline fallback.
    public var detail: TimelineDetail?

    public init(key: TimelineKey, at: Date?, state: TimelineState, detail: TimelineDetail? = nil) {
        self.key = key
        self.at = at
        self.state = state
        self.detail = detail
    }
}

public enum TimelineParseError: Error, Equatable {
    case malformed
}

/// Reads a `flight_timeline` answer. Items with a key this version does not know are skipped. SQL null is an empty list.
public func parseFlightTimeline(_ data: Data) throws -> [TimelineItem] {
    if rpcIsNull(data) { return [] }
    guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw TimelineParseError.malformed }
    return rows.compactMap { row in
        guard let object = row as? [String: Any], let key = JSON.string(object["key"]).flatMap(TimelineKey.init(rawValue:)) else {
            return nil
        }
        return TimelineItem(
            key: key,
            at: parseInstant(JSON.string(object["at"])),
            state: TimelineState.fromWire(JSON.string(object["state"])),
            detail: JSON.object(object["detail"]).map(parseTimelineDetail)
        )
    }
}

private func parseTimelineDetail(_ d: [String: Any]) -> TimelineDetail {
    func text(_ key: String) -> String? {
        JSON.string(d[key]).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    }
    return TimelineDetail(
        schedDep: parseInstant(JSON.string(d["sched_dep"])),
        schedArr: parseInstant(JSON.string(d["sched_arr"])),
        closesAt: parseInstant(JSON.string(d["closes_at"])),
        gate: text("gate"),
        terminal: text("terminal"),
        delayMin: JSON.int(d["delay_min"]),
        taxiOutMin: JSON.int(d["taxi_out_min"]),
        taxiInMin: JSON.int(d["taxi_in_min"]),
        fromArr: text("from_arr"),
        toArr: text("to_arr"),
        belt: text("belt")
    )
}

// MARK: - offline fallback

/// The timeline the cached flight row alone can prove (no events, no history, no detail). Used while offline or
/// before the first answer, so the screen is never empty. Same ordering and state rules as the server.
public func localTimeline(_ flight: Flight) -> [TimelineItem] {
    let rank: Int
    switch flight.status {
    case .checkIn: rank = 1
    case .boarding: rank = 2
    case .gateClosed: rank = 3
    case .departed: rank = 4
    case .enRoute, .diverted: rank = 5
    case .approaching: rank = 6
    case .landed: rank = 7
    case .arrived: rank = 8
    default: rank = 0
    }
    let departed = flight.actDep != nil || flight.depOffblockAt != nil || flight.depRunwayAt != nil || rank >= 4
    let landed = flight.actArr != nil || flight.arrRunwayAt != nil || flight.arrOnblockAt != nil || rank >= 7

    struct Step {
        var key: TimelineKey
        var done: Bool
        /// Left out when a later milestone is done and this one never happened.
        var optional: Bool
        var at: Date?
        var expected: Date?
    }
    var steps: [Step] = [
        Step(key: .scheduled, done: true, optional: false, at: flight.schedDep, expected: flight.schedDep),
        Step(key: .checkinOpen, done: (1...3).contains(rank), optional: true, at: nil, expected: nil),
        Step(key: .gateAssigned, done: flight.depGate != nil, optional: true, at: nil, expected: nil),
        Step(key: .boarding, done: rank == 2 || rank == 3, optional: false, at: nil, expected: nil),
        Step(key: .gateClosed, done: rank == 3, optional: false, at: nil, expected: nil),
        Step(
            key: .pushback, done: departed, optional: false,
            at: flight.depOffblockAt ?? (flight.depRunwayAt == nil ? flight.actDep : nil),
            expected: departed ? nil : (flight.estDep ?? flight.schedDep)
        ),
        Step(key: .takeoff, done: flight.depRunwayAt != nil || rank >= 5, optional: false, at: flight.depRunwayAt, expected: nil),
    ]
    if flight.status == .diverted {
        steps.append(Step(key: .diverted, done: true, optional: false, at: nil, expected: nil))
    }
    steps.append(Step(
        key: .landing, done: landed, optional: false,
        at: landed ? (flight.arrRunwayAt ?? flight.actArr) : nil,
        expected: landed ? nil : (flight.estArr ?? flight.schedArr)
    ))
    steps.append(Step(key: .atGate, done: flight.arrOnblockAt != nil || rank == 8, optional: false, at: flight.arrOnblockAt, expected: nil))
    steps.append(Step(key: .belt, done: flight.baggageBelt != nil, optional: true, at: nil, expected: nil))

    if flight.status == .cancelled {
        var items = steps.filter(\.done).map { TimelineItem(key: $0.key, at: $0.at, state: .done) }
        items.append(TimelineItem(key: .cancelled, at: nil, state: .current))
        return items
    }

    let last = steps.lastIndex(where: \.done) ?? 0
    var items: [TimelineItem] = []
    for (index, step) in steps.enumerated() {
        if index < last && !step.done && step.optional { continue }
        let state: TimelineState = index < last ? .done : (index == last ? .current : .next)
        items.append(TimelineItem(key: step.key, at: state == .next ? step.expected : step.at, state: state))
    }
    return items
}

// MARK: - presentation

/// One extra line under a milestone (Pro detail). The app words each case.
public enum TimelineNote: Hashable, Sendable {
    /// "Gate 42B, Terminal 1"
    case gate(gate: String, terminal: String?)
    /// Minutes against schedule at this step (positive = late, negative = early).
    case delay(minutes: Int)
    case taxiOut(minutes: Int)
    case taxiIn(minutes: Int)
    case belt(String)
    /// Check-in closes at this time. Its `dayOffset` is against the row's own date, so "Closes Sat, 12 Dec · 09:20"
    /// shows its date under "Thu, 10 Dec · 10:20".
    case checkinCloses(MilestoneTime)
    /// Diverted from the planned arrival to another airport.
    case divertedTo(from: String?, to: String?)
}

public struct TimelineRow: Hashable, Sendable {
    public var key: TimelineKey
    public var state: TimelineState
    /// "18:50" at the airport the milestone happens at, with its date when that is not the flight's departure
    /// date; nil when unknown.
    public var time: MilestoneTime?
    /// The time is an expectation (a `next` milestone), not a fact.
    public var expected: Bool
    public var notes: [TimelineNote]

    public init(key: TimelineKey, state: TimelineState, time: MilestoneTime?, expected: Bool, notes: [TimelineNote]) {
        self.key = key
        self.state = state
        self.time = time
        self.expected = expected
        self.notes = notes
    }
}

/// Turns timeline items into rows for `flight` (time zones come from the flight's airports).
public func timelineRows(_ items: [TimelineItem], flight: Flight) -> [TimelineRow] {
    items.map { item in
        let tz = item.key.isArrivalSide ? flight.arrTz : flight.depTz
        let time = item.at.map { milestoneTime($0, tz: tz, reference: flight.flightDate) }
        return TimelineRow(
            key: item.key,
            state: item.state,
            time: time,
            expected: item.state == .next && item.at != nil,
            notes: timelineNotes(item, flight: flight, rowDate: time?.date ?? flight.flightDate)
        )
    }
}

/// The timeline records when boarding was observed. A future time is only
/// shown when the source actually supplies one.
public enum BoardingSummary: Hashable, Sendable {
    case expected(MilestoneTime)
    case reported(MilestoneTime)
    case boarding
    case gateClosed
    case unknown
}

public func boardingSummary(card: FlightCard, timeline: [TimelineRow]) -> BoardingSummary? {
    guard [.upcoming, .checkIn, .boarding].contains(card.phase) else { return nil }
    if card.statusWord == .gateClosed || timeline.contains(where: { $0.key == .gateClosed && $0.state != .next }) {
        return .gateClosed
    }
    let row = timeline.first { $0.key == .boarding }
    // The header follows the latest departure date. The timeline uses the original booking date.
    var time = row?.time
    if let date = time?.date {
        time?.dayOffset = date.epochDays - card.departureDate.epochDays
    }
    if let row, row.state != .next {
        return time.map(BoardingSummary.reported) ?? .boarding
    }
    if card.statusWord == .boarding { return .boarding }
    if let time { return .expected(time) }
    return .unknown
}

private func timelineNotes(_ item: TimelineItem, flight: Flight, rowDate: LocalDate) -> [TimelineNote] {
    guard let d = item.detail else { return [] }
    var notes: [TimelineNote] = []
    switch item.key {
    case .gateAssigned, .boarding, .gateClosed, .atGate:
        if let gate = d.gate { notes.append(.gate(gate: gate, terminal: d.terminal)) }
        if item.key == .atGate, let taxi = d.taxiInMin, taxi >= 0 { notes.append(.taxiIn(minutes: taxi)) }
    case .checkinOpen:
        if let closes = d.closesAt { notes.append(.checkinCloses(milestoneTime(closes, tz: flight.depTz, reference: rowDate))) }
    case .pushback, .landing:
        if let delay = d.delayMin, delay != 0 { notes.append(.delay(minutes: delay)) }
    case .takeoff:
        if let taxi = d.taxiOutMin, taxi >= 0 { notes.append(.taxiOut(minutes: taxi)) }
    case .belt:
        if let belt = d.belt { notes.append(.belt(belt)) }
    case .diverted:
        notes.append(.divertedTo(from: d.fromArr, to: d.toArr))
    case .scheduled, .cancelled:
        break
    }
    return notes
}

// MARK: - collapsible tree (docs/UI_LIVELY_SPEC.md section 4)

/// The four journey groups of the timeline, plus a cancelled group at the end.
public enum TimelineGroupKind: String, CaseIterable, Sendable {
    case beforeYouFly, atDeparture, inTheAir, atArrival, cancelled
}

public enum TimelineGroupState: String, Sendable {
    case done, now, next, later
}

/// The one line under a group's title, shown even when it is collapsed. The app words each case.
public enum TimelineSummary: Hashable, Sendable {
    /// Check-in is open; closes at `closes` when known.
    case checkinOpen(closes: MilestoneTime?)
    case checkinOpened
    /// The row is still current (status check_in) but the web check-in close has passed.
    case checkinClosed
    /// "Check-in opens Thu, 10 Dec · 10:20 · in 9 days".
    case checkinOpens(MilestoneTime, RelativeDay)
    case checkinUnknown
    case gateClosed(gate: String?)
    case boarding(gate: String?)
    case gate(String, terminal: String?)
    case gateUnknown(terminal: String?)
    case diverted(to: String?)
    /// Takeoff and landing both happened.
    case flown(takeoff: MilestoneTime?, landing: MilestoneTime?)
    /// Airborne: lands in `landsIn` at `landing`.
    case arrivalUnconfirmed
    case inAir(landsIn: RelativeTime?, landing: MilestoneTime?)
    /// Not departed yet. `departs` is the takeoff time, else the pushback time. Minutes against the timetable at
    /// landing (positive = late).
    case planned(departs: MilestoneTime?, lands: MilestoneTime?, arrivalDelayMin: Int?)
    case arrived(atGate: MilestoneTime?, belt: String?)
    case beltPending
    case beltAfterLanding
    case cancelled
}

public struct TimelineGroup: Hashable, Sendable, Identifiable {
    public var kind: TimelineGroupKind
    public var id: String { kind.rawValue }
    public var state: TimelineGroupState
    /// Children in server order.
    public var rows: [TimelineRow]
    public var summary: TimelineSummary
    public var doneCount: Int
    public var total: Int

    public init(kind: TimelineGroupKind, state: TimelineGroupState, rows: [TimelineRow], summary: TimelineSummary, doneCount: Int, total: Int) {
        self.kind = kind
        self.state = state
        self.rows = rows
        self.summary = summary
        self.doneCount = doneCount
        self.total = total
    }
}

public struct TimelineTree: Hashable, Sendable {
    public var groups: [TimelineGroup]
    /// The one group open by default for the flight's phase.
    public var autoExpanded: TimelineGroupKind?

    public init(groups: [TimelineGroup], autoExpanded: TimelineGroupKind?) {
        self.groups = groups
        self.autoExpanded = autoExpanded
    }
}

extension TimelineKey {
    /// The group a milestone belongs to. `scheduled` is not shown: the header and legs already give the timetable.
    public var groupKind: TimelineGroupKind? {
        switch self {
        case .scheduled: nil
        case .checkinOpen: .beforeYouFly
        case .gateAssigned, .boarding, .gateClosed: .atDeparture
        case .pushback, .takeoff, .diverted, .landing: .inTheAir
        case .atGate, .belt: .atArrival
        case .cancelled: .cancelled
        }
    }
}

private extension TimelineRow {
    /// Done, or happening now.
    var happened: Bool { state == .done || state == .current }
}

/// Groups `rows` (from `timelineRows`) into the collapsible tree, with a summary per group and the group to open.
public func timelineTree(_ rows: [TimelineRow], flight: Flight, now: Date) -> TimelineTree {
    var buckets: [TimelineGroupKind: [TimelineRow]] = [:]
    for row in rows {
        guard let kind = row.key.groupKind else { continue }
        buckets[kind, default: []].append(row)
    }
    var kinds = TimelineGroupKind.allCases.filter { !(buckets[$0] ?? []).isEmpty }
    if kinds.contains(.cancelled) {
        // After a cancellation only what really happened stays.
        kinds = kinds.filter { $0 == .cancelled || (buckets[$0] ?? []).contains { $0.state == .done } }
    }

    var states: [TimelineGroupKind: TimelineGroupState] = [:]
    for (index, kind) in kinds.enumerated() {
        let children = buckets[kind] ?? []
        if kind == .cancelled || children.contains(where: { $0.state == .current }) {
            states[kind] = .now
            continue
        }
        let laterHappened = kinds[(index + 1)...].contains { (buckets[$0] ?? []).contains(where: \.happened) }
        if children.allSatisfy({ $0.state == .done }) || laterHappened { states[kind] = .done }
    }
    // Nothing reported as current (the server marked takeoff done, landing next): the group in progress is "now".
    if !states.values.contains(.now),
       let inProgress = kinds.first(where: { states[$0] == nil && (buckets[$0] ?? []).contains { $0.state == .done } }) {
        states[inProgress] = .now
    }
    var nextGiven = false
    for kind in kinds where states[kind] == nil {
        states[kind] = nextGiven ? .later : .next
        nextGiven = true
    }

    let groups = kinds.map { kind in
        let children = buckets[kind] ?? []
        return TimelineGroup(
            kind: kind,
            state: states[kind] ?? .later,
            rows: children,
            summary: timelineSummary(kind, children, flight: flight, now: now),
            doneCount: children.filter { $0.state == .done }.count,
            total: children.count
        )
    }
    return TimelineTree(groups: groups, autoExpanded: autoExpandedGroup(groups, flight: flight, now: now))
}

private func timelineSummary(_ kind: TimelineGroupKind, _ rows: [TimelineRow], flight: Flight, now: Date) -> TimelineSummary {
    func row(_ key: TimelineKey) -> TimelineRow? { rows.first { $0.key == key } }
    switch kind {
    case .beforeYouFly:
        let checkin = row(.checkinOpen)
        if let checkin, checkin.state == .current {
            let closes = checkin.notes.compactMap { note -> MilestoneTime? in
                if case .checkinCloses(let time) = note { return time }
                return nil
            }.first
            if let closes, closes.instant <= now { return .checkinClosed }
            return .checkinOpen(closes: closes)
        }
        if checkin?.state == .done { return .checkinOpened }
        if let time = checkin?.time {
            let today = FlightTimeFormat.localDate(now, tz: time.tz)
            return .checkinOpens(time, relativeDay(target: time.date, today: today))
        }
        return .checkinUnknown
    case .atDeparture:
        let gate = flight.value(of: .depGate) ?? rows.compactMap { row -> String? in
            row.notes.compactMap { note -> String? in
                if case .gate(let gate, _) = note { return gate }
                return nil
            }.first
        }.first
        if row(.gateClosed)?.happened == true { return .gateClosed(gate: gate) }
        if row(.boarding)?.state == .current { return .boarding(gate: gate) }
        if let gate = flight.value(of: .depGate) { return .gate(gate, terminal: flight.value(of: .depTerminal)) }
        return .gateUnknown(terminal: flight.value(of: .depTerminal))
    case .inTheAir:
        if let diverted = row(.diverted) {
            let to = diverted.notes.compactMap { note -> String? in
                if case .divertedTo(_, let to) = note { return to }
                return nil
            }.first
            return .diverted(to: to)
        }
        let takeoff = row(.takeoff)
        let landing = row(.landing)
        if landing?.happened == true {
            return .flown(takeoff: takeoff?.time, landing: landing?.time)
        }
        if flight.arrivalUnconfirmed(now: now) { return .arrivalUnconfirmed }
        if takeoff?.happened == true || row(.pushback)?.happened == true {
            let landsIn = landing?.time.flatMap { $0.instant > now ? relativeTime(target: $0.instant, now: now) : nil }
            return .inAir(landsIn: landsIn, landing: landing?.time)
        }
        let delay = landing?.notes.compactMap { note -> Int? in
            if case .delay(let minutes) = note { return minutes }
            return nil
        }.first ?? flight.arrivalDelayMinutes
        return .planned(departs: takeoff?.time ?? row(.pushback)?.time, lands: landing?.time, arrivalDelayMin: delay)
    case .atArrival:
        let belt = rows.compactMap { row -> String? in
            row.notes.compactMap { note -> String? in
                if case .belt(let belt) = note { return belt }
                return nil
            }.first
        }.first ?? flight.value(of: .baggageBelt)
        let atGate = row(.atGate)
        if atGate?.happened == true || belt != nil {
            return .arrived(atGate: atGate?.happened == true ? atGate?.time : nil, belt: belt)
        }
        let landed = flight.hasLanded || flight.arrRunwayAt != nil
        if landed { return .beltPending }
        return .beltAfterLanding
    case .cancelled:
        return .cancelled
    }
}

private func autoExpandedGroup(_ groups: [TimelineGroup], flight: Flight, now: Date) -> TimelineGroupKind? {
    let kinds = groups.map(\.kind)
    let preferred: TimelineGroupKind
    if kinds.contains(.cancelled) {
        preferred = .cancelled
    } else if flight.status == .diverted {
        preferred = .inTheAir
    } else if flight.phase == .landed || arrivalMoment(flight.arrivalInputs(newFields: []), now: now).isActive {
        preferred = .atArrival
    } else {
        switch flight.phase {
        case .inAir: preferred = .inTheAir
        case .boarding: preferred = .atDeparture
        case .upcoming, .checkIn:
            if let dep = flight.bestDeparture, dep.timeIntervalSince(now) < 24 * 3600 {
                preferred = .atDeparture
            } else {
                preferred = .beforeYouFly
            }
        case .landed: preferred = .atArrival
        case .cancelled: preferred = .cancelled
        case .diverted: preferred = .inTheAir
        }
    }
    if kinds.contains(preferred) { return preferred }
    return groups.first { $0.state == .now }?.kind ?? groups.first { $0.state == .next }?.kind ?? groups.first?.kind
}
