import FlyTrackCore
import XCTest

// docs/UI_LIVELY_SPEC.md section 9: the same cases as Android's MilestoneTimeTest, TimelineTreeTest,
// ArrivalMomentTest, DetailSectionsTest, SettingsSummariesTest and FlightListSectionsTest.

private func at(_ text: String) -> Date { parseInstant(text)! }
private func day(_ text: String) -> LocalDate { LocalDate.parse(text)! }

private let kolkata = "Asia/Kolkata"
private let blr = Airport(iata: "BLR", name: "Kempegowda International Airport", city: "Bengaluru", tz: kolkata, lat: 13.20, lon: 77.71)
private let bek = Airport(iata: "BEK", name: "Bareilly Airport", city: "Bareilly", tz: kolkata, lat: 28.42, lon: 79.45)

/// Base fixture F0 (6E 331, BLR → BEK, Sat 12 Dec 2026 10:20 → 13:10, expected 13:20).
private func f0(
    id: String = "f1", status: FlightStatus = .scheduled, schedDep: String = "2026-12-12T04:50:00Z",
    schedArr: String = "2026-12-12T07:40:00Z", estArr: String? = "2026-12-12T07:50:00Z", actDep: String? = nil,
    actArr: String? = nil, depGate: String? = nil, belt: String? = nil, date: String = "2026-12-12"
) -> Flight {
    Flight(
        id: id, carrierIata: "6E", flightNumber: "331", flightDate: day(date), depIata: "BLR", arrIata: "BEK",
        airlineName: "IndiGo", status: status, schedDep: at(schedDep), actDep: actDep.map(at), depTerminal: "1",
        depGate: depGate, schedArr: at(schedArr), estArr: estArr.map(at), actArr: actArr.map(at), baggageBelt: belt,
        depAirport: blr, arrAirport: bek
    )
}

private let f0Keys: [TimelineKey] = [.scheduled, .checkinOpen, .gateAssigned, .boarding, .gateClosed, .pushback, .takeoff, .landing, .atGate, .belt]

/// The server-like items of section 9: "next" unless `states` says otherwise; `times` adds or replaces times.
private func f0Items(
    keys: [TimelineKey] = f0Keys,
    states: [TimelineKey: TimelineState] = [.scheduled: .current],
    times: [TimelineKey: String] = [:],
    details: [TimelineKey: TimelineDetail] = [:]
) -> [TimelineItem] {
    var baseTimes: [TimelineKey: String] = [
        .scheduled: "2026-12-12T04:50:00Z", .checkinOpen: "2026-12-10T04:50:00Z",
        .pushback: "2026-12-12T04:50:00Z", .landing: "2026-12-12T07:50:00Z",
    ]
    var baseDetails: [TimelineKey: TimelineDetail] = [
        .checkinOpen: TimelineDetail(closesAt: at("2026-12-12T03:50:00Z")),
        .landing: TimelineDetail(delayMin: 10),
    ]
    baseTimes.merge(times) { $1 }
    baseDetails.merge(details) { $1 }
    return keys.map { key in
        TimelineItem(key: key, at: baseTimes[key].map(at), state: states[key] ?? .next, detail: baseDetails[key])
    }
}

private func states(_ pairs: [(TimelineKey, TimelineState)]) -> [TimelineKey: TimelineState] {
    Dictionary(uniqueKeysWithValues: pairs)
}

private func tree(_ flight: Flight, _ items: [TimelineItem], now: String) -> TimelineTree {
    timelineTree(timelineRows(items, flight: flight), flight: flight, now: at(now))
}

private func group(_ tree: TimelineTree, _ kind: TimelineGroupKind) -> TimelineGroup? {
    tree.groups.first { $0.kind == kind }
}

private func tracked(_ flight: Flight) -> TrackedFlightDetails {
    TrackedFlightDetails(tracking: TrackedFlight(id: "t-\(flight.id)", userId: "u", flightId: flight.id), flight: flight)
}

// MARK: - D: times on another day

final class MilestoneTimeTests: XCTestCase {
    func testD1CheckinTwoDaysBeforeShowsItsDate() {
        let time = milestoneTime(at("2026-12-10T04:50:00Z"), tz: kolkata, reference: day("2026-12-12"))
        XCTAssertEqual(time.time, "10:20")
        XCTAssertEqual(time.date, day("2026-12-10"))
        XCTAssertEqual(time.dayOffset, -2)
        XCTAssertTrue(time.showsDate)
        XCTAssertEqual(time.label(), "Thu, 10 Dec · 10:20")
        XCTAssertEqual(time.spoken(), "Thursday 10 December, 10:20")
    }

    func testD2SameDayIsJustTheTime() {
        let time = milestoneTime(at("2026-12-12T04:50:00Z"), tz: kolkata, reference: day("2026-12-12"))
        XCTAssertEqual(time.time, "10:20")
        XCTAssertEqual(time.dayOffset, 0)
        XCTAssertFalse(time.showsDate)
        XCTAssertEqual(time.label(), "10:20")
        XCTAssertEqual(time.spoken(), "10:20")
    }

    func testD3OvernightArrival() {
        let time = milestoneTime(at("2026-12-13T01:30:00Z"), tz: "Europe/London", reference: day("2026-12-12"))
        XCTAssertEqual(time.time, "01:30")
        XCTAssertEqual(time.dayOffset, 1)
        XCTAssertEqual(time.label(), "Sun, 13 Dec · 01:30")
    }

    func testD4DateLine() {
        let time = milestoneTime(at("2026-12-12T09:00:00Z"), tz: "Pacific/Honolulu", reference: day("2026-12-12"))
        XCTAssertEqual(time.time, "23:00")
        XCTAssertEqual(time.date, day("2026-12-11"))
        XCTAssertEqual(time.dayOffset, -1)
        XCTAssertEqual(time.label(), "Fri, 11 Dec · 23:00")
    }

    func testD5UnknownZoneFallsBackToKolkata() {
        let time = milestoneTime(at("2026-12-12T04:50:00Z"), tz: nil, reference: day("2026-12-12"))
        XCTAssertEqual(time.time, "10:20")
        XCTAssertEqual(time.dayOffset, 0)
    }

    func testD6NoteShowsItsDateAgainstItsRow() {
        let rows = timelineRows(f0Items(), flight: f0())
        let checkin = rows.first { $0.key == .checkinOpen }
        XCTAssertEqual(checkin?.time?.label(), "Thu, 10 Dec · 10:20")
        guard case .checkinCloses(let closes)? = checkin?.notes.first else { return XCTFail("\(String(describing: checkin?.notes))") }
        XCTAssertEqual(closes.label(), "Sat, 12 Dec · 09:20", "differs from the row's 10 Dec")
        XCTAssertEqual(closes.dayOffset, 2)
    }

    func testD7RelativeDay() {
        XCTAssertEqual(relativeDay(target: day("2026-12-10"), today: FlightTimeFormat.localDate(at("2026-12-01T06:00:00Z"), tz: kolkata)), .inDays(9))
    }

    func testSummaryLabelHidesTodaysDate() {
        let closes = milestoneTime(at("2026-12-12T03:50:00Z"), tz: kolkata, reference: day("2026-12-10"))
        XCTAssertEqual(closes.summaryLabel(now: at("2026-12-12T01:50:00Z")), "09:20")
        XCTAssertEqual(closes.summaryLabel(now: at("2026-12-01T06:00:00Z")), "Sat, 12 Dec · 09:20")
    }

    func testRowsUseTheDepartureDateAsReference() {
        let rows = timelineRows(f0Items(), flight: f0())
        XCTAssertEqual(rows.first { $0.key == .pushback }?.time?.label(), "10:20")
        XCTAssertEqual(rows.first { $0.key == .landing }?.time?.label(), "13:20")
    }
}

// MARK: - day-label edge cases (review)

final class MilestoneEdgeTests: XCTestCase {
    func testLocalMidnightBelongsToTheNewDay() {
        // 18:30Z is 00:00 the next day in Kolkata.
        let midnight = milestoneTime(at("2026-12-11T18:30:00Z"), tz: kolkata, reference: day("2026-12-12"))
        XCTAssertEqual(midnight.time, "00:00")
        XCTAssertEqual(midnight.dayOffset, 0)
        XCTAssertEqual(midnight.label(), "00:00")
        let justBefore = milestoneTime(at("2026-12-11T18:29:00Z"), tz: kolkata, reference: day("2026-12-12"))
        XCTAssertEqual(justBefore.label(), "Fri, 11 Dec · 23:59")
    }

    func testCheckinClosesUnderARowWithoutATimeUsesTheDepartureDate() {
        let item = TimelineItem(
            key: .checkinOpen, at: nil, state: .current, detail: TimelineDetail(closesAt: at("2026-12-12T03:50:00Z"))
        )
        let row = timelineRows([item], flight: f0()).first
        XCTAssertNil(row?.time)
        guard case .checkinCloses(let closes)? = row?.notes.first else { return XCTFail("\(String(describing: row?.notes))") }
        XCTAssertEqual(closes.dayOffset, 0)
        XCTAssertEqual(closes.label(), "09:20")
    }

    func testArrivalSideTimesAreReadAtTheArrivalAirport() {
        // BLR → LHR: 20:00Z is 01:30 on 13 Dec in Bengaluru but 20:00 on 12 Dec in London, the flight's date.
        let lhr = Airport(iata: "LHR", name: "Heathrow", city: "London", tz: "Europe/London", lat: 51.47, lon: -0.45)
        var flight = f0()
        flight.arrAirport = lhr
        let rows = timelineRows([TimelineItem(key: .landing, at: at("2026-12-12T20:00:00Z"), state: .next)], flight: flight)
        XCTAssertEqual(rows.first?.time?.time, "20:00")
        XCTAssertEqual(rows.first?.time?.dayOffset, 0)
        XCTAssertEqual(rows.first?.time?.label(), "20:00")
    }

    func testSummaryTodayIsTodayAtThatAirport() {
        let pushback = milestoneTime(at("2026-12-12T04:50:00Z"), tz: kolkata, reference: day("2026-12-12"))
        // 19:00Z on 12 Dec is already 00:30 on 13 Dec in Kolkata: 12 Dec is no longer "today" there.
        XCTAssertEqual(pushback.summaryLabel(now: at("2026-12-12T19:00:00Z")), "Sat, 12 Dec · 10:20")
        XCTAssertEqual(pushback.summaryLabel(now: at("2026-12-12T18:00:00Z")), "10:20")
    }
}

// MARK: - T: timeline tree

final class TimelineTreeTests: XCTestCase {
    func testT1ElevenDaysOut() {
        let flight = f0()
        let t = tree(flight, f0Items(), now: "2026-12-01T06:00:00Z")
        XCTAssertEqual(t.groups.map(\.kind), [.beforeYouFly, .atDeparture, .inTheAir, .atArrival])
        XCTAssertEqual(t.groups.map(\.state), [.next, .later, .later, .later])
        XCTAssertFalse(t.groups.flatMap(\.rows).contains { $0.key == .scheduled })

        let checkin = milestoneTime(at("2026-12-10T04:50:00Z"), tz: kolkata, reference: day("2026-12-12"))
        XCTAssertEqual(group(t, .beforeYouFly)?.summary, .checkinOpens(checkin, .inDays(9)))
        XCTAssertEqual(checkin.time, "10:20")
        XCTAssertEqual(checkin.date, day("2026-12-10"))
        XCTAssertTrue(checkin.showsDate)
        XCTAssertEqual(group(t, .atDeparture)?.summary, .gateUnknown(terminal: "1"))
        guard case .planned(let departs, let lands, let delay)? = group(t, .inTheAir)?.summary else {
            return XCTFail("\(String(describing: group(t, .inTheAir)?.summary))")
        }
        XCTAssertEqual(departs?.time, "10:20")
        XCTAssertEqual(lands?.time, "13:20")
        XCTAssertEqual(delay, 10)
        XCTAssertEqual(group(t, .atArrival)?.summary, .beltAfterLanding)
        XCTAssertEqual(t.autoExpanded, .beforeYouFly)
        XCTAssertEqual(t.groups.map(\.doneCount), [0, 0, 0, 0])
        XCTAssertEqual(t.groups.map(\.total), [1, 3, 3, 2])
    }

    func testCheckinClosedAfterTheClose() {
        // Status still check_in, but 09:20 IST (03:50Z) has passed: no "Check-in open" any more.
        let t = tree(f0(status: .checkIn), f0Items(states: states([(.scheduled, .done), (.checkinOpen, .current)])), now: "2026-12-12T04:00:00Z")
        XCTAssertEqual(group(t, .beforeYouFly)?.summary, .checkinClosed)
    }

    func testT2CheckinOpenOnTheDay() {
        let flight = f0(status: .checkIn)
        let t = tree(flight, f0Items(states: states([(.scheduled, .done), (.checkinOpen, .current)])), now: "2026-12-12T01:50:00Z")
        let before = group(t, .beforeYouFly)
        XCTAssertEqual(before?.state, .now)
        guard case .checkinOpen(let closes?)? = before?.summary else { return XCTFail("\(String(describing: before?.summary))") }
        XCTAssertEqual(closes.time, "09:20")
        XCTAssertEqual(closes.date, day("2026-12-12"))
        XCTAssertTrue(closes.showsDate, "differs from the row's 10 Dec")
        XCTAssertEqual(closes.summaryLabel(now: at("2026-12-12T01:50:00Z")), "09:20", "today: the summary shows the time only")
        XCTAssertEqual(t.autoExpanded, .atDeparture, "departure in 3 h")
    }

    func testT3Boarding() {
        let flight = f0(status: .boarding, depGate: "14")
        let items = f0Items(states: states([
            (.scheduled, .done), (.checkinOpen, .done), (.gateAssigned, .done), (.boarding, .current),
        ]))
        let t = tree(flight, items, now: "2026-12-12T04:20:00Z")
        XCTAssertEqual(group(t, .beforeYouFly)?.state, .done)
        XCTAssertEqual(group(t, .beforeYouFly)?.summary, .checkinOpened)
        XCTAssertEqual(group(t, .atDeparture)?.state, .now)
        XCTAssertEqual(group(t, .atDeparture)?.summary, .boarding(gate: "14"))
        XCTAssertEqual(t.autoExpanded, .atDeparture)
    }

    func testT4InTheAir() {
        let flight = f0(status: .enRoute, actDep: "2026-12-12T04:55:00Z")
        let done: [(TimelineKey, TimelineState)] = [
            (.scheduled, .done), (.checkinOpen, .done), (.gateAssigned, .done), (.boarding, .done), (.gateClosed, .done),
            (.pushback, .done), (.takeoff, .done),
        ]
        let t = tree(flight, f0Items(states: states(done), times: [.takeoff: "2026-12-12T05:00:00Z"]), now: "2026-12-12T06:00:00Z")
        XCTAssertEqual(group(t, .inTheAir)?.state, .now)
        let overdue = tree(flight, f0Items(states: states(done)), now: "2026-12-12T15:00:00Z")
        XCTAssertEqual(group(overdue, .inTheAir)?.summary, .arrivalUnconfirmed)
        guard case .inAir(let landsIn, let landing)? = group(t, .inTheAir)?.summary else {
            return XCTFail("\(String(describing: group(t, .inTheAir)?.summary))")
        }
        XCTAssertEqual(landsIn, RelativeTime(amount: 1, unit: .hours, isPast: false))
        XCTAssertEqual(landing?.time, "13:20")
        XCTAssertEqual(group(t, .beforeYouFly)?.state, .done)
        XCTAssertEqual(group(t, .atDeparture)?.state, .done)
        XCTAssertEqual(group(t, .atArrival)?.state, .next)
        XCTAssertEqual(t.autoExpanded, .inTheAir)
    }

    private func t5Items(belt: Bool = false) -> [TimelineItem] {
        var pairs: [(TimelineKey, TimelineState)] = [
            (.scheduled, .done), (.checkinOpen, .done), (.gateAssigned, .done), (.boarding, .done), (.gateClosed, .done),
            (.pushback, .done), (.takeoff, .done), (.landing, .done), (.atGate, belt ? .done : .current),
        ]
        if belt { pairs.append((.belt, .current)) }
        return f0Items(
            states: states(pairs),
            times: [.takeoff: "2026-12-12T05:00:00Z", .landing: "2026-12-12T07:52:00Z", .atGate: "2026-12-12T07:58:00Z"],
            details: belt ? [.belt: TimelineDetail(belt: "4")] : [:]
        )
    }

    func testT5AtTheGateNoBelt() {
        let flight = f0(status: .landed, actDep: "2026-12-12T04:55:00Z", actArr: "2026-12-12T07:52:00Z")
        let t = tree(flight, t5Items(), now: "2026-12-12T08:00:00Z")
        XCTAssertEqual(group(t, .atArrival)?.state, .now)
        guard case .arrived(let atGate, let belt)? = group(t, .atArrival)?.summary else {
            return XCTFail("\(String(describing: group(t, .atArrival)?.summary))")
        }
        XCTAssertEqual(atGate?.time, "13:28")
        XCTAssertNil(belt)
        XCTAssertEqual(group(t, .inTheAir)?.state, .done)
        guard case .flown(_, let landing)? = group(t, .inTheAir)?.summary else {
            return XCTFail("\(String(describing: group(t, .inTheAir)?.summary))")
        }
        XCTAssertEqual(landing?.time, "13:22")
        XCTAssertEqual(t.autoExpanded, .atArrival)
    }

    func testT6BeltKnown() {
        let flight = f0(status: .landed, actDep: "2026-12-12T04:55:00Z", actArr: "2026-12-12T07:52:00Z")
        let t = tree(flight, t5Items(belt: true), now: "2026-12-12T08:00:00Z")
        guard case .arrived(let atGate, let belt)? = group(t, .atArrival)?.summary else {
            return XCTFail("\(String(describing: group(t, .atArrival)?.summary))")
        }
        XCTAssertEqual(atGate?.time, "13:28")
        XCTAssertEqual(belt, "4")
        // The flight row's belt alone is enough too.
        let fromRow = tree(f0(status: .landed, actArr: "2026-12-12T07:52:00Z", belt: "4"), t5Items(), now: "2026-12-12T08:00:00Z")
        guard case .arrived(_, let rowBelt)? = group(fromRow, .atArrival)?.summary else { return XCTFail() }
        XCTAssertEqual(rowBelt, "4")
    }

    func testT7Cancelled() {
        let flight = f0(status: .cancelled)
        let items = [
            TimelineItem(key: .scheduled, at: at("2026-12-12T04:50:00Z"), state: .done),
            TimelineItem(key: .checkinOpen, at: at("2026-12-10T04:50:00Z"), state: .done),
            TimelineItem(key: .cancelled, at: nil, state: .current),
        ]
        let t = tree(flight, items, now: "2026-12-11T06:00:00Z")
        XCTAssertEqual(t.groups.map(\.kind), [.beforeYouFly, .cancelled])
        XCTAssertEqual(t.groups.map(\.state), [.done, .now])
        XCTAssertEqual(group(t, .cancelled)?.summary, .cancelled)
        XCTAssertEqual(t.autoExpanded, .cancelled)
    }

    func testT8Diverted() {
        let flight = f0(status: .diverted, actDep: "2026-12-12T04:55:00Z")
        let keys: [TimelineKey] = [.scheduled, .checkinOpen, .gateAssigned, .boarding, .gateClosed, .pushback, .takeoff, .diverted, .landing, .atGate, .belt]
        let done: [(TimelineKey, TimelineState)] = [
            (.scheduled, .done), (.checkinOpen, .done), (.gateAssigned, .done), (.boarding, .done), (.gateClosed, .done),
            (.pushback, .done), (.takeoff, .done), (.diverted, .current),
        ]
        let items = f0Items(keys: keys, states: states(done), details: [.diverted: TimelineDetail(fromArr: "BEK", toArr: "LKO")])
        let t = tree(flight, items, now: "2026-12-12T06:00:00Z")
        XCTAssertEqual(group(t, .inTheAir)?.state, .now)
        XCTAssertEqual(group(t, .inTheAir)?.summary, .diverted(to: "LKO"))
        XCTAssertEqual(t.autoExpanded, .inTheAir)
    }

    func testT9NoCheckinRow() {
        let keys = f0Keys.filter { $0 != .checkinOpen }
        let t = tree(f0(), f0Items(keys: keys), now: "2026-12-01T06:00:00Z")
        XCTAssertNil(group(t, .beforeYouFly))
        XCTAssertEqual(t.autoExpanded, .atDeparture)
    }
}

// MARK: - A: arrival moment

final class ArrivalMomentTests: XCTestCase {
    private let landed = at("2026-12-12T07:52:00Z")
    private let onBlock = at("2026-12-12T07:58:00Z")

    func testA1Taxiing() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: nil, atGate: false, belt: nil)
        XCTAssertEqual(arrivalMoment(input, now: at("2026-12-12T08:00:00Z")), .taxiing(landedAt: landed))
    }

    func testA2AwaitingBelt() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: onBlock, atGate: true, belt: nil)
        XCTAssertEqual(
            arrivalMoment(input, now: at("2026-12-12T08:05:00Z")),
            .awaitingBelt(landedAt: landed, bagsExpectedAt: at("2026-12-12T08:08:00Z"))
        )
    }

    func testA3Belt() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: onBlock, atGate: true, belt: "7", beltIsNew: true, arrTerminal: "1")
        XCTAssertEqual(arrivalMoment(input, now: at("2026-12-12T08:05:00Z")), .belt("7", terminal: "1", isNew: true, landedAt: landed))
    }

    func testA4WindowEndsFortyFiveMinutesAfterOnBlock() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: onBlock, atGate: true, belt: "7", beltIsNew: true, arrTerminal: "1")
        XCTAssertEqual(arrivalMoment(input, now: at("2026-12-12T08:43:00Z")), ArrivalMoment.none)
    }

    func testA5SixtyMinuteFallback() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: nil, atGate: false, belt: "7")
        if case .belt = arrivalMoment(input, now: at("2026-12-12T08:51:00Z")) {} else { XCTFail("still the belt moment") }
        XCTAssertEqual(arrivalMoment(input, now: at("2026-12-12T08:52:00Z")), ArrivalMoment.none)
    }

    func testA6ExcludedHasNoMoment() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: nil, atGate: false, belt: "7", excluded: true)
        XCTAssertEqual(arrivalMoment(input, now: at("2026-12-12T08:00:00Z")), ArrivalMoment.none)
        XCTAssertTrue(f0(status: .diverted, actArr: "2026-12-12T07:52:00Z").arrivalInputs(newFields: []).excluded)
    }

    func testA7LandedStatusUsesTheExpectedArrival() {
        let inputs = f0(status: .landed).arrivalInputs(newFields: [.baggageBelt])
        XCTAssertEqual(inputs.landedAt, at("2026-12-12T07:50:00Z"))
        XCTAssertTrue(inputs.beltIsNew)
        XCTAssertNil(f0().arrivalInputs(newFields: []).landedAt, "not landed: no touchdown")
    }

    func testBeforeTouchdownIsNone() {
        let input = ArrivalInputs(landedAt: landed, onBlockAt: nil, atGate: false, belt: nil)
        XCTAssertEqual(arrivalMoment(input, now: at("2026-12-12T07:00:00Z")), ArrivalMoment.none)
    }
}

// MARK: - S: home sections, C: tone

final class HomeSectionsTests: XCTestCase {
    func testS1OneFlightIsTheHeroOnly() {
        let sections = flightSections([tracked(f0())], now: at("2026-12-01T06:00:00Z"))
        XCTAssertEqual(sections.next?.card.flightId, "f1")
        XCTAssertEqual(sections.upcoming, [])
        XCTAssertFalse(sections.isEmpty)
        XCTAssertFalse(FlightsState(isLoading: false, next: sections.next, upcoming: [], past: []).isEmpty)
    }

    func testS2SoonestIsTheHero() {
        let later = f0(id: "f2", schedDep: "2026-12-15T04:50:00Z", schedArr: "2026-12-15T07:40:00Z", estArr: nil, date: "2026-12-15")
        let sections = flightSections([tracked(later), tracked(f0())], now: at("2026-12-01T06:00:00Z"))
        XCTAssertEqual(sections.next?.card.flightId, "f1")
        XCTAssertEqual(sections.upcoming.map(\.flightId), ["f2"])
    }

    func testS3BeltMomentBeatsInTheAir() {
        let air = f0(id: "air", status: .enRoute, schedDep: "2026-12-12T07:00:00Z", schedArr: "2026-12-12T09:00:00Z", estArr: nil,
                     actDep: "2026-12-12T07:05:00Z")
        let landed = f0(id: "landed", status: .landed, actDep: "2026-12-12T04:55:00Z", actArr: "2026-12-12T07:52:00Z", belt: "7")
        let sections = flightSections([tracked(air), tracked(landed)], now: at("2026-12-12T08:00:00Z"))
        XCTAssertEqual(sections.next?.card.flightId, "landed")
        guard case .belt("7", _, _, _)? = sections.next?.arrival else { return XCTFail("\(String(describing: sections.next?.arrival))") }
        XCTAssertEqual(sections.upcoming.map(\.flightId), ["air"])
    }

    func testS4CancelledIsNeverTheHero() {
        let sections = flightSections([tracked(f0(status: .cancelled))], now: at("2026-12-01T06:00:00Z"))
        XCTAssertNil(sections.next)
        XCTAssertEqual(sections.upcoming.map(\.flightId), ["f1"])
        XCTAssertFalse(sections.isEmpty)
    }

    func testOverdueSearchCardDoesNotAssumeALanding() {
        var flight = f0(status: .enRoute, schedDep: "2026-12-20T23:55:00Z", schedArr: "2026-12-21T03:00:00Z",
                        estArr: "2026-12-21T03:00:00Z", actDep: "2026-12-21T01:23:00Z", date: "2026-12-21")
        let late = at("2026-12-21T10:35:00Z")
        XCTAssertEqual(flight.card(now: at("2026-12-21T05:27:59Z")).statusWord, .inTheAir)
        XCTAssertEqual(flight.card(now: at("2026-12-21T05:28:00Z")).statusWord, .arrivalUnconfirmed)
        let result = flight.card(now: late)
        XCTAssertEqual(result.statusWord, .arrivalUnconfirmed)
        XCTAssertEqual(result.statusLine, .arrivalUnconfirmed)
        XCTAssertEqual(result.tone, .estimated)
        XCTAssertNil(result.progress)
        XCTAssertNil(result.countdown)
        flight.estArr = late.addingTimeInterval(3600)
        XCTAssertEqual(flight.card(now: late).statusWord, .inTheAir)
        flight.estArr = nil
        flight.live = LivePosition(lat: 19, lon: 73, altFt: nil, headingDeg: nil, speedKts: nil, at: late)
        XCTAssertEqual(flight.card(now: late).statusWord, .inTheAir)
        flight.live = nil
        flight.status = .diverted
        XCTAssertEqual(flight.card(now: late).statusWord, .diverted)
        flight.status = .landed
        flight.actArr = late
        XCTAssertEqual(flight.card(now: late).statusWord, .landed)
    }

    func testC1LandedOnTimeHasTheLandedTone() {
        let flight = f0(status: .landed, estArr: nil, actDep: "2026-12-12T04:50:00Z", actArr: "2026-12-12T07:40:00Z")
        XCTAssertEqual(flight.card(now: at("2026-12-12T08:00:00Z")).tone, .landed)
        let late = f0(status: .landed, estArr: nil, actDep: "2026-12-12T05:20:00Z", actArr: "2026-12-12T08:30:00Z")
        XCTAssertEqual(late.card(now: at("2026-12-12T08:40:00Z")).tone, .landed)
        XCTAssertEqual(late.card(now: at("2026-12-12T08:40:00Z")).statusWord, .landed, "the words still say it")
        XCTAssertEqual(f0(status: .diverted).card(now: at("2026-12-12T08:00:00Z")).tone, .cancelled)
    }
}

// MARK: - L: detail order, G: settings

final class DetailAndSettingsTests: XCTestCase {
    func testL1UpcomingOrder() {
        XCTAssertEqual(
            detailSectionOrder(phase: .checkIn, arrivalActive: false, isCancelled: false),
            detailSectionOrder(phase: .upcoming, arrivalActive: false, isCancelled: false)
        )
        XCTAssertEqual(
            detailSectionOrder(phase: .upcoming, arrivalActive: false, isCancelled: false),
            [.status, .timeline, .legs, .prepare, .airportHealth, .map, .airportLinks, .insights, .yourTrip, .alerts]
        )
    }

    func testInAirForecastFirst() {
        XCTAssertEqual(Array(detailSectionOrder(phase: .inAir, arrivalActive: false, isCancelled: false).prefix(2)), [.status, .prepare])
    }

    func testL2ArrivalFirst() {
        XCTAssertEqual(Array(detailSectionOrder(phase: .landed, arrivalActive: true, isCancelled: false).prefix(3)), [.arrival, .status, .timeline])
    }

    func testL3Cancelled() {
        XCTAssertEqual(detailSectionOrder(phase: .cancelled, arrivalActive: false, isCancelled: true), [.status, .timeline, .legs, .yourTrip, .alerts])
    }

    func testEveryOrderHasNoDuplicates() {
        let phases: [FlightPhase] = [.upcoming, .checkIn, .boarding, .inAir, .landed, .cancelled, .diverted]
        for phase in phases {
            for active in [false, true] {
                let order = detailSectionOrder(phase: phase, arrivalActive: active, isCancelled: false)
                XCTAssertEqual(Set(order).count, order.count, "\(phase) \(active)")
            }
        }
    }

    func testG1EveryAlertGroupHasExactlyOneJourney() {
        for group in AlertGroup.allCases {
            let homes = AlertJourney.allCases.filter { $0.groups.contains(group) }
            XCTAssertEqual(homes, [group.journey], "\(group)")
        }
        XCTAssertEqual(AlertJourney.allCases, [.beforeYouFly, .inTheAir, .afterLanding, .disruptions, .pro])
        let sections = alertJourneySections(alertToggles(muted: [], isPro: false))
        XCTAssertEqual(sections.map(\.journey), AlertJourney.allCases)
        XCTAssertEqual(sections.flatMap(\.toggles).count, AlertGroup.allCases.count)
        XCTAssertTrue(AlertGroup.baggage.types.allSatisfy(\.critical), "the baggage hint says it always makes a sound")
    }

    func testG2AlertsSummary() {
        XCTAssertEqual(
            alertsSummary(enabled: 8, total: 11, quietFrom: "23:00", quietUntil: "07:00", notificationsOff: false),
            .on(enabled: 8, total: 11, quiet: QuietRange(from: "23:00", until: "07:00"))
        )
        XCTAssertEqual(alertsSummary(enabled: 8, total: 11, quietFrom: "23:00", quietUntil: "07:00", notificationsOff: true), .off)
        XCTAssertEqual(alertsSummary(enabled: 3, total: 11, quietFrom: nil, quietUntil: nil, notificationsOff: false), .on(enabled: 3, total: 11, quiet: nil))
    }

    func testG3ImportsSummary() {
        XCTAssertEqual(importsSummary(calendarAutoCheck: true, gmailConnected: false, tripItConnected: true, emailForwarding: false), [.calendar, .tripIt])
        XCTAssertEqual(importsSummary(calendarAutoCheck: false, gmailConnected: false, tripItConnected: false, emailForwarding: false), [])
        XCTAssertEqual(accountSummary(isPro: true), .pro)
        XCTAssertEqual(accountSummary(isPro: false), .free)
    }
}
