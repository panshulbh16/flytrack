import Foundation
import XCTest
@testable import FlyTrackCore

// Launch core (docs/LAUNCH_CORE_SPEC.md): A paused lookups and the status notice, B account deletion, C the
// forwarding screen's data, D the Air Time leftovers. The same cases as Android's tests where both platforms have them.

private let launchClock = ManualClock(parseInstant("2026-11-22T10:00:00Z")!)

private func launchFixture(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

// MARK: - A. provider budget

final class ProviderBudgetMappingTests: XCTestCase {
    // A.9: `provider_budget` (HTTP 503) is its own result, checked before the generic server-error answer.
    func testSearchErrorCodes() {
        XCTAssertEqual(searchFailureResult(status: 503, code: "provider_budget", message: "Flight lookups are paused for a little while. Please try again later."), .providerBudget)
        XCTAssertEqual(searchFailureResult(status: 503, code: nil, message: nil), .providerError)
        XCTAssertEqual(searchFailureResult(status: 503, code: "provider_error", message: nil), .providerError)
        XCTAssertEqual(searchFailureResult(status: 500, code: nil, message: nil), .providerError)
        XCTAssertEqual(searchFailureResult(status: 429, code: "rate_limited", message: nil), .rateLimited)
        XCTAssertEqual(searchFailureResult(status: 429, code: nil, message: nil), .rateLimited)
        XCTAssertEqual(searchFailureResult(status: 404, code: "not_found", message: nil), .notFound)
        XCTAssertEqual(searchFailureResult(status: 400, code: "bad_input", message: "Bad date"), .badInput(.date))
        XCTAssertEqual(searchFailureResult(status: 400, code: "bad_input", message: "Not a flight number"), .badInput(.flightNumber))
        XCTAssertEqual(searchFailureResult(status: 400, code: "bad_input", message: nil), .badInput(.other))
        // A paused budget is never taken for the user's own daily limit, whatever the status says.
        XCTAssertEqual(searchFailureResult(status: 429, code: "provider_budget", message: nil), .providerBudget)
    }

    func testProviderStateParsing() {
        XCTAssertEqual(parseProviderState(Data(#"{"state":"ok","search":"ok","retry_after_s":null}"#.utf8)), .ok)
        XCTAssertEqual(parseProviderState(Data(#"{"state":"limited","search":"ok","retry_after_s":null}"#.utf8)), .limited)
        XCTAssertEqual(parseProviderState(Data(#"{"state":"paused","search":"unavailable","retry_after_s":1800}"#.utf8)), .paused)
        // Unknown or unreadable: no notice.
        XCTAssertEqual(parseProviderState(Data(#"{"state":"melting"}"#.utf8)), .ok)
        XCTAssertEqual(parseProviderState(Data(#"{"state":2}"#.utf8)), .ok)
        XCTAssertEqual(parseProviderState(Data("null".utf8)), .ok)
        XCTAssertEqual(parseProviderState(Data()), .ok)
    }

    func testStatusIsAskedAtMostEveryTenMinutes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(providerStatusDue(lastCheck: nil, now: now))
        XCTAssertFalse(providerStatusDue(lastCheck: now, now: now))
        XCTAssertFalse(providerStatusDue(lastCheck: now.addingTimeInterval(-599), now: now))
        XCTAssertTrue(providerStatusDue(lastCheck: now.addingTimeInterval(-600), now: now))
        // The clock went backwards: ask again rather than never.
        XCTAssertTrue(providerStatusDue(lastCheck: now.addingTimeInterval(60), now: now))
    }
}

@MainActor
private final class FakeProviderStatus: ProviderStatusSource {
    var answer: ProviderState? = .ok
    var calls = 0

    func providerState() async -> ProviderState? {
        calls += 1
        return answer
    }
}

@MainActor
final class ProviderStatusModelTests: XCTestCase {
    func testChecksOncePerTenMinutesAndIgnoresFailures() async {
        let clock = ManualClock(parseInstant("2026-12-08T10:00:00Z")!)
        let source = FakeProviderStatus()
        source.answer = .limited
        let model = ProviderStatusModel(source: source, clock: clock)
        var seen: [ProviderState] = []
        model.onChange = { seen.append($0) }
        XCTAssertEqual(model.state, .ok)

        await model.checkIfDue()
        XCTAssertEqual(model.state, .limited)
        XCTAssertEqual(source.calls, 1)

        // My flights refreshes again and a detail opens: no second call inside ten minutes.
        source.answer = .paused
        clock.advance(seconds: 300)
        await model.checkIfDue()
        await model.checkIfDue()
        XCTAssertEqual(source.calls, 1)
        XCTAssertEqual(model.state, .limited)

        clock.advance(seconds: 300)
        await model.checkIfDue()
        XCTAssertEqual(source.calls, 2)
        XCTAssertEqual(model.state, .paused)

        // A failure changes nothing, and the failing server is not asked again for ten minutes either.
        source.answer = nil
        clock.advance(seconds: 600)
        await model.checkIfDue()
        XCTAssertEqual(source.calls, 3)
        XCTAssertEqual(model.state, .paused)
        clock.advance(seconds: 60)
        await model.checkIfDue()
        XCTAssertEqual(source.calls, 3)

        source.answer = .ok
        clock.advance(seconds: 600)
        await model.checkIfDue()
        XCTAssertEqual(model.state, .ok)
        XCTAssertEqual(seen, [.limited, .paused, .ok])
    }

    func testResetHidesTheNoticeAndAllowsAFreshCheck() async {
        let source = FakeProviderStatus()
        source.answer = .paused
        let model = ProviderStatusModel(source: source, clock: launchClock)
        await model.checkIfDue()
        XCTAssertEqual(model.state, .paused)
        model.reset()
        XCTAssertEqual(model.state, .ok)
        await model.checkIfDue()
        XCTAssertEqual(source.calls, 2)
        XCTAssertEqual(model.state, .paused)
    }
}

@MainActor
final class ProviderBudgetSearchTests: XCTestCase {
    // A.9: Add flight by number shows the paused state (its own case: never the limit wording, never the paywall).
    func testAddFlightShowsPausedLookups() async {
        let repo = FakeFlights()
        repo.searchResult = .providerBudget
        let model = AddFlightModel(
            prefill: AddFlightPrefill(flight: "6E 2341", date: "2026-11-25", source: .pdf),
            flights: repo, clock: launchClock, homeTimeZone: "Asia/Kolkata",
            backendConfigured: true, googleConfigured: true, isAnonymous: true, defaultAlerts: MemoryAlerts()
        )
        await model.start()
        XCTAssertEqual(repo.searches.count, 1)
        XCTAssertEqual(model.state.search, .providerBudget)
        XCTAssertNotEqual(model.state.search, .rateLimited)
        XCTAssertFalse(model.state.isSearching, "no retry loop: the screen waits for Try again")
        // "Try again" searches once more and can succeed.
        await model.search()
        XCTAssertEqual(repo.searches.count, 2)
        XCTAssertEqual(model.state.search, .providerBudget)
    }

    // A.9: route search maps the same code.
    func testRouteSearchShowsPausedLookups() async {
        let search = FakeP3Search()
        search.routeResult = .providerBudget
        let model = RouteSearchModel(
            prefill: AddFlightPrefill(date: "2026-11-28", source: .calendar, routeFrom: "DEL", routeTo: "BOM"),
            routes: search, flights: RecordingSourceFlights(), clock: ManualClock(parseInstant("2026-11-26T04:00:00Z")!),
            homeTimeZone: "Asia/Kolkata", backendConfigured: true
        )
        await model.start()
        XCTAssertEqual(search.routeQueries.count, 1)
        XCTAssertEqual(model.state.search, .providerBudget)
    }

    // A.9 and S6: a calendar bulk run stops; the rows not checked get the budget status, never the daily-limit one
    // and never the free plan's upsell.
    func testCalendarBulkStopsOnPausedLookups() async {
        let flights = ScriptedFlights()
        flights.searchResults = ["6E 2": .providerBudget]
        flights.defaultSearch = .notFound
        let date = LocalDate(year: 2026, month: 12, day: 12)
        let rows = (1...4).map { CalendarUpcomingRow(id: "r\($0)", flight: "6E \($0)", date: date, fromIata: nil, toIata: nil) }
        let runner = CalendarBulkRunner(flights: flights, logbook: FakeLogbook())
        var statuses: [String: CalendarRowStatus] = [:]
        await runner.trackUpcoming(rows, onStatus: { id, status in statuses[id] = status })
        XCTAssertEqual(flights.searches, ["6E 1", "6E 2"], "nothing is searched after the refusal")
        XCTAssertEqual(statuses, ["r1": .notFound, "r2": .budget, "r3": .budget, "r4": .budget])
        XCTAssertTrue(flights.tracks.isEmpty)

        XCTAssertTrue(CalendarRowStatus.budget.isRetry)
        XCTAssertFalse(CalendarRowStatus.budget.isDone)
        XCTAssertFalse(CalendarRowStatus.budget.needsPick)
        let counts = CalendarFinishCounts(statuses: statuses.values)
        XCTAssertEqual(counts.retry, 3)
        XCTAssertEqual(counts.needsPro, 0, "paused lookups never offer Pro")

        // One row on its own (the banner's Track).
        let single = await runner.resolve(rows[1])
        XCTAssertEqual(single, .budget)
    }
}

// MARK: - B. account deletion

final class DeleteAccountRulesTests: XCTestCase {
    func testConfirmWord() {
        XCTAssertTrue(deleteConfirmMatches("DELETE"))
        XCTAssertTrue(deleteConfirmMatches("delete"))
        XCTAssertTrue(deleteConfirmMatches("  Delete \n"))
        XCTAssertFalse(deleteConfirmMatches(""))
        XCTAssertFalse(deleteConfirmMatches("DELET"))
        XCTAssertFalse(deleteConfirmMatches("DELETE!"))
        XCTAssertFalse(deleteConfirmMatches("DEL ETE"))
        XCTAssertFalse(deleteConfirmMatches("REMOVE"))
        XCTAssertEqual(deleteConfirmWord, "DELETE")
    }

    func testOutcomeMapping() {
        XCTAssertEqual(deleteAccountOutcome(status: 200, errorCode: nil), .deleted)
        XCTAssertEqual(deleteAccountOutcome(status: 204, errorCode: nil), .deleted)
        // What a retry gets once the user no longer exists.
        XCTAssertEqual(deleteAccountOutcome(status: 401, errorCode: "unauthorized"), .deleted)
        // A 401 without the function's own code is not proof of deletion.
        XCTAssertEqual(deleteAccountOutcome(status: 401, errorCode: nil), .failed)
        XCTAssertEqual(deleteAccountOutcome(status: 401, errorCode: "invalid_jwt"), .failed)
        XCTAssertEqual(deleteAccountOutcome(status: nil, errorCode: nil), .offline)
        XCTAssertEqual(deleteAccountOutcome(status: 400, errorCode: "confirm_required"), .failed)
        XCTAssertEqual(deleteAccountOutcome(status: 405, errorCode: "method"), .failed)
        XCTAssertEqual(deleteAccountOutcome(status: 500, errorCode: "delete_failed"), .failed)
        XCTAssertEqual(deleteAccountOutcome(status: 503, errorCode: "not_configured"), .failed)
    }

    func testSubscriptionNotice() {
        func pro(_ source: ProSource, isPro: Bool = true) -> ProState {
            ProState(isPro: isPro, proUntil: nil, source: source, confirmedByServer: true, trialFlightId: nil)
        }
        XCTAssertTrue(showsSubscriptionNotice(pro(.subscription)))
        XCTAssertTrue(showsSubscriptionNotice(pro(.server)), "the app cannot tell where the server's Pro comes from")
        XCTAssertFalse(showsSubscriptionNotice(pro(.tripPass)))
        XCTAssertFalse(showsSubscriptionNotice(pro(.family)))
        XCTAssertFalse(showsSubscriptionNotice(ProState.free))
        XCTAssertFalse(showsSubscriptionNotice(pro(.subscription, isPro: false)))
    }
}

@MainActor
private final class FakeDeletionGateway: AccountDeletionGateway {
    var answer = DeleteAccountAnswer(status: 200)
    var stillValid: Bool? = false
    var calls: [String] = []

    func requestDeletion() async -> DeleteAccountAnswer {
        calls.append("request")
        return answer
    }

    func sessionStillValid() async -> Bool? {
        calls.append("check")
        return stillValid
    }

    func resetLocalData() async { calls.append("reset") }
}

@MainActor
final class AccountDeletionServiceTests: XCTestCase {
    private func run(
        _ answer: DeleteAccountAnswer, stillValid: Bool? = false, session: SessionState? = nil
    ) async -> (DeleteAccountOutcome, [String]) {
        let auth = FakeAuth()
        if let session { auth.current = session }
        let gateway = FakeDeletionGateway()
        gateway.answer = answer
        gateway.stillValid = stillValid
        let outcome = await AccountDeletionService(auth: auth, gateway: gateway).delete()
        return (outcome, gateway.calls)
    }

    func testDeletedResetsThisPhone() async {
        let (outcome, calls) = await run(DeleteAccountAnswer(status: 200))
        XCTAssertEqual(outcome, .deleted)
        XCTAssertEqual(calls, ["request", "reset"])
    }

    func testOfflineAndFailureChangeNothing() async {
        var (outcome, calls) = await run(DeleteAccountAnswer(status: nil))
        XCTAssertEqual(outcome, .offline)
        XCTAssertEqual(calls, ["request"])
        (outcome, calls) = await run(DeleteAccountAnswer(status: 500, errorCode: "delete_failed"))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(calls, ["request"])
        (outcome, calls) = await run(DeleteAccountAnswer(status: 401))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(calls, ["request"], "a 401 without the function's code is not checked further")
    }

    // 401 `unauthorized` counts as deleted only when the server also refuses the stored session.
    func testUnauthorizedIsConfirmedBeforeTheWipe() async {
        let gone = DeleteAccountAnswer(status: 401, errorCode: "unauthorized")
        var (outcome, calls) = await run(gone, stillValid: false)
        XCTAssertEqual(outcome, .deleted)
        XCTAssertEqual(calls, ["request", "check", "reset"])
        (outcome, calls) = await run(gone, stillValid: true)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(calls, ["request", "check"])
        (outcome, calls) = await run(gone, stillValid: nil)
        XCTAssertEqual(outcome, .offline)
        XCTAssertEqual(calls, ["request", "check"])
    }

    // Works for guests and signed-in accounts alike; without a backend or a session nothing is asked.
    func testSessionKinds() async {
        var (outcome, calls) = await run(DeleteAccountAnswer(status: 200), session: .signedIn(userId: "u", isAnonymous: false, email: "sam@example.com"))
        XCTAssertEqual(outcome, .deleted)
        XCTAssertEqual(calls, ["request", "reset"])
        (outcome, calls) = await run(DeleteAccountAnswer(status: 200), session: .notConfigured)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(calls, [])
        (outcome, calls) = await run(DeleteAccountAnswer(status: 200), session: .signedOut)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(calls, [])
    }
}

@MainActor
private final class FakeDeletion: AccountDeleting {
    var outcome: DeleteAccountOutcome = .deleted
    var calls = 0
    var whileRunning: (() -> Void)?

    func delete() async -> DeleteAccountOutcome {
        calls += 1
        whileRunning?()
        return outcome
    }
}

@MainActor
final class DeleteAccountModelTests: XCTestCase {
    private func makeModel(_ deletion: FakeDeletion, pro: ProState = .free, ownsFamily: Bool = false) -> DeleteAccountModel {
        DeleteAccountModel(deletion: deletion, pro: pro) { ownsFamily }
    }

    func testTheButtonNeedsTheWordAndTheDialog() async {
        let deletion = FakeDeletion()
        let model = makeModel(deletion)
        XCTAssertFalse(model.state.canDelete)
        model.deleteTapped()
        XCTAssertFalse(model.state.confirming, "nothing happens before the word is typed")
        model.setConfirmText("delet")
        XCTAssertFalse(model.state.canDelete)
        model.setConfirmText(" delete ")
        XCTAssertTrue(model.state.canDelete)

        model.deleteTapped()
        XCTAssertTrue(model.state.confirming)
        XCTAssertEqual(deletion.calls, 0, "the dialog is the second step")
        model.dialogDismissed()
        XCTAssertFalse(model.state.confirming)
        XCTAssertEqual(deletion.calls, 0)

        // A confirm that arrives without the word (the text changed under the dialog) deletes nothing.
        model.setConfirmText("")
        await model.deleteConfirmed()
        XCTAssertEqual(deletion.calls, 0)

        model.setConfirmText(String(repeating: "x", count: 60))
        XCTAssertEqual(model.state.confirmText.count, DeleteAccountModel.maxConfirmLength)
    }

    func testDeleted() async {
        let deletion = FakeDeletion()
        let model = makeModel(deletion)
        var states: [DeleteAccountState] = []
        model.onChange = { states.append($0) }
        model.setConfirmText("DELETE")
        model.deleteTapped()
        deletion.whileRunning = {
            XCTAssertTrue(model.state.working)
            XCTAssertFalse(model.state.canDelete, "no second request while one runs")
            XCTAssertFalse(model.state.confirming)
            // Typing is ignored while the request runs.
            model.setConfirmText("x")
            XCTAssertEqual(model.state.confirmText, "DELETE")
        }
        await model.deleteConfirmed()
        XCTAssertEqual(deletion.calls, 1)
        XCTAssertTrue(model.state.deleted)
        XCTAssertFalse(model.state.working)
        XCTAssertNil(model.state.problem)
        XCTAssertEqual(model.state.confirmText, "")
        XCTAssertFalse(model.state.canDelete)
        XCTAssertEqual(states.last, model.state)
    }

    func testOffline() async {
        let deletion = FakeDeletion()
        deletion.outcome = .offline
        let model = makeModel(deletion)
        model.setConfirmText("DELETE")
        model.deleteTapped()
        await model.deleteConfirmed()
        XCTAssertEqual(model.state.problem, .offline)
        XCTAssertFalse(model.state.deleted)
        XCTAssertFalse(model.state.working)
        XCTAssertTrue(model.state.canDelete, "nothing changed: the button is enabled again")
        // Typing again clears the message.
        model.setConfirmText("DELETE")
        XCTAssertNil(model.state.problem)
    }

    func testFailedThenRetry() async {
        let deletion = FakeDeletion()
        deletion.outcome = .failed
        let model = makeModel(deletion)
        model.setConfirmText("DELETE")
        model.deleteTapped()
        await model.deleteConfirmed()
        XCTAssertEqual(model.state.problem, .failed)
        XCTAssertTrue(model.state.canDelete)

        deletion.outcome = .deleted
        model.deleteTapped()
        XCTAssertNil(model.state.problem)
        await model.deleteConfirmed()
        XCTAssertEqual(deletion.calls, 2)
        XCTAssertTrue(model.state.deleted)
    }

    func testNotices() async {
        let subscription = ProState(isPro: true, proUntil: nil, source: .subscription, confirmedByServer: true, trialFlightId: nil)
        let model = makeModel(FakeDeletion(), pro: subscription, ownsFamily: true)
        XCTAssertTrue(model.state.showsSubscriptionNotice)
        XCTAssertFalse(model.state.ownsFamily)
        await model.load()
        XCTAssertTrue(model.state.ownsFamily)
        model.setPro(.free)
        XCTAssertFalse(model.state.showsSubscriptionNotice)

        let plain = makeModel(FakeDeletion())
        await plain.load()
        XCTAssertFalse(plain.state.showsSubscriptionNotice)
        XCTAssertFalse(plain.state.ownsFamily)
    }
}

// MARK: - C. forwarding

private let forwardingStatusJSON = #"""
{ "address": "trips+abcdefghjk@in.flightnudge.com",
  "is_pro": true,
  "confirmation": { "id": 12, "provider": "gmail", "code": "123456789",
                    "link": "https://mail-settings.google.com/mail/vf-%5BANGjdJ_example%5D-abc", "account": "as•••@gmail.com",
                    "received_at": "2026-12-05T08:14:02Z", "expires_at": "2026-12-12T08:14:02Z" },
  "imports": [ { "id": 88, "received_at": "2026-12-05T09:00:11Z", "from_domain": "goindigo.in",
                 "status": "added", "flights_added": 2, "reason": null },
               { "id": 87, "received_at": "2026-12-04T09:00:11Z", "from_domain": "example.com",
                 "status": "error", "flights_added": 0, "reason": "search_provider_budget", "future_field": [1, 2] } ],
  "something_new": { "ignored": true } }
"""#

final class ForwardingRulesTests: XCTestCase {
    // The table of C.9.
    func testOutcomeTable() {
        XCTAssertEqual(forwardingOutcome(status: "added", reason: nil, flightsAdded: 1), .added(1))
        XCTAssertEqual(forwardingOutcome(status: "added", reason: nil, flightsAdded: 3), .added(3))
        XCTAssertEqual(forwardingOutcome(status: "added", reason: "already_tracked", flightsAdded: 0), .alreadyTracked)
        XCTAssertEqual(forwardingOutcome(status: "no_flights", reason: nil, flightsAdded: 0), .noFlights)
        XCTAssertEqual(forwardingOutcome(status: "not_pro", reason: nil, flightsAdded: 0), .notPro)
        XCTAssertEqual(forwardingOutcome(status: "error", reason: "tracking_limit", flightsAdded: 0), .trackingLimit)
        XCTAssertEqual(forwardingOutcome(status: "error", reason: "too_large", flightsAdded: 0), .tooLarge)
        for reason in ["search_provider_budget", "search_rate_limited", "search_provider_error", "sender_rate", "parse_failed", "internal", "brand_new"] {
            XCTAssertEqual(forwardingOutcome(status: "error", reason: reason, flightsAdded: 0), .retry, reason)
        }
        XCTAssertEqual(forwardingOutcome(status: "error", reason: nil, flightsAdded: 0), .retry)
        XCTAssertEqual(forwardingOutcome(status: "mystery", reason: nil, flightsAdded: 4), .retry)
        XCTAssertEqual(forwardingOutcome(status: nil, reason: nil, flightsAdded: 0), .retry)
    }

    // The link-host guard: only Google's two mail hosts, over https.
    func testGmailLinkGuard() {
        XCTAssertTrue(isGmailConfirmLink("https://mail.google.com/mail/vf-abc"))
        XCTAssertTrue(isGmailConfirmLink("https://mail-settings.google.com/mail/vf-abc"))
        XCTAssertFalse(isGmailConfirmLink("http://mail.google.com/mail/vf-abc"))
        XCTAssertFalse(isGmailConfirmLink("https://mail.google.com.evil.example/mail/vf-abc"))
        XCTAssertFalse(isGmailConfirmLink("https://evil.example/?next=https://mail.google.com/"))
        XCTAssertFalse(isGmailConfirmLink("https://accounts.google.com/mail/vf-abc"))
        XCTAssertFalse(isGmailConfirmLink("https://mail.google.com"))
        XCTAssertFalse(isGmailConfirmLink("https://mail.google.com/mail/vf abc"))
        XCTAssertFalse(isGmailConfirmLink(" https://mail.google.com/mail/vf-abc"))
        XCTAssertFalse(isGmailConfirmLink("javascript:alert(1)"))
        XCTAssertFalse(isGmailConfirmLink(""))
        XCTAssertFalse(isGmailConfirmLink(nil))
    }

    func testParsesTheStatusWithAConfirmation() throws {
        let status = try XCTUnwrap(parseForwardingStatus(Data(forwardingStatusJSON.utf8)))
        XCTAssertEqual(status.address, "trips+abcdefghjk@in.flightnudge.com")
        XCTAssertTrue(status.detailsAvailable)
        let confirmation = try XCTUnwrap(status.confirmation)
        XCTAssertEqual(confirmation.id, 12)
        XCTAssertEqual(confirmation.code, "123456789")
        XCTAssertEqual(confirmation.account, "as•••@gmail.com")
        XCTAssertTrue(confirmation.canOpenLink)
        XCTAssertEqual(confirmation.receivedAt, parseInstant("2026-12-05T08:14:02Z"))
        XCTAssertEqual(confirmation.expiresAt, parseInstant("2026-12-12T08:14:02Z"))
        XCTAssertEqual(status.imports.count, 2)
        XCTAssertEqual(status.imports[0].id, 88)
        XCTAssertEqual(status.imports[0].fromDomain, "goindigo.in")
        XCTAssertEqual(status.imports[0].outcome, .added(2))
        XCTAssertEqual(status.imports[0].receivedAt, parseInstant("2026-12-05T09:00:11Z"))
        XCTAssertNil(status.imports[0].reason)
        XCTAssertEqual(status.imports[1].outcome, .retry)
        XCTAssertEqual(status.imports[1].reason, "search_provider_budget")
    }

    func testParsesTheStatusWithoutAConfirmation() throws {
        let json = #"{"address":"trips+abcdefghjk@in.flightnudge.com","is_pro":false,"confirmation":null,"imports":[]}"#
        let status = try XCTUnwrap(parseForwardingStatus(Data(json.utf8)))
        XCTAssertNil(status.confirmation)
        XCTAssertEqual(status.imports, [])
        // Missing keys read the same way.
        let bare = try XCTUnwrap(parseForwardingStatus(Data(#"{"address":"trips+abcdefghjk@in.flightnudge.com"}"#.utf8)))
        XCTAssertNil(bare.confirmation)
        XCTAssertEqual(bare.imports, [])
    }

    func testUnreadablePartsAreLeftOut() throws {
        let json = #"""
        { "address": "trips+abcdefghjk@in.flightnudge.com",
          "confirmation": { "id": 3, "code": "12ab", "link": "https://evil.example/mail/vf-abc", "account": "  " },
          "imports": [ { "id": 1, "status": "added", "flights_added": 1 }, { "status": "added" }, "junk", { "id": 2 },
                       { "id": 4, "status": "no_flights", "flights_added": -3 } ] }
        """#
        let status = try XCTUnwrap(parseForwardingStatus(Data(json.utf8)))
        let confirmation = try XCTUnwrap(status.confirmation)
        XCTAssertNil(confirmation.code, "a code that is not 6 to 12 digits is not shown")
        XCTAssertNil(confirmation.account)
        XCTAssertFalse(confirmation.canOpenLink, "a link on another host is never opened")
        XCTAssertEqual(status.imports.map(\.id), [1, 4])
        XCTAssertEqual(status.imports[1].flightsAdded, 0)

        // A confirmation without an id or a link is dropped; the rest still reads.
        let noLink = #"{"address":"trips+abcdefghjk@in.flightnudge.com","confirmation":{"id":3,"code":"123456"}}"#
        XCTAssertNil(try XCTUnwrap(parseForwardingStatus(Data(noLink.utf8))).confirmation)

        // No usable address: nothing to show.
        XCTAssertNil(parseForwardingStatus(Data(#"{"address":"not an address","imports":[]}"#.utf8)))
        XCTAssertNil(parseForwardingStatus(Data(#"{"imports":[]}"#.utf8)))
        XCTAssertNil(parseForwardingStatus(Data(#""trips+abcdefghjk@in.flightnudge.com""#.utf8)))
        XCTAssertNil(parseForwardingStatus(Data("null".utf8)))
    }

    func testAtMostTenRecentImports() throws {
        let rows = (1...14).map { #"{"id":\#($0),"status":"no_flights","flights_added":0}"# }.joined(separator: ",")
        let json = #"{"address":"trips+abcdefghjk@in.flightnudge.com","imports":[\#(rows)]}"#
        let status = try XCTUnwrap(parseForwardingStatus(Data(json.utf8)))
        XCTAssertEqual(status.imports.map(\.id), Array(1...10))
        XCTAssertEqual(forwardingMaxRecentImports, 10)
    }

    // The fallback when the server does not have the RPC yet.
    func testMissingRpc() {
        XCTAssertTrue(isMissingRpc(status: 404, code: nil))
        XCTAssertTrue(isMissingRpc(status: nil, code: "PGRST202"))
        XCTAssertTrue(isMissingRpc(status: 404, code: "PGRST202"))
        XCTAssertFalse(isMissingRpc(status: 400, code: "P0001"))
        XCTAssertFalse(isMissingRpc(status: nil, code: nil))
        XCTAssertFalse(isMissingRpc(status: 500, code: nil))
    }

    func testLoadMapping() {
        let status = ForwardingStatus(address: "trips+abcdefghjk@in.flightnudge.com")
        XCTAssertEqual(forwardingLoad(.ok(status)), .ready(status))
        XCTAssertEqual(forwardingLoad(.offline), .offline)
        XCTAssertEqual(forwardingLoad(.notConfigured), .notConfigured)
        XCTAssertEqual(forwardingLoad(.refused(code: "P0001", message: "not_authenticated")), .failed)
        XCTAssertEqual(forwardingLoad(.failed(nil)), .failed)
    }
}

@MainActor
private final class FakeForwardingSource: ForwardingStatusSource {
    var answer: RemoteResult<ForwardingStatus> = .offline
    var dismissAnswer: RemoteResult<Bool> = .ok(true)
    var calls = 0
    var dismissed: [Int] = []

    func status() async -> RemoteResult<ForwardingStatus> {
        calls += 1
        return answer
    }

    func dismissConfirmation(id: Int) async -> RemoteResult<Bool> {
        dismissed.append(id)
        return dismissAnswer
    }
}

@MainActor
final class ForwardingModelTests: XCTestCase {
    private let address = "trips+abcdefghjk@in.flightnudge.com"

    private func status(confirmation: Bool) -> ForwardingStatus {
        ForwardingStatus(
            address: address,
            confirmation: confirmation
                ? ForwardingConfirmation(id: 12, code: "123456789", link: "https://mail.google.com/mail/vf-abc", account: nil)
                : nil,
            imports: [ForwardingImport(id: 1, receivedAt: nil, fromDomain: "example.com", status: "added", flightsAdded: 1, reason: nil)]
        )
    }

    func testOneCallOnOpenAndOnRefresh() async {
        let source = FakeForwardingSource()
        source.answer = .ok(status(confirmation: true))
        let model = ForwardingModel(source: source)
        XCTAssertEqual(model.load, .loading)
        await model.reload()
        XCTAssertEqual(source.calls, 1)
        XCTAssertEqual(model.load, .ready(status(confirmation: true)))
        XCTAssertFalse(model.isRefreshing)

        // A refresh that fails keeps what is on screen.
        source.answer = .offline
        await model.reload()
        XCTAssertEqual(source.calls, 2)
        XCTAssertEqual(model.load, .ready(status(confirmation: true)))
        XCTAssertFalse(model.isRefreshing)

        source.answer = .ok(status(confirmation: false))
        await model.reload()
        XCTAssertEqual(model.load, .ready(status(confirmation: false)))
    }

    func testErrorsAndTheFallback() async {
        let source = FakeForwardingSource()
        let model = ForwardingModel(source: source)
        await model.reload()
        XCTAssertEqual(model.load, .offline)
        source.answer = .failed("boom")
        await model.reload()
        XCTAssertEqual(model.load, .failed)
        source.answer = .notConfigured
        await model.reload()
        XCTAssertEqual(model.load, .notConfigured)

        // The server has no `my_forwarding_status` yet: only the address parts.
        let fallback = ForwardingStatus(address: address, detailsAvailable: false)
        source.answer = .ok(fallback)
        await model.reload()
        guard case .ready(let shown) = model.load else { return XCTFail("\(model.load)") }
        XCTAssertFalse(shown.detailsAvailable)
        XCTAssertNil(shown.confirmation)
        XCTAssertEqual(shown.imports, [])
    }

    func testIveConfirmedRemovesTheCard() async {
        let source = FakeForwardingSource()
        source.answer = .ok(status(confirmation: true))
        let model = ForwardingModel(source: source)
        await model.reload()
        var changes = 0
        model.onChange = { changes += 1 }
        await model.dismissConfirmation()
        XCTAssertEqual(source.dismissed, [12])
        XCTAssertEqual(model.load, .ready(status(confirmation: false)), "the address and the imports stay")
        XCTAssertEqual(changes, 1)
        // Nothing left to dismiss.
        await model.dismissConfirmation()
        XCTAssertEqual(source.dismissed, [12])
    }
}

// MARK: - D. Air Time leftovers

final class AirTimeLeftoversTests: XCTestCase {
    private func fixture() throws -> AirTime {
        try XCTUnwrap(parseAirTime(try launchFixture("air_time"), fallbackYear: 2026))
    }

    // D1: unknown stored value → comfortable; accessibility text sizes always comfortable.
    func testEffectiveDensity() {
        XCTAssertEqual(effectiveDensity(stored: nil, largeText: false), .comfortable)
        XCTAssertEqual(effectiveDensity(stored: "comfortable", largeText: false), .comfortable)
        XCTAssertEqual(effectiveDensity(stored: "compact", largeText: false), .compact)
        XCTAssertEqual(effectiveDensity(stored: "compact", largeText: true), .comfortable)
        XCTAssertEqual(effectiveDensity(stored: "dense", largeText: false), .comfortable)
        XCTAssertEqual(effectiveDensity(stored: "", largeText: false), .comfortable)
        XCTAssertEqual(effectiveDensity(stored: "COMPACT", largeText: false), .comfortable)
        XCTAssertEqual(FlightLogDensity.comfortable.toggled, .compact)
        XCTAssertEqual(FlightLogDensity.compact.toggled, .comfortable)
        XCTAssertEqual(FlightLogDensity.compact.rawValue, "compact")
        XCTAssertEqual(FlightLogDensity.comfortable.rawValue, "comfortable")
        XCTAssertEqual(flightLogDensityKey, "flightLogDensity")
    }

    // F12
    func testF12ProjectEquirect() {
        var p = projectEquirect(lat: 0, lon: 0, width: 360, height: 180)
        XCTAssertEqual(p.x, 180, accuracy: 0.001)
        XCTAssertEqual(p.y, 90, accuracy: 0.001)
        p = projectEquirect(lat: 90, lon: -180, width: 360, height: 180)
        XCTAssertEqual(p.x, 0, accuracy: 0.001)
        XCTAssertEqual(p.y, 0, accuracy: 0.001)
        p = projectEquirect(lat: -90, lon: 180, width: 360, height: 180)
        XCTAssertEqual(p.x, 360, accuracy: 0.001)
        XCTAssertEqual(p.y, 180, accuracy: 0.001)
        p = projectEquirect(lat: 28.5665, lon: 77.1031, width: 1080, height: 540)
        XCTAssertEqual(p.x, 771.309, accuracy: 0.001)
        XCTAssertEqual(p.y, 184.301, accuracy: 0.001)
    }

    // The share image's frame: 360° of longitude wide, latitudes +75 … −58.
    func testShareMapFrame() {
        XCTAssertEqual(ShareMap.height(width: 360), 133, accuracy: 0.0001)
        XCTAssertEqual(ShareMap.height(width: 272), 100.4889, accuracy: 0.0001)
        var p = ShareMap.point(GeoPoint(lat: 75, lon: -180), width: 360)
        XCTAssertEqual(p.x, 0, accuracy: 0.0001)
        XCTAssertEqual(p.y, 0, accuracy: 0.0001)
        p = ShareMap.point(GeoPoint(lat: -58, lon: 180), width: 360)
        XCTAssertEqual(p.x, 360, accuracy: 0.0001)
        XCTAssertEqual(p.y, 133, accuracy: 0.0001)
        p = ShareMap.point(GeoPoint(lat: 0, lon: 0), width: 360)
        XCTAssertEqual(p.x, 180, accuracy: 0.0001)
        XCTAssertEqual(p.y, 75, accuracy: 0.0001)
        // North of the frame: above its top edge (clipped by the drawing).
        XCTAssertLessThan(ShareMap.point(GeoPoint(lat: 80, lon: 0), width: 360).y, 0)
    }

    func testRouteOpacity() {
        XCTAssertEqual(routeOpacity(1), 0.56, accuracy: 0.0001)
        XCTAssertEqual(routeOpacity(3), 0.78, accuracy: 0.0001)
        XCTAssertEqual(routeOpacity(5), 1.0, accuracy: 0.0001)
        XCTAssertEqual(routeOpacity(11), 1.0, accuracy: 0.0001)
        XCTAssertEqual(routeOpacity(0), 0.56, accuracy: 0.0001)
    }

    // C9 again, as the share image draws it: NRT–LAX is two lines and no segment crosses the frame.
    func testShareArcsSplitAtTheAntimeridian() {
        let route = AirTimeRoute(
            dep: "NRT", arr: "LAX", depPoint: GeoPoint(lat: 35.7647, lon: 140.3864),
            arrPoint: GeoPoint(lat: 33.9425, lon: -118.4081), n: 1
        )
        let lines = routeArcs([route])
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.map(\.count).reduce(0, +), 49)
        for line in lines {
            for (a, b) in zip(line, line.dropFirst()) {
                let ax = ShareMap.point(a, width: 272).x
                let bx = ShareMap.point(b, width: 272).x
                XCTAssertLessThan(abs(ax - bx), 136, "no segment spans more than half the map")
            }
        }
    }

    func testLandRings() {
        let polygon = #"{"type":"Polygon","coordinates":[[[0,0],[10,0],[10,10],[0,0]],[[1,1],[2,1],[2,2],[1,1]]]}"#
        var rings = parseLandRings(Data(polygon.utf8))
        XCTAssertEqual(rings.count, 2)
        XCTAssertEqual(rings[0].count, 4)
        XCTAssertEqual(rings[0][1], GeoPoint(lat: 0, lon: 10), "GeoJSON positions are longitude first")

        let collection = #"""
        {"type":"FeatureCollection","features":[
          {"type":"Feature","geometry":{"type":"MultiPolygon","coordinates":[[[[0,0],[1,0],[1,1],[0,0]]],[[[5,5],[6,5],[6,6],[5,5]]]]}},
          {"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[20,20],[21,20]]]}},
          {"type":"Feature","geometry":{"type":"LineString","coordinates":[[0,0],[1,1],[2,2]]}},
          {"type":"Feature","geometry":null}
        ]}
        """#
        rings = parseLandRings(Data(collection.utf8))
        XCTAssertEqual(rings.count, 2, "a ring with fewer than three positions and other geometries are left out")
        XCTAssertEqual(rings[1][0], GeoPoint(lat: 5, lon: 5))

        let geometries = #"{"type":"GeometryCollection","geometries":[{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],["x",0]]]}]}"#
        rings = parseLandRings(Data(geometries.utf8))
        XCTAssertEqual(rings.count, 1)
        XCTAssertEqual(rings[0].count, 3, "an unreadable position is skipped")

        XCTAssertEqual(parseLandRings(Data("[]".utf8)).count, 0)
        XCTAssertEqual(parseLandRings(Data("not json".utf8)).count, 0)
        XCTAssertEqual(parseLandRings(Data()).count, 0)
    }

    // The delay report image for the fixture of 8.6: "59%", "12 h lost to delays", three bars, "1 h 12 min · AI 174".
    func testDelayShareContent() throws {
        let content = delayShareContent(try fixture())
        XCTAssertEqual(content.percent, 59)
        XCTAssertEqual(content.lostMin, 725)
        XCTAssertEqual(lostTimeText(content.lostMin), "12 h")
        XCTAssertEqual(content.airlines.map(\.carrier), ["6E", "AI", "EK"])
        XCTAssertEqual(content.airlines.map(\.name), ["IndiGo", "Air India", "Emirates"])
        XCTAssertEqual(content.airlines.map(\.totalMin), [310, 185, 120])
        XCTAssertEqual(content.airlines[0].fraction, 1.0, accuracy: 0.0001)
        XCTAssertEqual(content.airlines[1].fraction, 0.5968, accuracy: 0.0001)
        XCTAssertEqual(content.airlines[2].fraction, 0.3871, accuracy: 0.0001)
        XCTAssertEqual(content.worstMin, 72)
        XCTAssertEqual(content.worstMin.map(durationText), "1 h 12 min")
        XCTAssertEqual(content.worstFlight, "AI 174")
    }

    func testDelayShareContentEdges() throws {
        var airTime = try fixture()
        // More than three airlines: the first three, bars still relative to the longest of all.
        airTime.airlineDelay.append(AirlineDelay(carrier: "SQ", name: nil, totalMin: 60, delayed: 1, flights: 2))
        airTime.airlineDelay.insert(AirlineDelay(carrier: "ZZ", name: nil, totalMin: 620, delayed: 9, flights: 9), at: 0)
        var content = delayShareContent(airTime)
        XCTAssertEqual(content.airlines.map(\.carrier), ["ZZ", "6E", "AI"])
        XCTAssertEqual(content.airlines[0].name, "ZZ", "the code stands in for an unknown name")
        XCTAssertEqual(content.airlines[1].fraction, 0.5, accuracy: 0.0001)

        // A worst flight without a number is named by its route.
        airTime.delayed.worst = DelayedWorst(flightId: nil, carrier: "", number: "", dep: "SFO", arr: "DEL", date: nil, arrDelayMin: 45)
        content = delayShareContent(airTime)
        XCTAssertEqual(content.worstFlight, "SFO → DEL")
        XCTAssertEqual(content.worstMin, 45)

        // Nothing known.
        airTime.delayed = DelayedStats()
        airTime.airlineDelay = []
        content = delayShareContent(airTime)
        XCTAssertEqual(content.percent, 0)
        XCTAssertEqual(content.lostMin, 0)
        XCTAssertEqual(content.airlines, [])
        XCTAssertNil(content.worstMin)
        XCTAssertNil(content.worstFlight)
    }

    // The route map image for the fixture of 8.6.
    func testRouteMapShareContent() throws {
        let airTime = try fixture()
        let content = routeMapShareContent(airTime)
        XCTAssertEqual(content.routes.count, 2)
        XCTAssertEqual(content.airports.map(\.iata), ["BLR", "DEL", "SFO"])
        XCTAssertEqual(content.airports[0].point, GeoPoint(lat: 13.1979, lon: 77.7063))
        XCTAssertEqual(content.flags, ["AE", "IN", "MX", "MY", "SG", "US"].compactMap(flagEmoji))
        XCTAssertEqual(content.flags.count, 6)
        XCTAssertEqual(content.flights, 53)
        XCTAssertEqual(content.distanceKm, 196_901)
        XCTAssertEqual(airTimeText(content.airborneMinutes), "11d 15h")
        XCTAssertEqual(content.airportCount, 2)
        XCTAssertEqual(content.airlineCount, 2)
        XCTAssertEqual(content.countryCount, 6)
        XCTAssertEqual(content.memberSince, LocalDate(year: 2025, month: 3, day: 14))
    }

    func testRouteMapShareFlagsAreCappedAndUnique() throws {
        var airTime = try fixture()
        airTime.base.countries = ["in", "IN", "U1", "AE", "SG", "US", "MX", "MY", "JP", "FR", "DE", "GB", "TH", "AU"]
        let content = routeMapShareContent(airTime)
        XCTAssertEqual(content.flags.count, shareMaxFlags)
        XCTAssertEqual(content.flags.first, flagEmoji("IN"))
        XCTAssertEqual(Set(content.flags).count, shareMaxFlags)
        XCTAssertEqual(content.countryCount, 14, "the field counts what the server sent")
    }

    // D4: the most visited airport, else 20° / 0°.
    func testCollapsedStatsFollowSelectedPassport() throws {
        var answer = try fixture()
        XCTAssertEqual(answer.previewCounts.map(\.count), [2, answer.base.countries.count, 2])
        XCTAssertEqual(answer.repeatedRoute?.count, 6)
        answer.base.scope = .year
        answer.base.countries = []
        answer.base.airlines = []
        answer.base.topRoute?.count = 1
        XCTAssertEqual(answer.previewCounts.map(\.metric), [.airports])
        XCTAssertNil(answer.repeatedRoute)
        answer.base.flights = 0
        XCTAssertTrue(answer.previewCounts.isEmpty)
    }

    func testRegionalInlineGlobe() throws {
        var answer = try fixture()
        answer.routes = [AirTimeRoute(dep: "AAA", arr: "BBB", depPoint: GeoPoint(lat: 10, lon: 70),
                                      arrPoint: GeoPoint(lat: 30, lon: 100), n: 1)]
        XCTAssertEqual(inlineGlobeCentre(answer), GeoPoint(lat: 20, lon: 85))
        answer.routes[0].arrPoint = GeoPoint(lat: 30, lon: -175)
        XCTAssertEqual(inlineGlobeCentre(answer), globeCentre(answer))
        XCTAssertEqual(inlineGlobeCentre(nil), globeDefaultCentre)
    }

    func testGlobeCentre() throws {
        var airTime = try fixture()
        XCTAssertEqual(globeCentre(airTime), GeoPoint(lat: 13.1979, lon: 77.7063), "BLR, the most visited airport")
        // The most visited airport as the arrival end of the first route that has it.
        airTime.base.airports = [CountedAirport(iata: "SFO", count: 40), CountedAirport(iata: "BLR", count: 31)]
        XCTAssertEqual(globeCentre(airTime), GeoPoint(lat: 37.6188, lon: -122.375))
        // Not on any route (the routes were capped, or it has no coordinates).
        airTime.base.airports = [CountedAirport(iata: "XXX", count: 99)]
        XCTAssertEqual(globeCentre(airTime), GeoPoint(lat: 20, lon: 0))
        airTime.base.airports = []
        XCTAssertEqual(globeCentre(airTime), GeoPoint(lat: 20, lon: 0))
        XCTAssertEqual(globeCentre(nil), GeoPoint(lat: 20, lon: 0))
        XCTAssertEqual(globeDefaultCentre, GeoPoint(lat: 20, lon: 0))
    }

    func testTheGlobeMovesOnlyToANewCentre() throws {
        var airTime = try fixture()
        let blr = GeoPoint(lat: 13.1979, lon: 77.7063)
        XCTAssertEqual(globeRecentre(airTime, shown: nil), blr, "the first answer")
        XCTAssertNil(globeRecentre(nil, shown: blr), "a chip that is still loading")
        XCTAssertNil(globeRecentre(airTime, shown: blr), "its answer has the same home airport")
        airTime.base.airports = [CountedAirport(iata: "SFO", count: 40)]
        XCTAssertEqual(globeRecentre(airTime, shown: blr), GeoPoint(lat: 37.6188, lon: -122.375))
        airTime.base.airports = []
        XCTAssertNil(globeRecentre(airTime, shown: blr), "nothing flown that year")
    }
}

// MARK: - wording

/// The iOS folder, found from this file: `ios/FlyTrackCore/Tests/FlyTrackCoreTests/LaunchCoreTests.swift`.
private let launchIosRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // FlyTrackCoreTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // FlyTrackCore
    .deletingLastPathComponent() // ios

final class LaunchCoreWordingTests: XCTestCase {
    private func catalog() throws -> [String: Any] {
        let url = launchIosRoot.appendingPathComponent("FlyTrack/Localizable.xcstrings")
        // The guards read the app's files next to the package; skip where only the package is checked out.
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "App sources are not next to the package")
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(root["strings"] as? [String: Any])
    }

    private func english(_ entry: Any?) -> [String] {
        func values(_ node: Any?) -> [String] {
            guard let object = node as? [String: Any] else { return [] }
            var found: [String] = []
            if let unit = object["stringUnit"] as? [String: Any], let value = unit["value"] as? String { found.append(value) }
            for (key, child) in object where key != "stringUnit" { found += values(child) }
            return found
        }
        return values(((entry as? [String: Any])?["localizations"] as? [String: Any])?["en"])
    }

    // The strings of sections A.9, B.5 and C.9, and the Air Time steps 9 to 11, under their English text.
    func testTheLaunchCoreWordsAreInTheCatalog() throws {
        let strings = try catalog()
        for key in [
            "Flight lookups are paused", "We can't look up flights right now. Please try again in a little while.",
            "We couldn't check the rest right now. Try again later.", "Live updates are slower than usual right now.",
            "Live updates are paused for now. Times may be out of date.",
            "Delete account", "This deletes your FlightNudge account and everything in it. It can't be undone.",
            "What is deleted", "Your flights, your flight log and your Air Time numbers",
            "Your friends, family sharing and share links", "Your forwarding address, calendar link and TripIt connection",
            "Your alert settings and notifications on all your phones",
            "Flight times that other people also track stay. Nothing in them points to you.",
            "Deleting your account does not cancel a subscription. Cancel it in the App Store first.",
            "Manage subscription", "Your family group is removed and its members lose Pro from your plan.",
            "Type DELETE to confirm", "Delete my account", "Delete your account?",
            "Your flights and settings will be gone for good.", "Delete", "Deleting your account…",
            "Your account was deleted", "You're offline. Connect and try again.",
            "Couldn't delete your account. Please try again.",
            "Share address", "Forward automatically from Gmail",
            "On a computer, open Gmail settings and choose \"Forwarding and POP/IMAP\".",
            "Choose \"Add a forwarding address\" and paste your FlightNudge address.",
            "Gmail sends a confirmation to FlightNudge. Come back to this screen and tap Confirm in Gmail.",
            "In Gmail, create a filter for your booking emails, for example mail with \"itinerary\" or \"e-ticket\" in the subject.",
            "In the filter, choose \"Forward it to\" and pick your FlightNudge address.",
            "Gmail is waiting for you to confirm",
            "Gmail wants to forward mail from %@. Open the link to confirm, or enter this code in Gmail settings.",
            "Gmail wants to forward mail to FlightNudge. Open the link to confirm, or enter this code in Gmail settings.",
            "Confirmation code", "Confirm in Gmail", "Copy code", "Code copied", "I've confirmed", "Recent imports",
            "Nothing forwarded yet.", "%lld flights added", "Already in your flights", "No flights found in this email",
            "Arrived while you weren't on Pro", "Flight limit reached", "The email was too large",
            "Couldn't check this one. Forward it again later.", "Refresh",
            "Open a booking confirmation from your airline or travel site in your email app.",
            "Show compact rows", "Show larger rows", "Share route map", "Share delay report",
            "of my flights arrived late", "%@ lost to delays", "Longest delay: %@ · %@",
            "My delay report on FlightNudge: %lld%% of my flights arrived late, %@ lost.",
            "Open globe", "Globe with your routes: %lld routes between %lld airports",
            "The numbers are in the sheet below", "Flat map", "Globe", "%@ · %@ · %@", "Close",
            "Drag to look around. Your numbers are below the map.", "Your stats",
        ] {
            XCTAssertNotNil(strings[key], key)
        }
        // The tip the Gmail steps replaced is gone, and each platform ships only its own subscription line.
        XCTAssertNil(strings["Tip: in Gmail or Mail, add this address as a contact, then forward each booking as it arrives."])
        XCTAssertNil(strings["Deleting your account does not cancel a subscription. Cancel it in Google Play first."])
    }

    func testThePluralHasOneAndOther() throws {
        let entry = try XCTUnwrap(try catalog()["%lld flights added"] as? [String: Any])
        let englishEntry = (entry["localizations"] as? [String: Any])?["en"] as? [String: Any]
        let plural = (englishEntry?["variations"] as? [String: Any])?["plural"] as? [String: Any]
        let one = ((plural?["one"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        let other = ((plural?["other"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        XCTAssertEqual(one, "%lld flight added")
        XCTAssertEqual(other, "%lld flights added")
    }

    // A.9: paused lookups never say "limit" and never offer Pro. Global product: no new string names one country's brands.
    func testTheNewCopyIsCalmAndGlobal() throws {
        let strings = try catalog()
        for key in [
            "Flight lookups are paused", "We can't look up flights right now. Please try again in a little while.",
            "We couldn't check the rest right now. Try again later.", "Live updates are slower than usual right now.",
            "Live updates are paused for now. Times may be out of date.",
        ] {
            for text in [key] + english(strings[key]) {
                XCTAssertNil(text.range(of: "limit", options: .caseInsensitive), text)
                XCTAssertNil(text.range(of: "pro\\b", options: [.regularExpression, .caseInsensitive]), text)
                XCTAssertNil(text.range(of: "upgrade", options: .caseInsensitive), text)
            }
        }
        let brands = ["IndiGo", "MakeMyTrip", "Cleartrip", "Goibibo", "ixigo", "Yatra", "EaseMyTrip", "SpiceJet", "Vistara", "Akasa"]
        for key in strings.keys where key.range(of: "forward", options: .caseInsensitive) != nil
            || key.range(of: "booking", options: .caseInsensitive) != nil {
            for text in [key] + english(strings[key]) {
                for brand in brands {
                    XCTAssertNil(text.range(of: brand, options: .caseInsensitive), "\(key): \(brand)")
                }
            }
        }
    }
}
