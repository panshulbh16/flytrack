import Foundation
import XCTest
@testable import FlyTrackCore

// docs/ACCOUNTS_RELEASE_SPEC.md A.3.3 and A.10: every row of the save / switch / merge table and the pure helpers.

private let saveNow = parseInstant("2026-12-03T12:00:00Z")!
private let saveTicket = String(repeating: "T", count: 43)

private func samplePending(hasData: Bool = true, flights: Int = 3, expiresIn: TimeInterval = 7 * 24 * 3600) -> PendingMerge {
    PendingMerge(ticket: saveTicket, expiresAt: saveNow.addingTimeInterval(expiresIn), flights: flights, hasData: hasData)
}

private let appleCredential = ProviderCredential(provider: .apple, idToken: "apple-id-token", nonce: "raw-nonce", authorizationCode: "apple-code")
private let googleCredential = ProviderCredential(provider: .google, idToken: "google-id-token", nonce: nil, authorizationCode: nil)

@MainActor
final class MemoryPendingMerges: PendingMergeStore {
    var saved: PendingMerge?
    var saves = 0
    var clears = 0
    func load() -> PendingMerge? { saved }
    func save(_ merge: PendingMerge) {
        saves += 1
        saved = merge
    }
    func clear() {
        clears += 1
        saved = nil
    }
}

@MainActor
final class FakeMerges: AccountMergeGateway {
    var beginAnswer: BeginMergeAnswer = .ticket(samplePending())
    var mergeAnswer: MergeAnswer = .merged(MergeSummary(flightsMoved: 3))
    var events: [String] = []
    var appleCodes: [String] = []
    func beginGuestMerge() async -> BeginMergeAnswer {
        events.append("begin")
        return beginAnswer
    }
    func merge(ticket: String) async -> MergeAnswer {
        events.append("merge:\(ticket.count)")
        return mergeAnswer
    }
    func storeAppleCode(_ code: String) async {
        events.append("apple-code")
        appleCodes.append(code)
    }
}

/// What a caller's sign-in step throws (phone: a wrong code).
private struct SignInStepError: Error {}

/// What the model's after-switch and after-merge hooks saw (a reference, so the hooks need not capture a `var`).
@MainActor
private final class MergeHooks {
    var switched = 0
    var merged: [MergeSummary] = []
}

@MainActor
final class SaveAccountModelTests: XCTestCase {
    // Set in setUp: a main-actor default value would run in XCTestCase's nonisolated initializer (Swift 6 error).
    private var auth: FakeAuth!
    private var merges: FakeMerges!
    private var store: MemoryPendingMerges!

    override func setUp() async throws {
        auth = FakeAuth()
        merges = FakeMerges()
        store = MemoryPendingMerges()
    }

    private func makeModel() -> SaveAccountModel {
        SaveAccountModel(auth: auth, merges: merges, store: store, clock: ManualClock(saveNow))
    }

    // MARK: authorizing

    func testBeginOpensTheProviderAndASecondTapIsIgnored() {
        let model = makeModel()
        XCTAssertTrue(model.begin(.apple))
        XCTAssertEqual(model.state.phase, .authorizing(.apple))
        XCTAssertTrue(model.state.isBusy)
        XCTAssertFalse(model.begin(.google))
        XCTAssertEqual(model.state.phase, .authorizing(.apple))
    }

    func testCancelGoesBackToIdleWithoutMessage() {
        let model = makeModel()
        model.begin(.google)
        model.cancelled()
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message)
    }

    func testMissingAndFailedCredentials() {
        let model = makeModel()
        model.begin(.google)
        model.credentialFailed(missing: true)
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertEqual(model.state.message, .noCredential)
        model.begin(.apple)
        XCTAssertNil(model.state.message, "a new attempt clears the old message")
        model.credentialFailed(missing: false)
        XCTAssertEqual(model.state.message, .failed)
    }

    func testCredentialWithoutBeginIsIgnored() async {
        let model = makeModel()
        await model.credential(googleCredential)
        XCTAssertTrue(auth.linked.isEmpty)
        XCTAssertEqual(model.state.phase, .idle)
    }

    func testCredentialOfAnotherProviderIsIgnored() async {
        let model = makeModel()
        model.begin(.apple)
        await model.credential(googleCredential)
        XCTAssertTrue(auth.linked.isEmpty)
        XCTAssertEqual(model.state.phase, .authorizing(.apple))
    }

    // MARK: linking

    func testLinkSuccessSavesAndStoresTheAppleCode() async {
        let model = makeModel()
        var phases: [SaveAccountPhase] = []
        model.onChange = { phases.append($0.phase) }
        model.begin(.apple)
        await model.credential(appleCredential)
        XCTAssertEqual(auth.linked, [appleCredential])
        XCTAssertTrue(auth.signedIn.isEmpty)
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertEqual(model.state.message, .saved)
        XCTAssertEqual(merges.appleCodes, ["apple-code"])
        XCTAssertFalse(merges.events.contains("begin"))
        XCTAssertTrue(phases.contains(.linking(.apple)))
    }

    func testGoogleLinkStoresNoAppleCode() async {
        let model = makeModel()
        model.begin(.google)
        await model.credential(googleCredential)
        XCTAssertEqual(model.state.message, .saved)
        XCTAssertTrue(merges.appleCodes.isEmpty)
    }

    func testAppleWithoutCodeStoresNothing() async {
        let model = makeModel()
        model.begin(.apple)
        await model.credential(ProviderCredential(provider: .apple, idToken: "t", nonce: "n", authorizationCode: nil))
        XCTAssertEqual(model.state.message, .saved)
        XCTAssertTrue(merges.appleCodes.isEmpty)
    }

    func testLinkFailuresStayGuest() async {
        for (result, message) in [
            (AuthResult.offline, SaveAccountMessage.offline),
            (.notConfigured, .notConfigured),
            (.failed("x"), .failed),
        ] {
            auth = FakeAuth()
            auth.linkResult = result
            let model = makeModel()
            model.begin(.google)
            await model.credential(googleCredential)
            XCTAssertEqual(model.state.phase, .idle)
            XCTAssertEqual(model.state.message, message)
            XCTAssertTrue(auth.signedIn.isEmpty)
            XCTAssertFalse(merges.events.contains("begin"))
        }
    }

    // MARK: identity in use → switch

    func testInUseMintsTheTicketAsTheGuestBeforeSigningIn() async {
        auth.linkResult = .identityInUse
        let model = makeModel()
        var order: [String] = []
        model.onChange = { state in
            if state.phase == .preparingSwitch { order.append("preparing") }
            if state.phase == .switching { order.append("switching") }
        }
        model.begin(.google)
        await model.credential(googleCredential)
        XCTAssertEqual(order, ["preparing", "switching"])
        XCTAssertEqual(store.saves, 1)
        XCTAssertEqual(auth.signedIn, [googleCredential], "the link's token is reused for the sign-in")
        XCTAssertEqual(model.state.phase, .offerMerge(samplePending()))
        XCTAssertEqual(model.state.offer?.flights, 3)
        XCTAssertFalse(model.state.isBusy)
        XCTAssertEqual(store.saved, samplePending(), "the ticket waits in the store until merged")
        XCTAssertEqual(merges.events, ["begin"], "no merge before the user says yes")
    }

    func testBeginMergeOfflineOrFailedNeverSignsIn() async {
        for (answer, message) in [(BeginMergeAnswer.offline, SaveAccountMessage.offline), (.failed, .failed)] {
            auth = FakeAuth()
            auth.linkResult = .identityInUse
            merges = FakeMerges()
            merges.beginAnswer = answer
            store = MemoryPendingMerges()
            let model = makeModel()
            model.begin(.google)
            await model.credential(googleCredential)
            XCTAssertTrue(auth.signedIn.isEmpty, "still the guest")
            XCTAssertEqual(model.state.phase, .idle)
            XCTAssertEqual(model.state.message, message)
            XCTAssertNil(store.saved)
        }
    }

    func testNotGuestSaysInUse() async {
        auth.linkResult = .identityInUse
        merges.beginAnswer = .notGuest
        let model = makeModel()
        model.begin(.apple)
        await model.credential(appleCredential)
        XCTAssertTrue(auth.signedIn.isEmpty)
        XCTAssertEqual(model.state.message, .identityInUse)
        XCTAssertTrue(merges.appleCodes.isEmpty)
    }

    func testSignInFailureClearsTheStore() async {
        auth.linkResult = .identityInUse
        auth.signInResult = .failed("boom")
        let model = makeModel()
        model.begin(.google)
        await model.credential(googleCredential)
        XCTAssertEqual(store.saves, 1)
        XCTAssertNil(store.saved)
        XCTAssertGreaterThanOrEqual(store.clears, 1)
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertEqual(model.state.message, .failed)
        XCTAssertNil(model.state.pendingMerge)
    }

    func testSignInOfflineSaysOffline() async {
        auth.linkResult = .identityInUse
        auth.signInResult = .offline
        let model = makeModel()
        model.begin(.google)
        await model.credential(googleCredential)
        XCTAssertEqual(model.state.message, .offline)
        XCTAssertNil(store.saved)
    }

    func testEmptyGuestMergesSilently() async {
        auth.linkResult = .identityInUse
        merges.beginAnswer = .ticket(samplePending(hasData: false, flights: 0))
        let model = makeModel()
        let hooks = MergeHooks()
        model.afterSwitch = { hooks.switched += 1 }
        model.afterMerge = { hooks.merged.append($0) }
        model.begin(.google)
        await model.credential(googleCredential)
        XCTAssertEqual(merges.events, ["begin", "merge:43"])
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message, "a silent merge shows nothing")
        XCTAssertNil(store.saved)
        XCTAssertEqual(hooks.switched, 1)
        XCTAssertEqual(hooks.merged.count, 1)
    }

    func testSilentMergeFailureShowsNothingAndKeepsTheTicket() async {
        auth.linkResult = .identityInUse
        merges.beginAnswer = .ticket(samplePending(hasData: false, flights: 0))
        merges.mergeAnswer = .failed
        let model = makeModel()
        model.begin(.google)
        await model.credential(googleCredential)
        XCTAssertNil(model.state.message)
        XCTAssertNotNil(store.saved)
    }

    func testAppleSwitchStoresTheCodeAfterSignIn() async {
        auth.linkResult = .identityInUse
        let model = makeModel()
        model.begin(.apple)
        await model.credential(appleCredential)
        XCTAssertEqual(auth.signedIn, [appleCredential])
        XCTAssertEqual(merges.appleCodes, ["apple-code"])
        XCTAssertEqual(merges.events, ["begin", "apple-code"])
    }

    // MARK: existing account through the caller's sign-in step (phone)

    func testStepSwitchMintsAsTheGuestBeforeTheStepAndOffersTheFlights() async throws {
        let model = makeModel()
        let hooks = MergeHooks()
        model.afterSwitch = { hooks.switched += 1 }
        var order: [String] = []
        model.onChange = { state in
            if state.phase == .preparingSwitch { order.append("preparing") }
            if state.phase == .switching { order.append("switching") }
        }
        var ticketDuringStep: PendingMerge?
        let signedIn = try await model.switchToExistingAccount {
            ticketDuringStep = self.store.saved
            self.merges.events.append("verify")
        }
        XCTAssertTrue(signedIn)
        XCTAssertEqual(order, ["preparing", "switching"])
        XCTAssertEqual(merges.events, ["begin", "verify"], "minted before the code is verified, no merge before yes")
        XCTAssertEqual(ticketDuringStep, samplePending(), "the ticket is stored before the users switch")
        XCTAssertEqual(model.state.phase, .offerMerge(samplePending()))
        XCTAssertEqual(store.saved, samplePending())
        XCTAssertEqual(hooks.switched, 1)
        XCTAssertTrue(auth.signedIn.isEmpty, "the provider sign-in is not used")
        XCTAssertTrue(merges.appleCodes.isEmpty)
        model.notNow()
        XCTAssertEqual(model.state.message, .mergeLater)
        XCTAssertEqual(store.saved, samplePending(), "Not now keeps the ticket for Settings")
    }

    func testStepSwitchMergesAnEmptyGuestSilently() async throws {
        merges.beginAnswer = .ticket(samplePending(hasData: false, flights: 0))
        let model = makeModel()
        let hooks = MergeHooks()
        model.afterSwitch = { hooks.switched += 1 }
        model.afterMerge = { hooks.merged.append($0) }
        let signedIn = try await model.switchToExistingAccount { self.merges.events.append("verify") }
        XCTAssertTrue(signedIn)
        XCTAssertEqual(merges.events, ["begin", "verify", "merge:43"])
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message, "a silent merge shows nothing")
        XCTAssertNil(store.saved)
        XCTAssertNil(model.state.pendingMerge)
        XCTAssertEqual(hooks.switched, 1)
        XCTAssertEqual(hooks.merged.count, 1)
    }

    func testStepFailureDropsTheTicketAndRethrows() async {
        let model = makeModel()
        let hooks = MergeHooks()
        model.afterSwitch = { hooks.switched += 1 }
        do {
            try await model.switchToExistingAccount { throw SignInStepError() }
            XCTFail("the step's own error reaches the caller")
        } catch {
            XCTAssertTrue(error is SignInStepError)
        }
        XCTAssertEqual(store.saves, 1)
        XCTAssertNil(store.saved)
        XCTAssertGreaterThanOrEqual(store.clears, 1)
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message, "the caller shows the step's error")
        XCTAssertNil(model.state.pendingMerge)
        XCTAssertEqual(merges.events, ["begin"])
        XCTAssertEqual(hooks.switched, 0)
        // A second try (a new code) mints a new ticket.
        let signedIn = try? await model.switchToExistingAccount {}
        XCTAssertEqual(signedIn, true)
        XCTAssertEqual(merges.events, ["begin", "begin"])
        XCTAssertEqual(model.state.phase, .offerMerge(samplePending()))
    }

    /// No guest session (fresh install, after sign-out): a plain sign-in, the Apple code stored, nothing merged.
    func testSignInWithoutGuestStoresTheAppleCode() async {
        auth.current = .signedOut
        let model = makeModel()
        let credential = ProviderCredential(provider: .apple, idToken: "id", nonce: "n", authorizationCode: "apple-code")
        let result = await model.signInWithoutGuest(credential)
        XCTAssertEqual(result, .success)
        XCTAssertEqual(auth.signedIn, [credential])
        XCTAssertTrue(auth.linked.isEmpty)
        XCTAssertEqual(merges.appleCodes, ["apple-code"])
        XCTAssertFalse(merges.events.contains("begin"), "no ticket without a guest")
        XCTAssertEqual(store.saves, 0)
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message)
    }

    func testSignInWithoutGuestFailureStoresNothing() async {
        auth.current = .signedOut
        auth.signInResult = .offline
        let model = makeModel()
        let credential = ProviderCredential(provider: .apple, idToken: "id", nonce: "n", authorizationCode: "apple-code")
        let result = await model.signInWithoutGuest(credential)
        XCTAssertEqual(result, .offline)
        XCTAssertTrue(merges.appleCodes.isEmpty)
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message)
    }

    func testSignInWithoutGuestWhileBusyDoesNothing() async {
        let model = makeModel()
        XCTAssertTrue(model.begin(.google))
        let credential = ProviderCredential(provider: .google, idToken: "id", nonce: nil, authorizationCode: nil)
        let result = await model.signInWithoutGuest(credential)
        XCTAssertEqual(result, .failed(nil))
        XCTAssertTrue(auth.signedIn.isEmpty)
        XCTAssertEqual(model.state.phase, .authorizing(.google))
    }

    func testStepSwitchWithoutAGuestOnlySignsIn() async throws {
        // The server says the caller is not a guest, there is no session, or the session is not anonymous.
        let sessions: [(SessionState, BeginMergeAnswer, [String])] = [
            (.signedIn(userId: "u", isAnonymous: true, email: nil), .notGuest, ["begin", "verify"]),
            (.signedOut, .ticket(samplePending()), ["verify"]),
            (.signedIn(userId: "u", isAnonymous: false, email: "a@example.com"), .ticket(samplePending()), ["verify"]),
        ]
        for (session, answer, events) in sessions {
            auth = FakeAuth()
            auth.current = session
            merges = FakeMerges()
            merges.beginAnswer = answer
            store = MemoryPendingMerges()
            let model = makeModel()
            let hooks = MergeHooks()
            model.afterSwitch = { hooks.switched += 1 }
            let signedIn = try await model.switchToExistingAccount { self.merges.events.append("verify") }
            XCTAssertTrue(signedIn)
            XCTAssertEqual(merges.events, events)
            XCTAssertEqual(store.saves, 0)
            XCTAssertNil(store.saved)
            XCTAssertEqual(model.state.phase, .idle)
            XCTAssertNil(model.state.message)
            XCTAssertEqual(hooks.switched, 0, "nothing to merge: the caller refreshes")
        }
    }

    /// An expired guest access token reads as signed out: the session is refreshed and the ticket still minted first.
    func testStepSwitchRefreshesAnExpiredGuestSessionBeforeChoosing() async throws {
        auth.current = .signedOut
        auth.sessionAfterRefresh = .signedIn(userId: "user-1", isAnonymous: true, email: nil)
        auth.ensureSignedInResult = .failed("Sign in to continue.")  // LiveAuthRepository's answer for a guest
        let model = makeModel()
        var ticketDuringStep: PendingMerge?
        let signedIn = try await model.switchToExistingAccount {
            ticketDuringStep = self.store.saved
            self.merges.events.append("verify")
        }
        XCTAssertTrue(signedIn)
        XCTAssertEqual(auth.ensureSignedInCalls, 1)
        XCTAssertEqual(merges.events, ["begin", "verify"])
        XCTAssertEqual(ticketDuringStep, samplePending(), "the ticket is stored before the users switch")
        XCTAssertEqual(model.state.phase, .offerMerge(samplePending()))
    }

    /// The stored session could not be refreshed offline: it may still be the guest, so the code is not verified.
    func testStepSwitchDoesNotSignInWhenTheRefreshIsOffline() async throws {
        auth.current = .signedOut
        auth.ensureSignedInResult = .offline
        let model = makeModel()
        var stepRan = false
        let signedIn = try await model.switchToExistingAccount { stepRan = true }
        XCTAssertFalse(signedIn)
        XCTAssertFalse(stepRan, "still the guest")
        XCTAssertEqual(merges.events, [])
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertEqual(model.state.message, .offline)
        XCTAssertNil(store.saved)
    }

    func testStepSwitchDoesNotRefreshALiveSession() async throws {
        let model = makeModel()
        _ = try await model.switchToExistingAccount {}
        XCTAssertEqual(auth.ensureSignedInCalls, 0)
    }

    func testStepFailureWithoutAGuestRethrows() async {
        auth.current = .signedOut
        let model = makeModel()
        do {
            try await model.switchToExistingAccount { throw SignInStepError() }
            XCTFail("the step's own error reaches the caller")
        } catch {
            XCTAssertTrue(error is SignInStepError)
        }
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertNil(model.state.message)
        XCTAssertEqual(merges.events, [])
    }

    /// Like the Apple / Google switch: no ticket, no sign-in. The user stays the guest and loses nothing.
    func testStepSwitchWhenTheTicketCannotBeMintedNeverRunsTheStep() async throws {
        for (answer, message) in [(BeginMergeAnswer.offline, SaveAccountMessage.offline), (.failed, .failed)] {
            auth = FakeAuth()
            merges = FakeMerges()
            merges.beginAnswer = answer
            store = MemoryPendingMerges()
            let model = makeModel()
            var stepRan = false
            let signedIn = try await model.switchToExistingAccount { stepRan = true }
            XCTAssertFalse(signedIn)
            XCTAssertFalse(stepRan, "still the guest")
            XCTAssertEqual(merges.events, ["begin"])
            XCTAssertEqual(model.state.phase, .idle)
            XCTAssertEqual(model.state.message, message)
            XCTAssertNil(store.saved)
        }
    }

    func testStepSwitchWhileBusyDoesNothing() async throws {
        let model = makeModel()
        model.begin(.apple)
        var stepRan = false
        let signedIn = try await model.switchToExistingAccount { stepRan = true }
        XCTAssertFalse(signedIn)
        XCTAssertFalse(stepRan)
        XCTAssertEqual(merges.events, [])
        XCTAssertEqual(model.state.phase, .authorizing(.apple))
    }

    // MARK: offer

    func testAcceptMergeClearsTheStoreAndReportsTheSummary() async {
        auth.linkResult = .identityInUse
        let summary = MergeSummary(flightsMoved: 3, planUpgraded: true, restorePurchases: true)
        merges.mergeAnswer = .merged(summary)
        let model = makeModel()
        let hooks = MergeHooks()
        model.afterMerge = { hooks.merged.append($0) }
        model.begin(.google)
        await model.credential(googleCredential)
        await model.acceptMerge()
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertEqual(model.state.message, .merged(summary))
        XCTAssertNil(store.saved)
        XCTAssertEqual(hooks.merged, [summary])
    }

    func testMergeGoneClearsTheStore() async {
        auth.linkResult = .identityInUse
        merges.mergeAnswer = .ticketGone
        let model = makeModel()
        model.begin(.google)
        await model.credential(googleCredential)
        await model.acceptMerge()
        XCTAssertEqual(model.state.message, .mergeGone)
        XCTAssertNil(store.saved)
    }

    func testMergeFailureKeepsTheTicket() async {
        for answer in [MergeAnswer.offline, .failed] {
            auth = FakeAuth()
            auth.linkResult = .identityInUse
            merges = FakeMerges()
            merges.mergeAnswer = answer
            store = MemoryPendingMerges()
            let model = makeModel()
            model.begin(.google)
            await model.credential(googleCredential)
            await model.acceptMerge()
            XCTAssertEqual(model.state.message, .mergeFailed)
            XCTAssertEqual(store.saved, samplePending())
            XCTAssertEqual(model.state.pendingMerge, samplePending())
        }
    }

    func testNotNowKeepsTheStore() async {
        auth.linkResult = .identityInUse
        let model = makeModel()
        model.begin(.google)
        await model.credential(googleCredential)
        model.notNow()
        XCTAssertEqual(model.state.phase, .idle)
        XCTAssertEqual(model.state.message, .mergeLater)
        XCTAssertEqual(store.saved, samplePending())
        XCTAssertTrue(pendingMergeVisible(store: model.state.pendingMerge, now: saveNow))
    }

    func testAcceptOutsideTheOfferIsIgnored() async {
        let model = makeModel()
        await model.acceptMerge()
        model.notNow()
        XCTAssertEqual(merges.events, [])
        XCTAssertNil(model.state.message)
    }

    // MARK: resume

    func testResumeMergesTheStoredTicket() async {
        store.saved = samplePending()
        let model = makeModel()
        XCTAssertEqual(model.state.pendingMerge, samplePending())
        await model.resumePendingMerge()
        XCTAssertEqual(merges.events, ["merge:43"])
        XCTAssertEqual(model.state.message, .merged(MergeSummary(flightsMoved: 3)))
        XCTAssertNil(store.saved)
        XCTAssertNil(model.state.pendingMerge)
    }

    func testResumeWithAnExpiredTicketClearsIt() async {
        store.saved = samplePending(expiresIn: -1)
        let model = makeModel()
        await model.resumePendingMerge()
        XCTAssertEqual(merges.events, [])
        XCTAssertNil(store.saved)
        XCTAssertEqual(model.state.message, .mergeGone)
    }

    func testResumeWithoutTicketDoesNothing() async {
        let model = makeModel()
        await model.resumePendingMerge()
        XCTAssertEqual(merges.events, [])
        XCTAssertNil(model.state.message)
    }

    func testForgetClearsTheStore() {
        store.saved = samplePending()
        let model = makeModel()
        model.forgetPendingMerge()
        XCTAssertNil(store.saved)
        XCTAssertNil(model.state.pendingMerge)
    }
}

// MARK: - pure helpers

final class SaveAccountRulesTests: XCTestCase {
    func testIsLinkedAndSignOutAllowed() {
        XCTAssertTrue(isLinked(.apple(email: nil)))
        XCTAssertTrue(isLinked(.google(email: "a@example.com")))
        XCTAssertFalse(isLinked(.anonymous(userId: "u")))
        XCTAssertFalse(isLinked(.loading))
        XCTAssertFalse(isLinked(.signedOut))
        XCTAssertFalse(isLinked(.notConfigured))
        XCTAssertTrue(signOutAllowed(.apple(email: "x@example.com")))
        XCTAssertFalse(signOutAllowed(.anonymous(userId: "u")))
    }

    func testSignOutWarningForApple() {
        XCTAssertEqual(signOutWarning(.apple(email: nil)), .linkedKeepsFlights)
        XCTAssertEqual(signOutWarning(.anonymous(userId: "u")), .guestLosesFlights)
    }

    func testShowsSaveCard() {
        let guest = AccountKind.anonymous(userId: "u")
        XCTAssertFalse(showsSaveCard(account: guest, trackedCount: 0, dismissedAt: nil, now: saveNow))
        XCTAssertTrue(showsSaveCard(account: guest, trackedCount: 1, dismissedAt: nil, now: saveNow))
        XCTAssertFalse(showsSaveCard(account: .google(email: nil), trackedCount: 5, dismissedAt: nil, now: saveNow))
        XCTAssertFalse(showsSaveCard(account: .apple(email: nil), trackedCount: 5, dismissedAt: nil, now: saveNow))
        XCTAssertFalse(showsSaveCard(account: guest, trackedCount: 2, dismissedAt: saveNow.addingTimeInterval(-13 * 24 * 3600), now: saveNow))
        XCTAssertFalse(showsSaveCard(account: guest, trackedCount: 2, dismissedAt: saveNow.addingTimeInterval(-14 * 24 * 3600), now: saveNow))
        XCTAssertTrue(showsSaveCard(account: guest, trackedCount: 2, dismissedAt: saveNow.addingTimeInterval(-15 * 24 * 3600), now: saveNow))
    }

    func testPendingMergeVisible() {
        XCTAssertFalse(pendingMergeVisible(store: nil, now: saveNow))
        XCTAssertTrue(pendingMergeVisible(store: samplePending(), now: saveNow))
        XCTAssertFalse(pendingMergeVisible(store: samplePending(expiresIn: 0), now: saveNow))
    }

    func testAccountKindFromSessionAndProviders() {
        let guest = SessionState.signedIn(userId: "u", isAnonymous: true, email: nil)
        XCTAssertEqual(accountKind(guest, providers: []), .anonymous(userId: "u"))
        XCTAssertEqual(accountKind(guest, providers: [.google]), .google(email: nil))
        XCTAssertEqual(accountKind(guest, providers: [.apple, .google]), .apple(email: nil))
        let saved = SessionState.signedIn(userId: "u", isAnonymous: false, email: "a@example.com")
        XCTAssertEqual(accountKind(saved, providers: [.apple]), .apple(email: "a@example.com"))
        XCTAssertEqual(accountKind(saved, providers: []), .google(email: "a@example.com"))
        XCTAssertEqual(accountKind(.loading, providers: [.apple]), .loading)
        XCTAssertEqual(linkProviders(["apple", "Google", "email", "anonymous"]), [.apple, .google])
    }

    func testAppleDisplayEmailHidesThePrivateRelay() {
        XCTAssertNil(appleDisplayEmail("abc123@privaterelay.appleid.com"))
        XCTAssertNil(appleDisplayEmail(nil))
        XCTAssertNil(appleDisplayEmail("  "))
        XCTAssertEqual(appleDisplayEmail("me@example.com"), "me@example.com")
    }

    func testParseBeginMerge() {
        let ticket = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJ0123-_6"
        XCTAssertEqual(ticket.count, 43)
        let json = """
        {"ticket":"\(ticket)","expires_at":"2026-12-10T12:00:00.123456+00:00","flights":2,"logbook_legs":0,
         "friends":0,"pro":false,"has_data":true}
        """
        let merge = parseBeginMerge(Data(json.utf8))
        XCTAssertEqual(merge?.ticket, ticket)
        XCTAssertEqual(merge?.flights, 2)
        XCTAssertEqual(merge?.hasData, true)
        XCTAssertNotNil(merge?.expiresAt)
        let plain = """
        {"ticket":"\(ticket)","expires_at":"2026-12-10T12:00:00+00:00","flights":0,"has_data":false}
        """
        XCTAssertEqual(parseBeginMerge(Data(plain.utf8))?.expiresAt, parseInstant("2026-12-10T12:00:00Z"))
        XCTAssertEqual(parseBeginMerge(Data(plain.utf8))?.hasData, false)
        XCTAssertNil(parseBeginMerge(Data(#"{"ticket":"short","expires_at":"2026-12-10T12:00:00Z"}"#.utf8)))
        XCTAssertNil(parseBeginMerge(Data("not json".utf8)))
    }

    func testIsMergeTicket() {
        XCTAssertTrue(isMergeTicket(String(repeating: "a", count: 43)))
        XCTAssertFalse(isMergeTicket(String(repeating: "a", count: 42)))
        XCTAssertFalse(isMergeTicket(String(repeating: "a", count: 42) + "="))
        XCTAssertFalse(isMergeTicket(String(repeating: "a", count: 42) + "/"))
    }

    func testMergeAnswerMapping() {
        let body = #"{"ok":true,"status":"done","replay":false,"result":{"flights_moved":4,"plan_upgraded":true,"restore_purchases":false,"forwarding_address_changed":true,"calendar_link_changed":false}}"#
        XCTAssertEqual(
            mergeAnswer(status: 200, data: Data(body.utf8)),
            .merged(MergeSummary(flightsMoved: 4, planUpgraded: true, restorePurchases: false, forwardingAddressChanged: true, calendarLinkChanged: false))
        )
        XCTAssertEqual(mergeAnswer(status: nil, data: nil), .offline)
        XCTAssertEqual(mergeAnswer(status: 404, data: Data(#"{"error":"ticket_not_found"}"#.utf8)), .ticketGone)
        XCTAssertEqual(mergeAnswer(status: 409, data: Data(#"{"error":"same_account"}"#.utf8)), .ticketGone)
        XCTAssertEqual(mergeAnswer(status: 409, data: Data(#"{"error":"guest_not_anonymous"}"#.utf8)), .ticketGone)
        XCTAssertEqual(mergeAnswer(status: 400, data: Data(#"{"error":"bad_input"}"#.utf8)), .ticketGone)
        XCTAssertEqual(mergeAnswer(status: 403, data: Data(#"{"error":"target_is_guest"}"#.utf8)), .failed)
        // The gateway's own 404 (function not deployed yet) must keep the ticket.
        XCTAssertEqual(mergeAnswer(status: 404, data: Data(#"{"code":"NOT_FOUND","message":"Requested function was not found"}"#.utf8)), .failed)
        XCTAssertEqual(mergeAnswer(status: 404, data: nil), .failed)
        XCTAssertEqual(mergeAnswer(status: 500, data: Data(#"{"error":"merge_failed","stage":"auth"}"#.utf8)), .failed)
        XCTAssertEqual(mergeAnswer(status: 503, data: nil), .failed)
        XCTAssertTrue(MergeSummary(calendarLinkChanged: true).addressChanged)
        XCTAssertFalse(MergeSummary().addressChanged)
    }
}

// MARK: - wording (A.9)

private let saveAccountIosRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // FlyTrackCoreTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // FlyTrackCore
    .deletingLastPathComponent() // ios

final class SaveAccountWordingTests: XCTestCase {
    private func catalog() throws -> [String: Any] {
        let url = saveAccountIosRoot.appendingPathComponent("FlyTrack/Localizable.xcstrings")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "App sources are not next to the package")
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(root["strings"] as? [String: Any])
    }

    func testTheSaveAccountWordsAreInTheCatalog() throws {
        let strings = try catalog()
        for key in [
            "Save your account",
            "You're a guest. Save your account so your flights stay with you if you reinstall or change phones.",
            "Save account", "Not now",
            "Sign in to keep your flights, Air Time and Pro safe. Already saved it on another phone? Sign in with the same account and we'll bring this phone's flights along.",
            "Continue with Google",
            "We only use this to keep your account. We never post anything or read your mail.",
            "Saving your account…", "Account saved. Your flights stay with you.", "No account was found on this phone.",
            "Signing in isn't set up in this build.", "You're offline. Connect and try again.",
            "Couldn't save your account. Please try again.",
            "That account is already saved on FlightNudge. Sign out first to switch to it.",
            "Bring your flights over?",
            "You signed in to your saved account. This phone also has flights from when you were a guest. Add them to your account?",
            "Flights from this phone: %lld", "Bring them over", "Bringing your flights over…",
            "Done. Your flights are in your account.", "You can bring them over later in Settings → Account & plan.",
            "Couldn't bring your flights over. Try again in Settings → Account & plan.",
            "Those guest flights can't be brought over any more.",
            "Your forwarding address or calendar link changed. Check Settings → Imports.",
            "Bring over flights from this phone",
            "You're a guest. Your flights stay only on this account. Save it so you don't lose them.",
            "Guests can't sign out: your flights stay only on this account. Save it first.",
            "Signed in with Apple", "Your flights stay in your account. Sign in again to see them.",
        ] {
            XCTAssertNotNil(strings[key], key)
        }
        // The old Google-only linking words are gone (replaced by the save flow).
        for key in ["Link Google account", "Sign in to that Google account", "That Google account already belongs to another FlightNudge user."] {
            XCTAssertNil(strings[key], key)
        }
    }
}
