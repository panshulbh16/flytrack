@testable import FlyTrackCore
import XCTest

// Google Calendar as a second source of calendar import
// (docs/superpowers/specs/2026-12-14-google-calendar-import-design.md).

private let now = parseInstant("2026-12-14T04:00:00Z")!
private let today = LocalDate(year: 2026, month: 12, day: 14)

private func event(
    _ id: String, _ summary: String = "Flight 6E 2341 DEL → BOM", from: String = "2026-12-28T06:00:00+05:30",
    to: String = "2026-12-28T08:10:00+05:30"
) -> CalendarEvent {
    CalendarEvent(id: id, summary: summary, start: CalendarEventTime(dateTime: from), end: CalendarEventTime(dateTime: to))
}

private func item(_ id: String, _ summary: String = "Flight 6E 2341 DEL → BOM", type: String = "fromGmail") -> String {
    """
    {"id":"\(id)","status":"confirmed","summary":"\(summary)","eventType":"\(type)",\
    "start":{"dateTime":"2026-12-28T06:00:00+05:30","timeZone":"Asia/Kolkata"},"end":{"dateTime":"2026-12-28T08:10:00+05:30"}}
    """
}

private func page(_ items: [String], next: String? = nil) -> String {
    "{\"items\":[\(items.joined(separator: ","))]" + (next.map { ",\"nextPageToken\":\"\($0)\"" } ?? "") + "}"
}

private func query(_ request: URLRequest, _ name: String) -> [String] {
    (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).filter { $0.name == name }.compactMap(\.value)
}

@MainActor
private final class FakeGoogleTokens: GmailTokenProviding {
    var first: GmailTokenResult = .granted("t1")
    var second: GmailTokenResult = .granted("t2")
    var onSilent: (() -> Void)?
    func silentToken() async -> GmailTokenResult { onSilent?(); return first }
    func refresh() async -> GmailTokenResult { second }
}

/// Answers in order; the last one repeats.
@MainActor
private final class GoogleServer {
    var answers: [(Int, String)]
    var requests: [URLRequest] = []
    var offline = false
    var onRequest: (() -> Void)?
    init(_ answers: [(Int, String)]) { self.answers = answers }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        requests.append(request)
        onRequest?()
        if offline { throw URLError(.notConnectedToInternet) }
        let next = answers.count > 1 ? answers.removeFirst() : answers[0]
        return (Data(next.1.utf8), next.0)
    }
}

@MainActor
final class GoogleCalendarReaderTests: XCTestCase {
    private let store = InMemoryCalendarPickupStore()
    private let tokens = FakeGoogleTokens()

    override func setUp() async throws { store.state.googleEmail = "me@example.com" }

    private func reader(_ server: GoogleServer, enabled: Bool = true) -> GoogleCalendarReader {
        GoogleCalendarReader(
            store: store, tokens: tokens, clock: ManualClock(now), isEnabled: enabled, fetch: { try await server.answer($0) }
        )
    }

    /// The quiet scan's window.
    private func read(_ reader: GoogleCalendarReader, from: Date = now, to: Date = now.addingTimeInterval(86_400)) async -> GoogleCalendarRead {
        await reader.events(from: from, to: to)
    }

    func testTheRequestAsksOnlyForWhatTheParserReads() {
        let request = googleCalendarRequest(token: "abc", from: now, to: now.addingTimeInterval(60), pageToken: "a+b/c=")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.host, "www.googleapis.com")
        XCTAssertEqual(request.url?.path, "/calendar/v3/calendars/primary/events")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer abc")
        XCTAssertEqual(query(request, "timeMin"), ["2026-12-14T04:00:00Z"])
        XCTAssertEqual(query(request, "timeMax"), ["2026-12-14T04:01:00Z"])
        XCTAssertEqual(query(request, "singleEvents"), ["true"])
        XCTAssertEqual(query(request, "orderBy"), ["startTime"])
        XCTAssertEqual(query(request, "maxResults"), ["2500"])
        XCTAssertEqual(query(request, "eventTypes"), ["default", "fromGmail"])
        XCTAssertEqual(query(request, "fields"), ["nextPageToken,nextSyncToken,items(id,status,summary,description,location,start,end,eventType)"])
        XCTAssertEqual(query(request, "pageToken"), ["a+b/c="])
        XCTAssertTrue(request.url!.absoluteString.contains("a%2Bb"), "a bare + would reach Google as a space")
        XCTAssertFalse(request.url!.absoluteString.contains("abc"), "no token in the address")
    }

    func testParsesGooglesReply() throws {
        let body = """
        {"kind":"calendar#events","nextPageToken":"p2","items":[
        \(item("a")),
        {"id":"b","summary":"Trip","start":{"date":"2026-12-28"},"end":{"date":"2026-12-29"},"hangoutLink":"x","extra":{"y":[1]}},
        {"id":"c","status":"cancelled"},
        {"summary":"no id"}]}
        """
        let reply = try XCTUnwrap(parseGoogleEvents(Data(body.utf8)))
        XCTAssertEqual(reply.next, "p2")
        XCTAssertEqual(reply.events.map(\.id), ["google:a:2026-12-28T06:00:00+05:30", "google:b:2026-12-28", "google:c:"])
        XCTAssertEqual(reply.events[0].eventType, "fromGmail")
        XCTAssertEqual(reply.events[0].start?.timeZone, "Asia/Kolkata")
        XCTAssertEqual(reply.events[1].start?.date, "2026-12-28")
        XCTAssertEqual(reply.events[2].status, "cancelled")
        XCTAssertNil(parseGoogleEvents(Data("<html>".utf8)))
        XCTAssertEqual(parseGoogleEvents(Data("{}".utf8))?.events, [])
    }

    func testIncrementalCheckAndExpiredCursorRecovery() async {
        let server = GoogleServer([(200, #"{"nextSyncToken":"one+"}"#), (200, #"{"nextSyncToken":"two"}"#),
                                   (410, "{}"), (200, page([item("new")]))])
        let client = reader(server)
        _ = await read(client)
        _ = await read(client)
        let answer = await read(client)
        guard case .events(let rows, false) = answer else { return XCTFail() }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(server.requests.count, 4)
        guard server.requests.count == 4 else { return }
        XCTAssertEqual(query(server.requests[1], "syncToken"), ["one+"])
        XCTAssertTrue(query(server.requests[1], "timeMin").isEmpty)
        XCTAssertTrue(query(server.requests[1], "orderBy").isEmpty)
        XCTAssertEqual(query(server.requests[2], "syncToken"), ["two"])
        XCTAssertTrue(query(server.requests[3], "syncToken").isEmpty)
    }

    func testReadsEveryPage() async {
        let server = GoogleServer([(200, page([item("a")], next: "p2")), (200, page([], next: "p3")), (200, page([item("b")]))])
        let answer = await read(reader(server))
        guard case .events(let events, let truncated) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(events.map(name), ["a", "b"])
        XCTAssertFalse(truncated)
        XCTAssertEqual(server.requests.map { query($0, "pageToken") }, [[], ["p2"], ["p3"]])
    }

    func testReadsFromNowForwardFirstAndKeepsAnOverlapOnce() async {
        let server = GoogleServer([(200, page([item("now"), item("later")])), (200, page([item("old"), item("now")]))])
        let answer = await read(reader(server), from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(86_400))
        guard case .events(let events, _) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(events.map(name), ["now", "later", "old"])
        XCTAssertEqual(query(server.requests[0], "timeMin"), ["2026-12-14T04:00:00Z"])
        XCTAssertEqual(query(server.requests[1], "timeMin"), ["2026-12-13T04:00:00Z"])
        XCTAssertEqual(query(server.requests[1], "timeMax"), ["2026-12-14T04:00:00Z"])
    }

    /// Google's own id, without our prefix and the start.
    private func name(_ event: CalendarEvent) -> String { String(event.id.split(separator: ":")[1]) }

    func testTheCapDropsTheOldestPastEvents() async {
        let past = (0..<6).map { "p\($0)" }
        let server = GoogleServer([
            (200, page([item("f1"), item("f2")])), (200, page(past.prefix(3).map { item($0) }, next: "2")),
            (200, page(past.suffix(3).map { item($0) })),
        ])
        let reader = GoogleCalendarReader(
            store: store, tokens: tokens, clock: ManualClock(now), isEnabled: true, maxEvents: 5, fetch: { try await server.answer($0) })
        let answer = await read(reader, from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(86_400))
        guard case .events(let events, let truncated) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(events.map(name), ["f1", "f2", "p3", "p4", "p5"])
        XCTAssertTrue(truncated)
    }

    func testAnEndlessListStops() async {
        let server = GoogleServer([(200, page([item("a")], next: "again"))])
        let answer = await read(reader(server))
        guard case .events(_, let truncated) = answer else { return XCTFail("\(answer)") }
        XCTAssertTrue(truncated)
        XCTAssertLessThanOrEqual(server.requests.count, 20)
    }

    func testA401IsRetriedOnceWithAFreshToken() async {
        let server = GoogleServer([(401, "{}"), (200, page([item("a")]))])
        let answer = await read(reader(server))
        guard case .events(let events, _) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(server.requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer t1", "Bearer t2"])
        XCTAssertNil(store.state.googleNeedsReconnect)
    }

    func testLostAccessAsksToReconnect() async {
        for body in [(401, "{}"), (403, #"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#)] {
            store.state.googleNeedsReconnect = nil
            let answer = await read(reader(GoogleServer([body])))
            XCTAssertEqual(answer, .needsReconnect, "\(body)")
            XCTAssertEqual(store.state.googleNeedsReconnect, true)
            XCTAssertEqual(store.state.googleEmail, "me@example.com", "stays connected, so the app can say Reconnect")
        }
        tokens.first = .needsUser
        store.state.googleNeedsReconnect = nil
        let answer = await read(reader(GoogleServer([(200, page([]))])))
        XCTAssertEqual(answer, .needsReconnect)
        XCTAssertEqual(store.state.googleNeedsReconnect, true)
    }

    func testAPassingProblemIsNotLostAccess() async {
        for body in [
            (403, #"{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}"#), (403, #"{"error":{"errors":[{"reason":"accessNotConfigured"}]}}"#),
            (429, "{}"), (500, "{}"), (404, "{}"), (200, "<html>"),
        ] {
            let answer = await read(reader(GoogleServer([body])))
            XCTAssertEqual(answer, .unavailable, "\(body)")
        }
        let offline = GoogleServer([(200, page([]))])
        offline.offline = true
        let answer = await read(reader(offline))
        XCTAssertEqual(answer, .unavailable)
        for result in [GmailTokenResult.offline, .failed, .notConfigured] {
            tokens.first = result
            let answer = await read(reader(GoogleServer([(200, page([]))])))
            XCTAssertEqual(answer, .unavailable, "\(result)")
        }
        XCTAssertNil(store.state.googleNeedsReconnect)
    }

    func testAWorkingReadClearsReconnect() async {
        store.state.googleNeedsReconnect = true
        _ = await read(reader(GoogleServer([(200, page([]))])))
        XCTAssertNil(store.state.googleNeedsReconnect)
    }

    func testNothingIsReadWhenNotConnectedOrSwitchedOff() async {
        let server = GoogleServer([(200, page([item("a")]))])
        let off = reader(server, enabled: false)
        XCTAssertFalse(off.isConnected)
        let offAnswer = await read(off)
        XCTAssertEqual(offAnswer, .notConnected)
        store.state.googleEmail = nil
        let answer = await read(reader(server))
        XCTAssertEqual(answer, .notConnected)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testDisconnectingOrSwitchingDuringTheReadDropsTheAnswer() async {
        for (status, body) in [(200, page([item("a")])), (401, "{}")] {
            for next in [nil, "other@example.com"] {
                store.state = CalendarPickupState()
                store.state.googleEmail = "me@example.com"
                let server = GoogleServer([(status, body)])
                server.onRequest = { self.store.state.googleEmail = next }
                let answer = await read(reader(server))
                XCTAssertEqual(answer, .notConnected)
                XCTAssertNil(store.state.googleNeedsReconnect, "never flags the next account")
            }
        }
    }
}

@MainActor
private final class FakeGoogleCalendar: GoogleCalendarReading {
    var isConnected = true
    var read: GoogleCalendarRead = .events([], truncated: false)
    var onRead: (() -> Void)?
    func events(from: Date, to: Date) async -> GoogleCalendarRead { onRead?(); return read }
}

@MainActor
final class CombinedCalendarTests: XCTestCase {
    private let device = FakeDeviceCalendar()
    private let google = FakeGoogleCalendar()
    private lazy var both = CombinedCalendar(device: device, google: google)

    private func read() async -> DeviceCalendarRead { await both.events(from: now, to: now.addingTimeInterval(60)) }

    func testEitherSourceIsAccess() {
        XCTAssertEqual(both.authorization(), .fullAccess)
        google.isConnected = false
        XCTAssertEqual(both.authorization(), .notDetermined)
        device.auth = .fullAccess
        XCTAssertEqual(both.authorization(), .fullAccess)
    }

    func testAskingForAccessIsAboutTheiPhone() async {
        let granted = await both.requestFullAccess()
        XCTAssertTrue(granted)
        XCTAssertEqual(device.requests, 1)
    }

    func testMergesAndDropsTheSameEvent() async {
        device.auth = .fullAccess
        let deviceCopy = event("d1", "Trip to Goa ", from: "2026-12-28T00:30:00Z", to: "2026-12-28T02:40:00Z")
        let deviceDay = CalendarEvent(
            id: "d2", summary: "Goa", start: CalendarEventTime(date: "2026-12-28"), end: CalendarEventTime(date: "2026-12-28"))
        device.read = .events([deviceCopy, deviceDay], truncated: false)
        let sameTime = event("google:1", "Trip to Goa")
        // Google's all-day end is the day after; the iPhone's is the last day.
        let sameDay = CalendarEvent(
            id: "google:2", summary: "Goa", start: CalendarEventTime(date: "2026-12-28"), end: CalendarEventTime(date: "2026-12-29"))
        let otherTime = event("google:3", "Trip to Goa", from: "2026-12-29T06:00:00+05:30", to: "2026-12-29T08:10:00+05:30")
        let untitled = CalendarEvent(id: "google:4", start: CalendarEventTime(date: "2026-12-28"))
        google.read = .events([sameTime, sameDay, otherTime, untitled], truncated: true)
        let answer = await read()
        XCTAssertEqual(answer, .events([deviceCopy, deviceDay, otherTime, untitled], truncated: true, google: .ok))
    }

    func testGoogleDownKeepsTheiPhonesFlights() async {
        device.auth = .fullAccess
        device.read = .events([event("d1")], truncated: false)
        google.read = .unavailable
        let down = await read()
        XCTAssertEqual(down, .events([event("d1")], truncated: false, google: .unavailable))
        google.read = .needsReconnect
        let lost = await read()
        XCTAssertEqual(lost, .events([event("d1")], truncated: false, google: .needsReconnect))
    }

    func testGoogleAloneWorksWithTheiPhoneCalendarOff() async {
        device.auth = .denied
        device.read = .noPermission
        google.read = .events([event("google:1")], truncated: false)
        let answer = await read()
        XCTAssertEqual(answer, .events([event("google:1")], truncated: false, google: .ok))
    }

    func testWithoutGoogleNothingChanges() async {
        google.read = .notConnected
        for answer in [DeviceCalendarRead.noPermission, .unavailable, .events([event("d1")], truncated: true)] {
            device.read = answer
            let result = await read()
            XCTAssertEqual(result, answer)
        }
    }

    // MARK: through the real scans

    private func fullScan(_ store: InMemoryCalendarPickupStore) -> CalendarImportModel {
        CalendarImportModel(
            calendar: both, airports: FixedCatalog(), flights: FakeFlights(), logbook: FakeLogbook(), pickup: store,
            clock: ManualClock(now), homeTimeZone: "Asia/Kolkata")
    }

    private func quietScan(_ store: InMemoryCalendarPickupStore) -> CalendarAutoPickupModel {
        CalendarAutoPickupModel(
            calendar: both, airports: FixedCatalog(), flights: FakeFlights(), store: store, clock: ManualClock(now),
            homeTimeZone: "Asia/Kolkata")
    }

    func testTheSameFlightFromBothIsOneRow() async {
        device.auth = .fullAccess
        device.read = .events([event("d1", "6E 2341 to Mumbai")], truncated: false)
        google.read = .events([event("google:1", "Flight to Mumbai (6E 2341)")], truncated: false)
        let model = fullScan(InMemoryCalendarPickupStore())
        await model.start()
        guard case .results(let results) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(results.finds.upcoming.map(\.flight), ["6E 2341"])
        XCTAssertEqual(results.google, .ok)
    }

    func testAnEventWithOneAirportAndNoNumberIsOneRow() async {
        device.auth = .fullAccess
        device.read = .events([event("d1", "Flight from DEL", from: "2026-12-28T00:30:00Z", to: "2026-12-28T02:40:00Z")], truncated: false)
        google.read = .events([event("google:1", "Flight from DEL")], truncated: false)
        let model = fullScan(InMemoryCalendarPickupStore())
        await model.start()
        guard case .results(let results) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(results.finds.upcoming.count, 1)
    }

    /// Google keeps an event's id when the airline moves the flight.
    func testAFlightThatMovedDayIsOfferedAgain() async throws {
        let store = InMemoryCalendarPickupStore()
        func reply(_ day: String) throws -> GoogleCalendarRead {
            .events(try XCTUnwrap(parseGoogleEvents(Data(page([item("a")]).replacingOccurrences(of: "2026-12-28", with: day).utf8))).events, truncated: false)
        }
        google.read = try reply("2026-12-28")
        _ = await quietScan(store).runIfDue(manual: true)
        store.update(today: today) { $0 = $0.dismissing($0.pending) }
        google.read = try reply("2026-12-29")
        let outcome = await quietScan(store).runIfDue(manual: true)
        XCTAssertEqual(outcome, .scanned(added: 1, google: .ok))
        XCTAssertEqual(store.state.pending.map(\.date), [LocalDate(year: 2026, month: 12, day: 29)])
    }

    /// The airline moved the flight before the user reviewed it: only the new day waits.
    func testAMovedFlightReplacesItsWaitingEntry() async throws {
        func reply(_ day: String) throws -> GoogleCalendarRead {
            .events(try XCTUnwrap(parseGoogleEvents(Data(page([item("a")]).replacingOccurrences(of: "2026-12-28", with: day).utf8))).events, truncated: false)
        }
        let day29 = LocalDate(year: 2026, month: 12, day: 29)
        let quiet = InMemoryCalendarPickupStore()
        google.read = try reply("2026-12-28")
        _ = await quietScan(quiet).runIfDue(manual: true)
        google.read = try reply("2026-12-29")
        let outcome = await quietScan(quiet).runIfDue(manual: true)
        XCTAssertEqual(outcome, .scanned(added: 1, google: .ok))
        XCTAssertEqual(quiet.state.pending.map(\.date), [day29])

        let full = InMemoryCalendarPickupStore()
        google.read = try reply("2026-12-28")
        _ = await quietScan(full).runIfDue(manual: true)
        google.read = try reply("2026-12-29")
        await fullScan(full).start()
        XCTAssertTrue(full.state.pending.isEmpty, "the list showed the new day; the old one must not come back")
    }

    /// Every occurrence of a repeating iPhone event has the same identifier: the next one is not a move.
    func testEachOccurrenceOfARepeatingEventKeepsItsEntry() async {
        google.read = .notConnected
        device.auth = .fullAccess
        let first = event("ABC:1798424400", from: "2026-12-28T06:00:00+05:30", to: "2026-12-28T08:10:00+05:30")
        let second = event("ABC:1799029200", from: "2027-01-04T06:00:00+05:30", to: "2027-01-04T08:10:00+05:30")
        device.read = .events([first, second], truncated: false)
        let store = InMemoryCalendarPickupStore()
        _ = await quietScan(store).runIfDue(manual: true)
        XCTAssertEqual(store.state.pending.count, 2)
        // The quiet check, 13 hours on, offers nothing again: what it removed would stay removed.
        let later = CalendarAutoPickupModel(
            calendar: both, airports: FixedCatalog(), flights: FakeFlights(), store: store,
            clock: ManualClock(now.addingTimeInterval(13 * 3600)), homeTimeZone: "Asia/Kolkata")
        let outcome = await later.runIfDue()
        XCTAssertEqual(outcome, .scanned(added: 0))
        XCTAssertEqual(store.state.pending.count, 2)
    }

    /// A new time on the same day, or the same flight now kept from another event, is not a move.
    func testASameDayChangeKeepsItsEntry() async {
        google.read = .notConnected
        device.auth = .fullAccess
        let first = event("ABC:1798424400")
        let second = event("ABC:1799029200", from: "2027-01-04T06:00:00+05:30", to: "2027-01-04T08:10:00+05:30")
        let laterTime = event("ABC:1798426200", from: "2026-12-28T06:30:00+05:30", to: "2026-12-28T08:40:00+05:30")
        let otherEvent = event("AAA:1798424400")
        for changed in [[laterTime, second], [first, second, otherEvent]] {
            device.read = .events([first, second], truncated: false)
            let store = InMemoryCalendarPickupStore()
            _ = await quietScan(store).runIfDue(manual: true)
            device.read = .events(changed, truncated: false)
            let later = CalendarAutoPickupModel(
                calendar: both, airports: FixedCatalog(), flights: FakeFlights(), store: store,
                clock: ManualClock(now.addingTimeInterval(13 * 3600)), homeTimeZone: "Asia/Kolkata")
            _ = await later.runIfDue()
            XCTAssertEqual(store.state.pending.map(\.date), [LocalDate(year: 2026, month: 12, day: 28), LocalDate(year: 2027, month: 1, day: 4)])
        }
    }

    func testAScanThatReadNothingIsNotTheLastCheck() async {
        for read in [GoogleCalendarRead.unavailable, .needsReconnect] {
            google.read = read
            let store = InMemoryCalendarPickupStore()
            store.state.lastScanAt = 7
            _ = await quietScan(store).runIfDue()
            XCTAssertEqual(store.state.lastScanAt, 7)
            await fullScan(store).start()
            XCTAssertEqual(store.state.lastScanAt, 7)
        }
    }

    func testGoogleDownDuringTheQuietScan() async {
        device.auth = .fullAccess
        device.read = .events([event("d1")], truncated: false)
        google.read = .unavailable
        let outcome = await quietScan(InMemoryCalendarPickupStore()).runIfDue()
        XCTAssertEqual(outcome, .scanned(added: 1, google: .unavailable))
    }

    func testSignOutOrAccountChangeDuringAScanWritesNothing() async {
        google.read = .events([event("google:1")], truncated: false)
        let changes: [(InMemoryCalendarPickupStore) -> Void] = [
            { $0.clear() }, { $0.state.googleEmail = nil }, { $0.state.googleEmail = "other@example.com" },
        ]
        for change in changes {
            let full = InMemoryCalendarPickupStore()
            full.state.googleEmail = "me@example.com"
            google.onRead = { change(full) }
            let model = fullScan(full)
            await model.start()
            XCTAssertTrue(full.state.seen.isEmpty)
            XCTAssertNil(full.state.lastScanAt)
            XCTAssertEqual(model.state, .intro)

            let quiet = InMemoryCalendarPickupStore()
            quiet.state.googleEmail = "me@example.com"
            google.onRead = { change(quiet) }
            let outcome = await quietScan(quiet).runIfDue(manual: true)
            XCTAssertEqual(outcome, .skipped)
            XCTAssertTrue(quiet.state.pending.isEmpty && quiet.state.seen.isEmpty)
        }
    }
}

@MainActor
final class GooglePickupRulesTests: XCTestCase {
    private let device = FakeDeviceCalendar()
    private let store = InMemoryCalendarPickupStore()
    private let clock = ManualClock(now)

    override func setUp() async throws {
        device.auth = .fullAccess
        device.read = .events([event("d1")], truncated: false)
    }

    private func scan(manual: Bool, flights: FlightRepository = FakeFlights()) async -> CalendarAutoScanOutcome {
        await CalendarAutoPickupModel(
            calendar: device, airports: FixedCatalog(), flights: flights, store: store, clock: clock, homeTimeZone: "Asia/Kolkata"
        ).runIfDue(manual: manual)
    }

    /// Listed once in "Find my flights" and not added.
    private func listOnce() async {
        await CalendarImportModel(
            calendar: device, airports: FixedCatalog(), flights: FakeFlights(), logbook: FakeLogbook(), pickup: store,
            clock: clock, homeTimeZone: "Asia/Kolkata"
        ).start()
        XCTAssertEqual(store.state.seen.count, 1)
        XCTAssertTrue(store.state.pending.isEmpty)
    }

    func testRefetchOffersAFlightThatWasListedButNotAdded() async {
        await listOnce()
        let quiet = await scan(manual: false)
        XCTAssertEqual(quiet, .scanned(added: 0), "the automatic check does not nag")
        let refetch = await scan(manual: true)
        XCTAssertEqual(refetch, .scanned(added: 1))
        XCTAssertEqual(store.state.pending.map(\.flight), ["6E 2341"])
        XCTAssertEqual(store.state.seen.count, 1)
    }

    func testRefetchTwiceKeepsOneEntry() async {
        _ = await scan(manual: true)
        let again = await scan(manual: true)
        XCTAssertEqual(again, .scanned(added: 0))
        XCTAssertEqual(store.state.pending.count, 1)
        XCTAssertEqual(store.state.seen.count, 1)
    }

    /// Added to the Passport (archived): the list of tracked flights leaves it out.
    func testRefetchNeverOffersAnArchivedFlight() async {
        let outcome = await CalendarAutoPickupModel(
            calendar: device, airports: FixedCatalog(), flights: FakeFlights(), store: store, clock: clock, homeTimeZone: "Asia/Kolkata",
            trackedKeys: { [TrackedKey(flightCompact: "6E2341", date: LocalDate(year: 2026, month: 12, day: 28))] }
        ).runIfDue(manual: true)
        XCTAssertEqual(outcome, .scanned(added: 0))
    }

    /// Added with "Already flew? Add a past flight": not new in "Find my flights", not on the banner.
    func testAnArchivedFlightIsAlreadyAdded() async {
        let added: Set<TrackedKey> = [TrackedKey(flightCompact: "6E2341", date: LocalDate(year: 2026, month: 12, day: 28))]
        let model = CalendarImportModel(
            calendar: device, airports: FixedCatalog(), flights: FakeFlights(), logbook: FakeLogbook(), pickup: store,
            clock: clock, homeTimeZone: "Asia/Kolkata", trackedKeys: { added })
        await model.start()
        guard case .results(let results) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(results.finds.upcoming.map(\.state), [.new], "a later flight they hid stays new: Track brings it back")
        let flown = results.finds.withAdded(added, today: LocalDate(year: 2026, month: 12, day: 28))
        XCTAssertEqual(flown.upcoming.map(\.state), [.inPassport])
        XCTAssertEqual(flown.upcoming.map(\.selected), [false])

        let waiting = CalendarPendingFind(
            id: "device:d1", key: "n:6E2341:2026-12-28", flight: "6E 2341", carrier: "6E", number: "2341", fromIata: "DEL",
            toIata: "BOM", date: LocalDate(year: 2026, month: 12, day: 28), departTime: "06:00")
        XCTAssertEqual(visibleCalendarBannerEntries([waiting], today: today, tracked: []).count, 1)
        XCTAssertTrue(visibleCalendarBannerEntries([waiting], today: today, tracked: [], added: added).isEmpty)
    }

    /// The iPhone's calendar may hold the same flight: the next quiet check must be free to offer it.
    func testDisconnectingForgetsWhatGoogleFound() {
        let day = LocalDate(year: 2026, month: 12, day: 28)
        var state = CalendarPickupState()
        state.seen = [CalendarPickupEntry(id: "device:google:1:x", key: "a", date: day), CalendarPickupEntry(id: "device:ABC:1", key: "b", date: day)]
        state.dismissed = [CalendarPickupEntry(id: "device:google:2:x", key: "c", date: day)]
        let after = state.connectingGoogle("me@example.com").withoutGoogle()
        XCTAssertEqual(after.seen.map(\.key), ["b"])
        XCTAssertEqual(after.dismissed.map(\.key), ["c"], "dismissed stays dismissed")
    }

    func testRefetchNeverOffersADismissedFlight() async {
        _ = await scan(manual: true)
        store.update(today: today) { $0 = $0.dismissing($0.pending) }
        let again = await scan(manual: true)
        XCTAssertEqual(again, .scanned(added: 0))
        XCTAssertTrue(store.state.pending.isEmpty)
    }

    /// Written by build 1.0 (261213.1804), before the Google fields. A failed decode would reset every switch.
    func testAStoreSavedByTodaysAppStillLoads() throws {
        let old = """
        {"autoPickup":false,"lastAutoScanAt":5,"promoDone":true,"seen":[],"pending":[],\
        "dismissed":[{"id":"device:a","key":"n:6E2341:2026-12-28","date":"2026-12-28"}]}
        """
        let state = try JSONDecoder().decode(CalendarPickupState.self, from: Data(old.utf8))
        XCTAssertFalse(state.autoPickup)
        XCTAssertTrue(state.promoDone)
        XCTAssertEqual(state.dismissed.count, 1)
        XCTAssertNil(state.googleEmail)
    }

    func testConnectingAndDisconnecting() {
        func waiting(_ id: String) -> CalendarPendingFind {
            CalendarPendingFind(
                id: id, key: id, flight: "6E 1", carrier: "6E", number: "1", fromIata: nil, toIata: nil,
                date: LocalDate(year: 2026, month: 12, day: 28), departTime: nil)
        }
        var state = CalendarPickupState()
        state.autoPickup = false
        state.googleNeedsReconnect = true
        state = state.connectingGoogle("me@example.com")
        XCTAssertNil(state.googleNeedsReconnect)
        state.pending = [waiting("device:google:1"), waiting("device:ABC:1")]
        XCTAssertEqual(state.connectingGoogle("ME@example.com").pending.count, 2, "the same account again")
        XCTAssertEqual(state.connectingGoogle("other@example.com").pending.map(\.id), ["device:ABC:1"])
        let after = state.withoutGoogle()
        XCTAssertNil(after.googleEmail)
        XCTAssertNil(after.googleNeedsReconnect)
        XCTAssertEqual(after.pending.map(\.id), ["device:ABC:1"])
        XCTAssertFalse(after.autoPickup, "the user's own choices stay")
    }

    func testTheRefetchLine() {
        let line = calendarRefetchParts
        XCTAssertEqual(line(.scanned(added: 0), 0), [.nothingNew])
        XCTAssertEqual(line(.scanned(added: 0), 2), [.toReview(2)], "waiting from before counts")
        XCTAssertEqual(line(.scanned(added: 1, google: .ok), 1), [.toReview(1)])
        XCTAssertEqual(line(.scanned(added: 0, google: .unavailable), 0), [.googleUnavailable], "never 'no new flights'")
        XCTAssertEqual(line(.scanned(added: 1, google: .unavailable), 2), [.toReview(2), .googleUnavailable])
        XCTAssertEqual(line(.scanned(added: 0, google: .needsReconnect), 0), [.googleNeedsReconnect])
        XCTAssertEqual(line(.unreadable, 0), [.unavailable])
        XCTAssertEqual(line(.skipped, 0), [.pending])
    }

    func testEverySignInKeepsTheConnectedPermissions() {
        XCTAssertEqual(googleScopes(adding: googleCalendarScope, connected: []), [googleCalendarScope])
        XCTAssertEqual(googleScopes(adding: googleCalendarScope, connected: ["gmail", googleCalendarScope]), ["gmail", googleCalendarScope])
        XCTAssertEqual(googleScopes(adding: nil, connected: [googleCalendarScope]), [googleCalendarScope])
        XCTAssertEqual(googleScopes(adding: nil, connected: []), [])
    }
}
