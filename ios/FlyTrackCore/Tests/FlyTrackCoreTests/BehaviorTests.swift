import Foundation
import XCTest
@testable import FlyTrackCore

final class PushTests: XCTestCase {
    func testCopiedFCMFixture() throws {
        let data = try Data(contentsOf: Bundle.module.url(forResource: "fcm_messages", withExtension: "json", subdirectory: "Fixtures")!)
        let object = try XCTUnwrap(JSON.object(from: data))
        let alert = object["alert"] as! [String: Any]
        let strings = alert.compactMapValues { JSON.string($0) }
        let parsed = parseIncomingPush(strings)
        guard case .alert(let message) = parsed else { return XCTFail("\(parsed)") }
        XCTAssertEqual(message.flightId, "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        XCTAssertEqual(message.eventType, .gateChange)
        XCTAssertEqual(message.channelId, "flight_critical")
        XCTAssertEqual(message.tag, "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:gate")
        XCTAssertEqual(message.interruptionLevel, "time-sensitive")
        XCTAssertEqual(message.title, "Gate change: 6E 2341 → Gate 31 (T1)")

        let sync = (object["sync"] as! [String: Any]).compactMapValues { JSON.string($0) }
        guard case .sync(let id, let json) = parseIncomingPush(sync) else { return XCTFail() }
        XCTAssertEqual(id, "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        let merged = mergeCompactFlight(json: json!, into: nil)
        XCTAssertEqual(merged?.designator, "6E 2341")
        XCTAssertEqual(merged?.status, .boarding)
        XCTAssertEqual(merged?.depGate, "31")
        XCTAssertEqual(FlightTimeFormat.time(merged!.estDep!, tz: "Asia/Kolkata"), "19:05")
    }

    func testApnsEnvelopeOverridesTheFallback() throws {
        // Shape produced by buildAlertMessage / buildSyncMessage in notify.ts.
        let json = """
        {"data":{"kind":"alert","flight_id":"f1","event_id":"e1","event_type":"DEPARTED","title":"Gone","body":"In the air"},
         "apns":{"headers":{"apns-push-type":"alert","apns-priority":"10","apns-collapse-id":"f1:departed"},
                 "payload":{"aps":{"interruption-level":"active","thread-id":"f1:departed","category":"OPEN_FLIGHT"}}}}
        """.data(using: .utf8)!
        guard case .alert(let message) = parseIncomingPush(messageJSON: json) else { return XCTFail() }
        XCTAssertEqual(message.channelId, "flight_updates")
        XCTAssertEqual(message.interruptionLevel, "active")
        XCTAssertEqual(message.tag, "f1:departed")
        XCTAssertEqual(message.notificationId, notificationId(for: "f1:departed"))
    }

    func testSyncApnsIsBackgroundAndCollapses() throws {
        let json = """
        {"data":{"kind":"sync","flight_id":"f1","flight":"{\\"id\\":\\"f1\\",\\"c\\":\\"6E\\",\\"n\\":\\"1\\",\\"d\\":\\"2026-11-25\\",\\"dep\\":\\"DEL\\",\\"arr\\":\\"BOM\\",\\"u\\":\\"2026-11-25T12:00:00Z\\"}"},
         "apns":{"headers":{"apns-push-type":"background","apns-priority":"5","apns-collapse-id":"sync:f1"},
                 "payload":{"aps":{"content-available":1}}}}
        """.data(using: .utf8)!
        guard case .sync(let id, let flight) = parseIncomingPush(messageJSON: json) else { return XCTFail() }
        XCTAssertEqual(id, "f1")
        XCTAssertEqual(mergeCompactFlight(json: flight!, into: nil)?.flightNumber, "1")
    }

    func testStaleCompactPayloadIsIgnored() {
        let existing = Flight(
            id: "f1", carrierIata: "6E", flightNumber: "1", flightDate: LocalDate.parse("2026-11-25")!,
            depIata: "DEL", arrIata: "BOM", depGate: "12", updatedAt: parseInstant("2026-11-25T13:00:00Z")
        )
        let older = #"{"id":"f1","c":"6E","n":"1","d":"2026-11-25","dep":"DEL","arr":"BOM","dg":"99","u":"2026-11-25T12:00:00Z"}"#
        XCTAssertNil(mergeCompactFlight(json: older, into: existing))
        let newer = #"{"id":"f1","c":"6E","n":"1","d":"2026-11-25","dep":"DEL","arr":"BOM","dg":"31","u":"2026-11-25T14:00:00Z"}"#
        XCTAssertEqual(mergeCompactFlight(json: newer, into: existing)?.depGate, "31")
        XCTAssertEqual(mergeCompactFlight(json: newer, into: existing)?.depCheckin, nil)
    }

    func testUnknownAlertStillShowsOnTheCriticalChannel() {
        let parsed = parseIncomingPush(["kind": "alert", "flight_id": "f1", "event_type": "FUTURE", "title": "New"])
        guard case .alert(let message) = parsed else { return XCTFail() }
        XCTAssertNil(message.eventType)
        XCTAssertEqual(message.channelId, "flight_critical")
        XCTAssertEqual(message.interruptionLevel, "time-sensitive")
    }

    func testMissingFlightIsIgnored() {
        XCTAssertEqual(parseIncomingPush(["kind": "alert", "title": "Hi"]), .ignored)
    }

    func testLaunchOpensTheFlightFromAPushOrURL() {
        let id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        XCTAssertEqual(resolveLaunch(url: nil, flightId: id, shared: nil), .openFlight(id))
        XCTAssertEqual(resolveLaunch(url: URL(string: "flightnudge://flight/\(id)"), flightId: nil, shared: nil), .openFlight(id))
        XCTAssertNil(resolveLaunch(url: URL(string: "flightnudge://flight/not-a-uuid"), flightId: nil, shared: nil))
        let share = SharedContent(text: "6E 2341")
        XCTAssertEqual(resolveLaunch(url: nil, flightId: nil, shared: share), .importShared(share))
    }
}

final class PresentationTests: XCTestCase {
    func testDelayedCardUsesTheAirportClock() {
        let flight = sampleFlight(estDep: "2026-11-25T13:20:00Z", schedDep: "2026-11-25T12:55:00Z")
        let card = flight.card(now: parseInstant("2026-11-22T10:00:00Z")!)
        XCTAssertEqual(card.statusWord, .delayed)
        XCTAssertEqual(card.tone, .delayed)
        XCTAssertEqual(card.departure?.time, "18:50")
        XCTAssertEqual(card.departure?.replacedTime, "18:25")
        XCTAssertEqual(card.depCity, "New Delhi")
        if case .departsOn(.inDays(let days)) = card.countdown {
            XCTAssertEqual(days, 3)
        } else {
            XCTFail("\(String(describing: card.countdown))")
        }
    }

    func testHomeGroupsTodayUpcomingPast() {
        // 15:30 in Delhi on 25 Nov.
        let now = parseInstant("2026-11-25T10:00:00Z")!
        let morning = sampleFlight(id: "morning", schedDep: "2026-11-25T01:00:00Z", actArr: "2026-11-25T03:30:00Z", status: .landed)
        let older = sampleFlight(id: "older", schedDep: "2026-11-20T01:00:00Z", actArr: "2026-11-20T03:00:00Z", status: .landed)
        let today = sampleFlight(id: "today", schedDep: "2026-11-25T13:20:00Z")
        let air = sampleFlight(id: "air", schedDep: "2026-11-24T17:00:00Z", status: .enRoute)
        let tomorrow = sampleFlight(id: "tomorrow", schedDep: "2026-11-26T05:00:00Z")
        // Left at 23:30 Delhi time yesterday, landed 90 min ago: not past yet, so Today (not Upcoming).
        let lateLanding = sampleFlight(id: "lateLanding", schedDep: "2026-11-24T18:00:00Z", actArr: "2026-11-25T08:30:00Z", status: .landed)
        let sections = flightSections([older, tomorrow, morning, air, today, lateLanding].map {
            TrackedFlightDetails(tracking: sampleTracking(id: "t-\($0.id)", flightId: $0.id), flight: $0)
        }, now: now)
        let current = [sections.next?.card].compactMap { $0 } + sections.upcoming
        XCTAssertEqual(Set(current.filter(\.isToday).map(\.flightId)), ["today", "air", "lateLanding"])
        XCTAssertEqual(current.filter { !$0.isToday }.map(\.flightId), ["tomorrow"])
        XCTAssertEqual(sections.past.map(\.flightId), ["morning", "older"], "landed this morning is past, most recent first")
    }

    func testPastAndUpcoming() {
        let soon = sampleFlight(estDep: "2026-11-25T13:20:00Z", schedDep: "2026-11-25T13:20:00Z")
        let landed = sampleFlight(id: "landed", actArr: "2026-11-20T12:00:00Z", status: .landed)
        var booked = sampleTracking(id: "t2", flightId: landed.id)
        booked.pnr = "ABC123"
        let sections = flightSections([
            TrackedFlightDetails(tracking: sampleTracking(flightId: soon.id), flight: soon),
            TrackedFlightDetails(tracking: booked, flight: landed),
        ], now: parseInstant("2026-11-22T10:00:00Z")!)
        XCTAssertEqual(sections.upcoming.map(\.flightId), [], "the hero is not repeated in the list")
        XCTAssertEqual(sections.past.map(\.flightId), [landed.id])
        XCTAssertEqual(sections.next?.card.flightId, soon.id)
        XCTAssertEqual(sections.past.first?.pnr, "ABC123", "the card carries the tracking's PNR")
        XCTAssertNil(sections.next?.card.pnr)
    }

    func testSearchResponseDecodesProInsight() throws {
        let data = try Data(contentsOf: Bundle.module.url(forResource: "search_response", withExtension: "json", subdirectory: "Fixtures")!)
        let flights = flights(fromSearch: data)
        XCTAssertEqual(flights.count, 2)
        XCTAssertEqual(flights[0].designator, "6E 2341")
        XCTAssertEqual(flights[0].depAirport?.tz, "Asia/Kolkata")
        XCTAssertTrue(flights[0].hasProInsight)
        XCTAssertEqual(flights[0].prediction?.lateMin, 45)
        XCTAssertEqual(flights[0].prediction?.inbound?.flight, "6E 2032")
        let detail = flights[0].detail(tracking: nil, isPro: false, now: parseInstant("2026-11-22T10:00:00Z")!)
        XCTAssertEqual(detail.proInsight, .teaser)
        let pro = flights[0].detail(tracking: nil, isPro: true, now: parseInstant("2026-11-22T10:00:00Z")!)
        if case .details(_, _, _, _, let late, _, _) = pro.proInsight {
            XCTAssertEqual(late, 45)
        } else {
            XCTFail("\(pro.proInsight)")
        }
    }
}

@MainActor
final class ViewModelTests: XCTestCase {
    func testAddFlightDoesNotSearchInvalidInput() async {
        let repo = FakeFlights()
        let model = makeAdd(repo)
        await model.search()
        XCTAssertEqual(model.state.flightError, .required)
        XCTAssertTrue(repo.searches.isEmpty)
    }

    func testAddFlightSearchAndTrack() async {
        let repo = FakeFlights()
        let flight = sampleFlight()
        repo.searchResult = .found([flight])
        repo.trackResult = .tracked(sampleTracking(flightId: flight.id))
        let model = makeAdd(repo)
        model.setFlightInput("6e-2341")
        await model.search()
        if case .results(let query, let legs) = model.state.search {
            XCTAssertEqual(query.flight, "6E 2341")
            XCTAssertEqual(legs.count, 1)
        } else {
            XCTFail("\(model.state.search)")
        }
        await model.track(flightId: flight.id)
        XCTAssertEqual(model.state.finishedFlightId, flight.id)
        XCTAssertEqual(repo.trackCalls.count, 1)
        XCTAssertEqual(repo.detailWrites, [], "nothing typed: no details to patch")
    }

    func testReAddingAnArchivedFlightSavesTheTypedPnr() async {
        let repo = FakeFlights()
        let flight = sampleFlight()
        repo.searchResult = .found([flight])
        // The revived row comes back without the typed details.
        repo.trackResult = .tracked(sampleTracking(flightId: flight.id))
        let model = makeAdd(repo)
        model.setFlightInput("6E 2341")
        model.setPnr("ABC123")
        await model.search()
        await model.track(flightId: flight.id)
        XCTAssertEqual(repo.detailWrites.map(\.pnr), ["ABC123"])
        XCTAssertEqual(model.state.finishedFlightId, flight.id)
    }

    func testAddFlightRateLimitAndNotFound() async {
        let repo = FakeFlights()
        repo.searchResult = .rateLimited
        let model = makeAdd(repo)
        model.setFlightInput("6E 2341")
        await model.search()
        XCTAssertEqual(model.state.search, .rateLimited)
        repo.searchResult = .notFound
        model.setFlightInput("6E 9999")
        await model.search()
        if case .notFound = model.state.search {} else { XCTFail("\(model.state.search)") }
    }

    func testAddFlightLimit() async {
        let repo = FakeFlights()
        repo.trackResult = .trackingLimitReached(TrackingLimitHint.freeLimit)
        let model = makeAdd(repo)
        model.setFlightInput("6E 2341")
        await model.track(flightId: "f1")
        // Pro tiers: the free plan's limit (5) is an upsell to Pro.
        XCTAssertEqual(model.state.trackNotice?.problem, .limitReached(limit: 5, proLimit: 300))
        XCTAssertTrue(model.state.trackNotice?.problem.offersPro == true)
    }

    func testAddFlightLimitHintAndProfile() async {
        let repo = FakeFlights()
        let model = makeAdd(repo)
        model.setFlightInput("6E 2341")
        let free = UserProfile(id: "u", displayName: nil, plan: .free, proUntil: nil)
        let lifetime = UserProfile(id: "u", displayName: nil, plan: .pro, proUntil: nil)

        // The Pro anti-abuse cap: archive only, never an upsell (also for a family member whose own plan is free).
        repo.trackResult = .trackingLimitReached(TrackingLimitHint.abuseCap)
        model.noteProfile(free)
        await model.track(flightId: "f1")
        XCTAssertEqual(model.state.trackNotice?.problem, .limitReached(limit: 300, proLimit: nil))
        XCTAssertFalse(model.state.trackNotice?.problem.offersPro == true)

        // No hint (an old server): the profile decides.
        repo.trackResult = .trackingLimitReached(nil)
        await model.track(flightId: "f1")
        XCTAssertEqual(model.state.trackNotice?.problem, .limitReached(limit: 5, proLimit: 300))
        model.noteProfile(lifetime)
        await model.track(flightId: "f1")
        XCTAssertEqual(model.state.trackNotice?.problem, .limitReached(limit: 300, proLimit: nil))

        // A stale Pro profile against the server's free_limit: the profile wins only for Pro (archive wording).
        repo.trackResult = .trackingLimitReached(TrackingLimitHint.freeLimit)
        await model.track(flightId: "f1")
        XCTAssertEqual(model.state.trackNotice?.problem, .limitReached(limit: 300, proLimit: nil))
        // An expired trip pass is the free plan again.
        model.noteProfile(UserProfile(id: "u", displayName: nil, plan: .pro, proUntil: parseInstant("2026-11-01T00:00:00Z")))
        await model.track(flightId: "f1")
        XCTAssertEqual(model.state.trackNotice?.problem, .limitReached(limit: 5, proLimit: 300))
    }

    func testPrefillSearches() async {
        let repo = FakeFlights()
        repo.searchResult = .found([sampleFlight()])
        let alerts = MemoryAlerts()
        let model = AddFlightModel(
            prefill: AddFlightPrefill(flight: "6E 2341", date: "2026-11-25", pnr: "ab-c123", source: .pdf),
            flights: repo, clock: ManualClock(parseInstant("2026-11-22T10:00:00Z")!), homeTimeZone: "Asia/Kolkata",
            backendConfigured: true, googleConfigured: true, isAnonymous: true, defaultAlerts: alerts
        )
        XCTAssertEqual(model.state.prefillNotice, .checkDetails)
        XCTAssertEqual(model.state.pnrInput, "ABC123")
        await model.start()
        if case .results = model.state.search {} else { XCTFail("\(model.state.search)") }
        XCTAssertEqual(repo.searches.first?.0, "6E 2341")
    }

    func testFlightsListAndArchive() async {
        let repo = FakeFlights()
        let flight = sampleFlight()
        repo.tracked = [TrackedFlightDetails(tracking: sampleTracking(flightId: flight.id), flight: flight)]
        let model = FlightsModel(flights: repo, clock: ManualClock(parseInstant("2026-11-22T10:00:00Z")!))
        await model.reload(session: .signedIn(userId: "u", isAnonymous: true, email: nil))
        XCTAssertEqual(model.state.upcoming.count, 0, "the one flight is the hero, not repeated in the list")
        XCTAssertFalse(model.state.isEmpty)
        XCTAssertEqual(model.state.next?.countdown, model.state.next?.card.countdown)
        await model.archive(flightId: flight.id, session: .signedIn(userId: "u", isAnonymous: true, email: nil))
        XCTAssertEqual(model.state.message, .archived(flight.id))
    }

    func testSettingsAnonymousAndPushNotConfigured() async {
        let auth = FakeAuth()
        let model = SettingsModel(
            auth: auth, profiles: FakeProfiles(), settings: MemorySettings(), alerts: MemoryAlerts(),
            health: FakeHealth(), push: FakePush(), clock: ManualClock(parseInstant("2026-11-22T10:00:00Z")!),
            googleConfigured: false, versionName: "0.1.0"
        )
        await model.load()
        XCTAssertEqual(model.state.account, .anonymous(userId: "user-1"))
        XCTAssertEqual(model.state.push, .notConfigured)
        XCTAssertFalse(model.state.cloudConsent)
        await model.setCloudConsent(true)
        XCTAssertTrue(model.state.cloudConsent)
        let inbound = model.state.alerts.first { $0.group == .inboundAircraft }
        XCTAssertEqual(inbound?.locked, true)
    }

    func testGuestsCannotSignOut() async {
        let auth = FakeAuth()
        let push = FakePush()
        let model = SettingsModel(
            auth: auth, profiles: FakeProfiles(), settings: MemorySettings(), alerts: MemoryAlerts(),
            health: FakeHealth(), push: push, clock: SystemClock(), googleConfigured: true, versionName: "0.1.0"
        )
        await model.load()
        await model.signOut()
        XCTAssertEqual(push.beforeSignOutCalls, 0)
        XCTAssertEqual(auth.signOutCalls, 0)
    }

    func testOnlySignOutTakesThePhoneOffTheAccount() async {
        let auth = FakeAuth()
        auth.current = .signedIn(userId: "user-1", isAnonymous: false, email: "a@example.com")
        auth.providers = [.google]
        let push = FakePush()
        let pending = MemoryPendingMerges()
        pending.saved = PendingMerge(ticket: String(repeating: "a", count: 43), expiresAt: Date().addingTimeInterval(3600), flights: 1, hasData: true)
        let model = SettingsModel(
            auth: auth, profiles: FakeProfiles(), settings: MemorySettings(), alerts: MemoryAlerts(),
            health: FakeHealth(), push: push, clock: SystemClock(), googleConfigured: true, versionName: "0.1.0",
            pendingMerges: pending
        )
        await model.load()
        XCTAssertEqual(model.state.account, .google(email: "a@example.com"))
        XCTAssertEqual(push.beforeSignOutCalls, 0)
        await model.signOut()
        XCTAssertEqual(push.beforeSignOutCalls, 1)
        XCTAssertEqual(auth.signOutCalls, 1)
        XCTAssertNil(pending.saved, "sign-out forgets the merge ticket")
        XCTAssertEqual(model.state.message, .signedOut)
    }

    func testFailedSignOutThatKeptTheAccountKeepsTheMergeTicket() async {
        let auth = FakeAuth()
        auth.current = .signedIn(userId: "user-1", isAnonymous: false, email: "a@example.com")
        auth.providers = [.google]
        auth.signOutResult = .failed("server")
        auth.sessionAfterSignOut = nil
        let pending = MemoryPendingMerges()
        let ticket = PendingMerge(ticket: String(repeating: "a", count: 43), expiresAt: Date().addingTimeInterval(3600), flights: 2, hasData: true)
        pending.saved = ticket
        let model = SettingsModel(
            auth: auth, profiles: FakeProfiles(), settings: MemorySettings(), alerts: MemoryAlerts(),
            health: FakeHealth(), push: FakePush(), clock: SystemClock(), googleConfigured: true, versionName: "0.1.0",
            pendingMerges: pending
        )
        await model.load()
        await model.signOut()
        XCTAssertEqual(auth.signOutCalls, 1)
        XCTAssertEqual(pending.saved, ticket, "still on the account: the guest's flights can still be brought over")
        XCTAssertEqual(model.state.message, .failed)
    }

    func testSignOutThatLeftTheAccountForgetsTheTicketEvenWhenTheGuestCouldNotStart() async {
        let auth = FakeAuth()
        auth.current = .signedIn(userId: "user-1", isAnonymous: false, email: "a@example.com")
        auth.providers = [.apple]
        auth.signOutResult = .offline
        let pending = MemoryPendingMerges()
        pending.saved = PendingMerge(ticket: String(repeating: "a", count: 43), expiresAt: Date().addingTimeInterval(3600), flights: 2, hasData: true)
        let model = SettingsModel(
            auth: auth, profiles: FakeProfiles(), settings: MemorySettings(), alerts: MemoryAlerts(),
            health: FakeHealth(), push: FakePush(), clock: SystemClock(), googleConfigured: true, versionName: "0.1.0",
            pendingMerges: pending
        )
        // The SDK drops the local session before it tells the server: the phone is off the account even offline.
        auth.sessionAfterSignOut = .signedOut
        await model.load()
        await model.signOut()
        XCTAssertNil(pending.saved)
    }

    func testAppleAccountLineAndAnonymousWithProviderIsLinked() async {
        let auth = FakeAuth()
        auth.current = .signedIn(userId: "user-1", isAnonymous: true, email: nil)
        auth.providers = [.apple]
        let model = SettingsModel(
            auth: auth, profiles: FakeProfiles(), settings: MemorySettings(), alerts: MemoryAlerts(),
            health: FakeHealth(), push: FakePush(), clock: SystemClock(), googleConfigured: false, versionName: "0.1.0"
        )
        await model.load()
        XCTAssertEqual(model.state.account, .apple(email: nil))
        XCTAssertTrue(signOutAllowed(model.state.account))
    }

    func testImportChoosesAmongFlightsAndSkipsCloudWhenLocalSucceeds() async {
        let cloud = FakeCloud()
        let model = ImportTicketModel(
            shared: SharedContentHolder(), extractor: FakeExtractor(text: "6E 2341\nAI 101\n25 Nov 2026"),
            cloud: cloud, settings: MemorySettings(), today: LocalDate(year: 2026, month: 11, day: 22)
        )
        await model.start()
        await model.picked(uris: ["file://ticket.pdf"], mimeType: "application/pdf")
        XCTAssertEqual(model.state.phase, .choose)
        XCTAssertEqual(model.state.flights.count, 2)
        XCTAssertEqual(cloud.calls, 0)
        model.select(1)
        model.continueWithSelection()
        XCTAssertEqual(model.state.parsed?.source, "pdf")
    }

    func testCloudRunsOnlyWithConsentWhenNothingWasRead() async {
        let settings = MemorySettings()
        await settings.setCloudTicketParsingConsent(true)
        let cloud = FakeCloud()
        cloud.result = .parsed(ParsedTicket(flights: [ParsedFlight(flight: parseFlightNumber("6E 1")!, date: nil, fromIata: nil, toIata: nil)], pnr: nil))
        let model = ImportTicketModel(
            shared: SharedContentHolder(), extractor: FakeExtractor(text: "no flight here"),
            cloud: cloud, settings: settings, today: LocalDate(year: 2026, month: 11, day: 22)
        )
        await model.start()
        await model.picked(uris: ["file://shot.png"], mimeType: "image/png")
        XCTAssertEqual(cloud.calls, 1)
        XCTAssertEqual(model.state.flights.first?.flight.display, "6E 1")
    }
}

// MARK: - fakes

@MainActor
final class FakeFlights: FlightRepository {
    var tracked: [TrackedFlightDetails] = []
    var cached: [String: Flight] = [:]
    var searchResult: SearchResult = .notFound
    var trackResult: TrackResult = .failed(nil)
    var actionResult: ActionResult = .success
    var searches: [(String, LocalDate)] = []
    var trackCalls: [String] = []
    var beforeTrackResponse: (() async -> Void)?

    func trackedFlights() async -> [TrackedFlightDetails] { tracked.filter { !$0.tracking.isArchived } }
    func trackedFlight(flightId: String) async -> TrackedFlightDetails? { tracked.first { $0.flight.id == flightId } }
    func flight(id: String) async -> Flight? { cached[id] }
    func search(flightText: String, date: LocalDate) async -> SearchResult {
        searches.append((flightText, date))
        return searchResult
    }
    func track(flightId: String, extras: TrackExtras) async -> TrackResult {
        trackCalls.append(flightId)
        await beforeTrackResponse?()
        return trackResult
    }
    func untrack(flightId: String) async -> ActionResult { actionResult }
    func archive(flightId: String, archived: Bool) async -> ActionResult { actionResult }
    func updateNotifyPrefs(flightId: String, prefs: [AlertType: Bool]) async -> ActionResult { actionResult }
    var detailWrites: [TrackExtras] = []
    func updateTrackingDetails(flightId: String, extras: TrackExtras) async -> ActionResult {
        detailWrites.append(extras)
        return actionResult
    }
    func refresh() async -> ActionResult { actionResult }
    func applyServerSync(flightId: String, compactFlightJSON: String?) async -> ActionResult { actionResult }
}

@MainActor
final class FakeAuth: AuthRepository {
    var current: SessionState = .signedIn(userId: "user-1", isAnonymous: true, email: nil)
    var providers: Set<LinkProvider> = []
    var linkResult: AuthResult = .success
    var signInResult: AuthResult = .success
    var linked: [ProviderCredential] = []
    var signedIn: [ProviderCredential] = []
    var signOutCalls = 0
    var signOutResult: AuthResult = .success
    /// The session after `signOut()` (nil: unchanged). Like LiveAuthRepository, the phone ends on a new guest.
    var sessionAfterSignOut: SessionState? = .signedIn(userId: "guest-after-sign-out", isAnonymous: true, email: nil)
    /// What `ensureSignedIn()` answers, and the session after it (nil: unchanged). Like LiveAuthRepository, it refreshes
    /// a stored session whose access token expired (`session()` reads that as signed out).
    var ensureSignedInResult: AuthResult = .success
    var sessionAfterRefresh: SessionState?
    var ensureSignedInCalls = 0
    func session() async -> SessionState { current }
    func ensureSignedIn() async -> AuthResult {
        ensureSignedInCalls += 1
        if let next = sessionAfterRefresh { current = next }
        return ensureSignedInResult
    }
    func link(_ credential: ProviderCredential) async -> AuthResult {
        linked.append(credential)
        return linkResult
    }
    func signIn(_ credential: ProviderCredential) async -> AuthResult {
        signedIn.append(credential)
        return signInResult
    }
    func linkedProviders() async -> Set<LinkProvider> { providers }
    func signOut() async -> AuthResult {
        signOutCalls += 1
        if let next = sessionAfterSignOut {
            current = next
            providers = []
        }
        return signOutResult
    }
}

@MainActor
final class FakeProfiles: ProfileRepository {
    var current: UserProfile? = UserProfile(id: "user-1", displayName: nil, plan: .free, proUntil: nil)
    func profile() async -> UserProfile? { current }
    func refresh() async -> ActionResult { .success }
}

@MainActor
final class MemorySettings: SettingsStore {
    var consent = false
    var asked = false
    var tourSeen = false
    func cloudTicketParsingConsent() async -> Bool { consent }
    func setCloudTicketParsingConsent(_ granted: Bool) async { consent = granted }
    func notificationPermissionAsked() async -> Bool { asked }
    func setNotificationPermissionAsked(_ asked: Bool) async { self.asked = asked }
    func firstRunTourSeen() async -> Bool { tourSeen }
    func setFirstRunTourSeen(_ seen: Bool) async { tourSeen = seen }
}

@MainActor
final class MemoryAlerts: DefaultAlertPreferences {
    var mutedTypes: Set<AlertType> = []
    func muted() async -> Set<AlertType> { mutedTypes }
    func setMuted(_ types: Set<AlertType>, muted: Bool) async {
        if muted { mutedTypes.formUnion(types) } else { mutedTypes.subtract(types) }
    }
}

@MainActor
final class FakeHealth: NotificationHealthSource {
    func read() async -> NotificationHealth { .unknown }
}

@MainActor
final class FakePush: PushControlling {
    var beforeSignOutCalls = 0
    func availability() async -> PushAvailability { .notConfigured }
    func beforeSignOut() async { beforeSignOutCalls += 1 }
}

@MainActor
final class FakeExtractor: TicketTextExtracting {
    var text: String
    init(text: String) { self.text = text }
    func extract(_ request: ExtractRequest) async throws -> ExtractedTicket {
        ExtractedTicket(text: text, source: trackSource(for: [mediaKind(mime: request.mimeType, name: request.uris.first)]), truncated: false)
    }
}

@MainActor
final class FakeCloud: CloudTicketParsing {
    var calls = 0
    var result: CloudParseResult = .failed
    func parse(text: String) async -> CloudParseResult {
        calls += 1
        return result
    }
}

@MainActor
private func makeAdd(_ repo: FakeFlights) -> AddFlightModel {
    AddFlightModel(
        flights: repo, clock: ManualClock(parseInstant("2026-11-22T10:00:00Z")!), homeTimeZone: "Asia/Kolkata",
        backendConfigured: true, googleConfigured: false, isAnonymous: true, defaultAlerts: MemoryAlerts()
    )
}

private func sampleFlight(
    id: String = "f1",
    estDep: String? = nil,
    schedDep: String? = "2026-11-25T13:20:00Z",
    actArr: String? = nil,
    status: FlightStatus = .scheduled
) -> Flight {
    Flight(
        id: id, carrierIata: "6E", flightNumber: "2341", flightDate: LocalDate.parse("2026-11-25")!,
        depIata: "DEL", arrIata: "BOM", airlineName: "IndiGo", status: status,
        schedDep: parseInstant(schedDep), estDep: parseInstant(estDep), actArr: parseInstant(actArr),
        depAirport: Airport(iata: "DEL", name: "Indira Gandhi International Airport", city: "New Delhi", tz: "Asia/Kolkata", lat: 28.56, lon: 77.10),
        arrAirport: Airport(iata: "BOM", name: "Chhatrapati Shivaji International Airport", city: "Mumbai", tz: "Asia/Kolkata", lat: 19.09, lon: 72.87)
    )
}

private func sampleTracking(id: String = "t1", flightId: String) -> TrackedFlight {
    TrackedFlight(id: id, userId: "user-1", flightId: flightId, source: .manual)
}

@MainActor
final class ManualTourTests: XCTestCase {
    private func manual(_ repo: FakeFlights) -> AddFlightModel {
        AddFlightModel(flights: repo, clock: ManualClock(parseInstant("2026-11-22T10:00:00Z")!),
                       homeTimeZone: "Asia/Kolkata", backendConfigured: true, googleConfigured: false,
                       isAnonymous: false, defaultAlerts: MemoryAlerts())
    }

    func testManualStartAndOfflineSearchRequireExplicitRetry() async {
        let repo = FakeFlights()
        let model = manual(repo)
        await model.start()
        let prefill = AddFlightPrefill()
        XCTAssertTrue(prefill.isEmpty)
        XCTAssertNil(prefill.seat)
        XCTAssertNil(prefill.source)
        XCTAssertFalse(prefill.isRoute)
        XCTAssertEqual(model.state.date, LocalDate.parse("2026-11-22"))
        XCTAssertFalse(prefill.past)
        XCTAssertTrue(model.state.flightInput.isEmpty)
        XCTAssertTrue(repo.searches.isEmpty && repo.trackCalls.isEmpty)
        model.setFlightInput("6E 2341")
        repo.searchResult = .offline
        await model.search()
        XCTAssertEqual(model.state.flightInput, "6E 2341")
        XCTAssertEqual(repo.searches.count, 1)
        repo.searchResult = .found([sampleFlight()])
        await model.search()
        XCTAssertEqual(repo.searches.count, 2)
        XCTAssertTrue(repo.trackCalls.isEmpty)
    }

    func testDelayedDoubleTrackSavesOnlyChosenLeg() async {
        let repo = FakeFlights()
        let model = manual(repo)
        repo.searchResult = .found([sampleFlight(id: "one"), sampleFlight(id: "two")])
        model.setFlightInput("6E 2341")
        await model.search()
        repo.trackResult = .tracked(sampleTracking(flightId: "two"))
        var waiter: CheckedContinuation<Void, Never>?
        repo.beforeTrackResponse = {
            if repo.trackCalls.count == 1 { await withCheckedContinuation { waiter = $0 } }
        }
        var finished = [String]()
        model.onChange = { if let id = $0.finishedFlightId { finished.append(id) } }
        let first = Task { await model.track(flightId: "two") }
        for _ in 0..<1000 where waiter == nil { await Task.yield() }
        guard let waiter else { return XCTFail("First write never started") }
        XCTAssertTrue(model.state.isTracking)
        await model.track(flightId: "two")
        waiter.resume()
        await first.value
        repo.beforeTrackResponse = nil
        XCTAssertEqual(repo.trackCalls, ["two"])
        XCTAssertEqual(finished, ["two"])
        XCTAssertTrue(repo.detailWrites.isEmpty)
    }

    func testOfflineTrackThenExistingRow() async {
        let repo = FakeFlights()
        let model = manual(repo)
        repo.searchResult = .found([sampleFlight()])
        model.setFlightInput("6E 2341")
        await model.search()
        var rows = Set<String>()
        var finished = [String]()
        model.onChange = { if let id = $0.finishedFlightId { finished.append(id) } }
        repo.beforeTrackResponse = {
            let inserted = rows.insert("f1").inserted
            repo.trackResult = inserted ? .offline : .alreadyTracked(sampleTracking(flightId: "f1"))
        }
        await model.track(flightId: "f1")
        XCTAssertNil(model.state.finishedFlightId)
        XCTAssertEqual(repo.trackCalls.count, 1)
        await model.track(flightId: "f1")
        XCTAssertEqual(repo.trackCalls, ["f1", "f1"])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(finished, ["f1"])
        XCTAssertTrue(repo.detailWrites.isEmpty)
        repo.beforeTrackResponse = nil
    }
}

@MainActor
final class HistoryShortcutTests: XCTestCase {
    let now = parseInstant("2027-01-05T12:00:00Z")!
    let account = SessionState.signedIn(userId: "user-1", isAnonymous: false, email: nil)

    private func row(_ id: String = "f", _ status: FlightStatus = .arrived, _ age: Double? = 7200) -> TrackedFlightDetails {
        var f = sampleFlight(id: id, status: status)
        f.actArr = age.map { now.addingTimeInterval(-$0) }
        return TrackedFlightDetails(tracking: sampleTracking(id: "t-" + id, flightId:id), flight:f)
    }

    private func state(_ rows: [TrackedFlightDetails]) -> FlightsState {
        let sections = flightSections(rows, now:now)
        return FlightsState(isLoading:false, next:sections.next, upcoming:sections.upcoming, past:sections.past)
    }

    private func offer(_ rows:[TrackedFlightDetails], _ screen: FlightsState? = nil) -> HistoryShortcut? {
        var ledger = FlightReconciliation()
        let ticket = ledger.begin(owner: "user-1")
        _ = ledger.accept(ticket, owner: "user-1", rows: rows.map(\.tracking), total: rows.count, details: Set(rows.map { $0.flight.id }))
        return HistoryShortcut(proof:ledger.proof, session:account, verifiedOwner:"user-1", state:screen ?? state(rows), rows:rows, now:now)
    }

    func testActualArrivalThresholdAndStatus() {
        for age in [-1.0,0,7199,7199.99,7200,7201,86400] {
            for status in [FlightStatus.landed,.arrived] {
                XCTAssertEqual(offer([row("f",status,age)]) != nil,age >= 7200)
            }
        }
        for status in [FlightStatus.cancelled,.diverted,.unknown,.scheduled,.enRoute] {
            XCTAssertNil(offer([row("f",status)]))
        }
        var estimate = row("f",.arrived,nil)
        estimate.flight.estArr = now.addingTimeInterval(-86400)
        XCTAssertNil(offer([estimate]))
        XCTAssertNotNil(offer([row(),row("c",.cancelled,nil)]))
        XCTAssertNil(offer([]))
    }

    func testLoadingArrivalAndUpcomingSuppress() {
        let rows = [row()]
        var screen = state(rows)
        screen.isLoading = true
        XCTAssertNil(offer(rows,screen))
        screen.isLoading = false
        screen.isRefreshing = true
        XCTAssertNil(offer(rows,screen))
        screen.isRefreshing = false
        screen.message = .offline
        XCTAssertNil(offer(rows,screen))
        screen.message = .refreshFailed
        XCTAssertNil(offer(rows,screen))
        var active = row()
        active.flight.arrOnblockAt = now.addingTimeInterval(-60)
        XCTAssertNil(offer([active]))
        var next = row("next",.scheduled,nil)
        next.flight.schedDep = now.addingTimeInterval(86400)
        XCTAssertNil(offer([row(),next]))
        XCTAssertNil(offer([row(),row("fresh",.landed,100)]))
    }

    func testStaleOwnerAndIncompleteRows() {
        let rows = [row()]
        let screen = state(rows)
        let proof = offer(rows)?.proof
        XCTAssertNotNil(proof)
        for session in [SessionState.signedOut,.loading,.signedIn(userId:"user-1",isAnonymous:true,email:nil),
                        .signedIn(userId:"new",isAnonymous:false,email:nil)] {
            XCTAssertNil(HistoryShortcut(proof:proof,session:session,verifiedOwner:"user-1",state:screen,rows:rows,now:now))
        }
        for owner in [nil,"new"] as [String?] {
            XCTAssertNil(HistoryShortcut(proof:proof,session:account,verifiedOwner:owner,state:screen,rows:rows,now:now))
        }
        var wrong = row()
        wrong.tracking.userId = "new"
        XCTAssertNil(offer([wrong]))
        var archived = row()
        archived.tracking.archivedAt = now
        XCTAssertNil(offer([archived],screen))
        XCTAssertNil(offer([row("different")],screen))
        XCTAssertNil(offer([row(),row()]))
    }

    func testSwitchHidesOldRowsAndInvalidatesFormCallbacks() async throws {
        let offer = try XCTUnwrap(offer([row()]))
        let search = HistorySearchContext(offer: offer, generation: 1)
        let switched = SessionState.signedIn(userId:"new",isAnonymous:false,email:nil)
        XCTAssertTrue(search.matches(session:account,verifiedOwner:"user-1",generation:1))
        XCTAssertFalse(search.matches(session:switched,verifiedOwner:"new",generation:1))
        XCTAssertFalse(search.matches(session:account,verifiedOwner:"new",generation:1))
        XCTAssertFalse(search.matches(session:account,verifiedOwner:"user-1",generation:2))
        XCTAssertFalse(search.matches(session:.signedOut,verifiedOwner:nil,generation:1))
        let repo = FakeFlights()
        repo.tracked = [row()]
        let home = FlightsModel(flights:repo,clock:ManualClock(now))
        await home.reload(session:account)
        XCTAssertEqual(home.state.past.count,1)
        await home.reload(session:switched)
        XCTAssertTrue(home.state.isEmpty)
        XCTAssertEqual(repo.tracked.count,1)
        XCTAssertTrue(repo.trackCalls.isEmpty)
    }

    func testDraftBlocksBlankSearch() throws {
        let action = try XCTUnwrap(offer([row()]))
        XCTAssertFalse(action.available(owner: "user-1", suggestions: false, atRoot: true, hasDraft: true))
    }

    func testDoubleTapAndAccountSwitch() async throws {
        let action = try XCTUnwrap(offer([row()]))
        XCTAssertFalse(action.available(owner:"user-1",suggestions:true,atRoot:true))
        XCTAssertFalse(action.available(owner:"new",suggestions:false,atRoot:true))
        XCTAssertFalse(action.available(owner:nil,suggestions:false,atRoot:true))
        var atRoot = true
        var openings = 0
        for _ in 1...2 where action.available(owner:"user-1",suggestions:false,atRoot:atRoot) {
            openings += 1
            atRoot = false
        }
        XCTAssertEqual(openings,1)
        let repo = FakeFlights()
        repo.tracked = [row()]
        let model = AddFlightModel(prefill:AddFlightPrefill(),flights:repo,clock:ManualClock(now),
            homeTimeZone:"Asia/Kolkata",backendConfigured:true,googleConfigured:false,isAnonymous:false,
            defaultAlerts:MemoryAlerts())
        await model.start()
        XCTAssertTrue(model.state.flightInput.isEmpty)
        XCTAssertTrue(repo.searches.isEmpty && repo.trackCalls.isEmpty)
        XCTAssertEqual(repo.tracked.count,1)
    }
}

extension HistoryShortcutTests {
    func testOlderRequestCannotReinstatePastOnlyProof() throws {
        var ledger = FlightReconciliation()
        let old = ledger.begin(owner:"user-1")
        let current = ledger.begin(owner:"user-1")
        let next = row("upcoming",.scheduled,nil)
        XCTAssertTrue(ledger.accept(current, owner:"user-1",rows:[next.tracking],total:1,details:["upcoming"]))
        XCTAssertFalse(ledger.accept(old,owner:"user-1",rows:[row().tracking],total:1,details:["f"]))
        XCTAssertNil(HistoryShortcut(proof:ledger.proof,session:account,verifiedOwner:"user-1",state:state([row()]),rows:[row()],now:now))
        XCTAssertNotEqual(offer([row()]),offer([row()]))
        ledger.reset()
        XCTAssertNil(ledger.proof)
    }
}

@MainActor final class AlertConsentTests: XCTestCase {
    let now = parseInstant("2026-11-25T12:00:00Z")!
    func fixture(_ gate: FirstSaveAlerts, _ token: UUID?, total: Int = 0, past: Bool = false, wrong: Bool = false) {
        var ledger = FlightReconciliation()
        let attempt = ledger.begin(owner:"user-1")
        let row = sampleTracking(flightId:"f")
        _ = ledger.accept(attempt,owner:"user-1",rows:total == 0 ? [] : [row],total:total,details:["f"])
        let flight = sampleFlight(id:"f",schedDep:past ? "2026-11-24T13:00:00Z" : "2026-11-25T13:00:00Z",status:.scheduled)
        gate.inserted(token: wrong ? UUID() : token,proof:ledger.proof,row:row,flight:flight,now:now)
    }

    func testNoAutomaticOfferOrCall() async {
        for exit in [TourExit.dismissed,.findMyFlights,.addByNumber] {
            for fresh in [false,true] {
                for prior in [false,true] {
                    let gate = FirstSaveAlerts()
                    let token = gate.begin(exit:exit,owner:"user-1",newAccount:fresh,priorChoice:prior)
                    XCTAssertEqual(token != nil,exit == .addByNumber && fresh && !prior)
                    XCTAssertNil(gate.receipt) // Search, failures, duplicate and restore never emit an insert.
                    XCTAssertNil(gate.begin(exit:.addByNumber,owner:"user-1",newAccount:true,priorChoice:false))
                }
            }
        }
        for mode in 0...3 {
            let gate = FirstSaveAlerts()
            let token = gate.begin(exit:.addByNumber,owner:"user-1",newAccount:true,priorChoice:false)
            if mode == 3 { gate.invalidate() }
            fixture(gate,token,total:mode == 0 ? 1:0,past:mode == 1,wrong:mode == 2)
            XCTAssertNil(gate.receipt)
        }
    }

    func testEnableIsExplicitOnceAndRevalidated() async throws {
        for mode in ["enable","later","wrong detail","prior","denied","background","switch","pickup","competing sheet","relaunch"] {
            let gate = FirstSaveAlerts()
            let token = gate.begin(exit:.addByNumber,owner:"user-1",newAccount:true,priorChoice:false)
            XCTAssertNil(gate.receipt) // offline, then a successful retry
            fixture(gate,token)
            let item = try XCTUnwrap(gate.receipt)
            var events:[String] = []
            let shown = gate.show(item,stable:mode != "wrong detail",undecided:mode != "denied",priorChoice:mode == "prior")
            XCTAssertEqual(shown,!["wrong detail","denied","prior"].contains(mode))
            XCTAssertFalse(gate.show(item,stable:true,undecided:false,priorChoice:false))
            if mode == "later" { gate.deferOffer(item) { events.append("later") } }
            if mode == "pickup" { _ = await gate.pickup { true } }
            if mode == "relaunch" { gate.invalidate() }
            for _ in 0...1 {
                await gate.enable(item,valid:{ mode != "competing sheet" },undecided:{
                    if ["background","switch"].contains(mode) { gate.invalidate() }
                    return true
                },persist:{ events.append("attempt") },request:{
                    events.append("call")
                    let nested = await gate.pickup { XCTFail("overlap"); return true }
                    XCTAssertFalse(nested)
                })
            }
            XCTAssertEqual(events,mode == "enable" ? ["attempt","call"] : mode == "later" ? ["later"] : [])
        }
    }
}
