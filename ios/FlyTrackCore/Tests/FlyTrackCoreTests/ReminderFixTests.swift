import Foundation
import XCTest
@testable import FlyTrackCore

private struct Request {
    let identifier: String
    var content: Self { self }
    var request: Self { self }
    var userInfo: [String:Any] = [:]
}
private enum Policy { case immediate }
@MainActor private final class Cab {
    var ended = false
    func end(_ data: String?, dismissalPolicy: Policy) async { ended = true }
}
@MainActor private final class Center {
    var blockNext = false
    var paused: CheckedContinuation<Void,Never>?
    func add(_ id:String, due:Date, row:String, allowed:Bool) async throws {
        if blockNext {
            blockNext = false
            await withCheckedContinuation { paused = $0 }
        }
        if !allowed { throw CocoaError(.fileWriteUnknown) }
        pending[id] = due
        metadata[id] = [LeaveReminderContract.keyTracking:row]
    }
    var metadata = [String:[String:Any]]()
    var pending = [String:Date]()
    var delivered = Set<String>()
    let cabs = [Cab(),Cab()]
    let flight = Cab()
    func pendingNotificationRequests() async -> [Request] { pending.keys.map { Request(identifier:$0,userInfo:metadata[$0] ?? [:]) } }
    func deliveredNotifications() async -> [Request] { delivered.map { Request(identifier:$0) } }
    func removePendingNotificationRequests(withIdentifiers ids:[String]) { for id in ids { pending[id] = nil } }
    func removeDeliveredNotifications(withIdentifiers ids:[String]) { delivered.subtract(ids) }
}
@MainActor private enum Cleanup {
    static var center = Center()
    static let prefix = "airport-cab."
    static func clear() async {
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        for activity in center.cabs.filter { !$0.ended } {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
@MainActor private final class Probe: LeaveReminderScheduling {
    var owner:String? = "a"
    var rows = [TrackedFlight]()
    func activeTracking(_ id:String) -> String? {
        LeaveReminderContract.activeTracking(id:id,owner:owner,rows:rows)
    }
    func hasActiveTracking(_ id:String) -> Bool { activeTracking(id) != nil }
    let now = parseInstant("2026-11-22T10:00:00Z")!
    let center = Center()
    let drives = AirportDriveStore()
    var muted = false, allowed = true
    func isMuted() -> Bool { muted }
    var plans = [FamilyPickupKey:FamilyPickupPlan]()
    var writes = [FamilyPickupKey:UUID]()
    var failed = Set<FamilyPickupKey>()
    var saved = Data()
    func save() { saved = try! JSONEncoder().encode(plans) }
    func startup() {
        for (key, plan) in plans where (plan.accessUntil ?? .distantPast) <= now { remove(key) }
    }
    func remove(_ key: FamilyPickupKey) {
        writes[key] = nil
        failed.remove(key)
        plans[key] = nil
        center.removePendingNotificationRequests(withIdentifiers: [key.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [key.identifier])
        save()
    }
    func retain(owner: String?) {
        for key in plans.keys where key.owner != owner { remove(key) }
        failed = failed.filter { $0.owner == owner }
    }
    private let writesQueue = LeaveWriteQueue()
    private var retryRows: [String: String] = [:]

    func schedule(flightId: String, plan: LeavePlan, designator: String, depCity: String) async {
        let expected = activeTracking(flightId)
        await writesQueue.run { [self] in
            guard expected == activeTracking(flightId) else { return }
            await apply(flightId: flightId, plan: plan, designator: designator, depCity: depCity)
        }
    }

    func cancel(flightId: String) async {
        await writesQueue.run { [self] in remove(flightId: flightId) }
    }

    private func remove(flightId: String) {
        retryRows[flightId] = nil
        center.removePendingNotificationRequests(withIdentifiers: [LeaveReminderContract.identifier(flightId: flightId)])
    }

    func resync(flights: FlightRepository) async {
        await writesQueue.run { [self] in await reconcile(flights: flights) }
    }

    private func apply(flightId: String, plan: LeavePlan, designator: String, depCity: String) async {
        let delay = plan.reminderAt.timeIntervalSince(now)
        guard delay > 0, !isMuted(), let tracking = activeTracking(flightId) else {
            remove(flightId: flightId)
            return
        }
        do {
            try await center.add(LeaveReminderContract.identifier(flightId:flightId),due:plan.reminderAt,row:tracking,allowed:allowed)
            retryRows[flightId] = nil
            if activeTracking(flightId) != tracking || isMuted() { remove(flightId: flightId) }
        } catch {
            // The old request may still be armed for the wrong time. Retry on the
            // next reconciliation only for this row, never from a stale plan.
            remove(flightId: flightId)
            if activeTracking(flightId) == tracking && !isMuted() { retryRows[flightId] = tracking }
        }
    }
    private func reconcile(flights: FlightRepository) async {
        var pending: [String: Bool] = [:]
        var trackingIDs: [String: String] = [:]
        for request in await center.pendingNotificationRequests() {
            if let id = LeaveReminderContract.flightId(fromIdentifier: request.identifier) {
                trackingIDs[id] = request.content.userInfo[LeaveReminderContract.keyTracking] as? String
                pending[id] = request.content.userInfo[LeaveReminderContract.keyFog] as? String == "1"
            }
        }
        for id in drives.flightIds.union(pending.keys).union(retryRows.keys) {
            let tracked = await flights.trackedFlight(flightId: id)
            let active = activeTracking(id)
            if let previous = trackingIDs[id] ?? retryRows[id], previous != active {
                // A replacement tracking row must not inherit the old request or drive.
                _ = drives.estimate(flightId: id, flight: nil, now: self.now)
                remove(flightId: id)
                continue
            }
            if tracked == nil, let active {
                // The unarchived tracking row survived, but flight details are not readable.
                // Keep only an existing request tied to this exact row. Never recreate it here.
                if isMuted() || trackingIDs[id] != active { remove(flightId: id) }
                continue
            }
            let flight = tracked.flatMap { !$0.tracking.isArchived && $0.tracking.id == active ? $0.flight : nil }
            let now = self.now
            let drive = drives.estimate(flightId: id, flight: flight, now: now)
            let state = whenToLeaveState(
                flight: flight, travelMinutes: LeaveRules.defaultTravelMin,
                fogAtDep: pending[id] ?? false, proAccess: true, now: now, drive: drive
            )
            if case .ready(let card) = state, card.reminderAhead, let flight {
                await apply(flightId: id, plan: card.plan, designator: flight.designator, depCity: card.depCity)
            } else {
                remove(flightId: id)
            }
        }
    }
    func cancelAllLeaveReminders() async {
        let pending = await center.pendingNotificationRequests()
        for id in pending.compactMap({ LeaveReminderContract.flightId(fromIdentifier: $0.identifier) }) {
            await cancel(flightId: id)
        }
    }
}
@MainActor final class ReminderFixTests:XCTestCase {
    let id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    var leave:String { id + ":leave" }
    func flight() -> Flight {
        Flight(id:id,carrierIata:"6E",flightNumber:"2341",flightDate:LocalDate.parse("2026-11-25")!,
               depIata:"DEL",arrIata:"BOM",airlineName:"IndiGo",status:.scheduled,
               schedDep:parseInstant("2026-11-25T13:20:00Z"), schedArr:parseInstant("2026-11-25T15:20:00Z"))
    }
    func testTwoLaunchesAndCabScope() async {
        let p = Probe(), c = p.center
        Cleanup.center = c
        let keep = [leave,"gate","family-pickup.o.f.x","other","airport-cab","airport-cabX"]
        let ids = keep + ["airport-cab."+id,"airport-cab.malformed"]
        for k in ids { c.pending[k] = p.now }
        c.delivered = Set(ids)
        for _ in 1...2 {
            await Cleanup.clear()
            XCTAssertEqual(c.pending,Dictionary(uniqueKeysWithValues:keep.map{($0,p.now)}))
            XCTAssertEqual(c.delivered, Set(keep))
            XCTAssertTrue(c.cabs.allSatisfy{$0.ended})
            XCTAssertFalse(c.flight.ended)
        }
    }
    func testLegacyExpiryAndOwner() async throws {
        let p = Probe()
        let keys = ["missing","expired","boundary","valid","other"].map{FamilyPickupKey(owner:$0=="other" ? "b":"a",friend:$0,flight:id)}
        for (key,offset) in zip(keys,[nil,-1.0,0.0,600000.0,600000.0]) {
            var plan = try XCTUnwrap(FamilyPickupPlan(flight:flight(),drive:600,now:p.now))
            plan.accessUntil = offset.map{p.now.addingTimeInterval($0)}
            p.plans[key] = plan
            p.center.pending[key.identifier] = plan.reminderAt
            p.center.delivered.insert(key.identifier)
        }
        p.save()
        for _ in 1...2 {
            p.plans = try JSONDecoder().decode([FamilyPickupKey:FamilyPickupPlan].self,from:p.saved)
            p.startup()
            XCTAssertEqual(Set(p.plans.keys),Set(keys.suffix(2)))
            XCTAssertEqual(Set(p.center.pending.keys),Set(keys.suffix(2).map(\.identifier)))
            XCTAssertEqual(p.center.delivered,Set(p.center.pending.keys))
        }
        p.retain(owner:"a")
        XCTAssertEqual(Array(p.plans.keys),[keys[3]])
        p.retain(owner:nil)
        XCTAssertTrue(p.plans.isEmpty && p.center.pending.isEmpty && p.center.delivered.isEmpty)
    }
    func testOfflineCacheThenRetimeAndCrewMode() async throws {
        let p = Probe(), repo = FakeFlights()
        var f = flight()
        let row = TrackedFlight(id:"row",userId:"a",flightId:id)
        p.drives.set(AirportDrive(flight:f,seconds:1800),for:f,now:p.now)
        p.center.pending[leave] = p.now
        p.rows = [row]
        repo.tracked = [TrackedFlightDetails(tracking:row,flight:f)]
        await p.resync(flights:repo)
        let due = try XCTUnwrap(p.center.pending[leave])
        f.estDep = f.schedDep?.addingTimeInterval(3600)
        repo.tracked = [TrackedFlightDetails(tracking:row,flight:f)]
        for _ in 1...2 { await p.resync(flights:repo) }
        XCTAssertEqual(p.center.pending,[leave:due.addingTimeInterval(3600)])
        p.muted = true
        await p.resync(flights:repo)
        XCTAssertTrue(p.center.pending.isEmpty)
        XCTAssertEqual(p.drives.flightIds,[id])
        p.muted = false
        p.allowed = false
        await p.resync(flights:repo)
        XCTAssertTrue(p.center.pending.isEmpty)
        XCTAssertEqual(p.drives.flightIds,[id])
        p.allowed = true
        await p.resync(flights:repo)
        XCTAssertEqual(p.center.pending.count,1)
    }
    func testOnlyVerifiedPendingSurvivesPartialCache() async {
        for mode in ["valid","other","ownerless","muted","signedOut","differentRow","archived","duplicate"] {
            let p = Probe(), repo = FakeFlights()
            var row = TrackedFlight(id:"row",userId:"A",flightId:id)
            if mode=="archived" { row.archivedAt = p.now }
            p.rows = mode=="duplicate" ? [row,row] : [row]
            if mode=="other" { p.owner = "b" }
            if mode=="signedOut" { p.owner = nil }
            p.muted = mode=="muted"
            p.drives.set(AirportDrive(flight:flight(),seconds:1800),for:flight(),now:p.now)
            let due = p.now.addingTimeInterval(600)
            p.center.pending[leave] = due
            if mode != "ownerless" {
                p.center.metadata[leave] = [LeaveReminderContract.keyTracking:mode=="differentRow" ? "old":"row"]
            }
            for _ in 1...2 { await p.resync(flights:repo) }
            XCTAssertEqual(p.center.pending[leave],mode=="valid" ? due:nil, mode)
            XCTAssertEqual(p.drives.flightIds.contains(id),["valid","ownerless","muted"].contains(mode),mode)
        }
    }

    func testPersistedNotificationAcrossSwitch() async throws {
        let p = Probe(), repo = FakeFlights()
        let row = TrackedFlight(id:"old",userId:"a",flightId:id)
        p.rows = [row]
        p.drives.set(AirportDrive(flight:flight(),seconds:1800),for:flight(),now:p.now)
        repo.tracked = [TrackedFlightDetails(tracking:row,flight:flight())]
        await p.resync(flights:repo)
        let due = try XCTUnwrap(p.center.pending[leave])
        let stamp = try XCTUnwrap(p.center.metadata[leave]?[LeaveReminderContract.keyTracking] as? String)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try JSONEncoder().encode([stamp:due]).write(to:url)
        for same in [true,false] {
            let restored = Probe()
            let job = try XCTUnwrap(JSONDecoder().decode([String:Date].self,from:Data(contentsOf:url)).first)
            restored.center.pending[leave] = job.value
            restored.center.metadata[leave] = [LeaveReminderContract.keyTracking:job.key]
            let current = same ? row : TrackedFlight(id:"new",userId:"b",flightId:id)
            restored.owner = current.userId
            restored.rows = [current]
            repo.tracked = [TrackedFlightDetails(tracking:current,flight:flight())]
            restored.drives.set(AirportDrive(flight:flight(),seconds:1800),for:flight(),now:restored.now)
            for _ in 1...2 { await restored.resync(flights:repo) }
            XCTAssertEqual(restored.drives.flightIds.contains(id),same)
            XCTAssertEqual(restored.center.pending[leave] != nil,same,"Old notification must not seed another account")
        }
    }

    func testPartialCacheDoesNotRecreateMissingRequest() async {
        let p = Probe(), repo = FakeFlights()
        p.rows = [TrackedFlight(id:"row",userId:"a",flightId:id)]
        p.drives.set(AirportDrive(flight:flight(),seconds:1200),for:flight(),now:p.now)
        await p.resync(flights:repo)
        XCTAssertTrue(p.center.pending.isEmpty)
        XCTAssertEqual(p.drives.flightIds,[id])
    }

    func testConcurrentResyncAndFailure() async throws {
        let p = Probe(), repo = FakeFlights()
        let row = TrackedFlight(id:"row",userId:"a",flightId:id)
        var f = flight()
        p.rows = [row]
        p.center.pending[leave] = p.now
        repo.tracked = [TrackedFlightDetails(tracking:row,flight:f)]
        p.center.blockNext = true
        let first = Task { await p.resync(flights:repo) }
        for _ in 0..<1000 where p.center.paused == nil { await Task.yield() }
        guard p.center.paused != nil else { return XCTFail("Notification add never reached") }
        f.estDep = f.schedDep?.addingTimeInterval(3600)
        repo.tracked = [TrackedFlightDetails(tracking:row,flight:f)]
        let newer = Task { await p.resync(flights:repo) }
        for _ in 1...10 { await Task.yield() }
        p.center.paused?.resume()
        await first.value
        await newer.value
        let due = try XCTUnwrap(p.center.pending[leave])
        await p.resync(flights:repo)
        XCTAssertEqual(p.center.pending[leave], due,"older write must not win")
        p.allowed = false
        f.estDep = f.schedDep?.addingTimeInterval(7200)
        repo.tracked = [TrackedFlightDetails(tracking:row,flight:f)]
        await p.resync(flights:repo)
        XCTAssertNil(p.center.pending[leave],"failed replacement left obsolete alert")
        p.allowed = true
        await p.resync(flights:repo)
        XCTAssertNotNil(p.center.pending[leave])
    }

    func testAccountChangeDuringSuspendedAddOrRetry() async {
        for fail in [false,true] {
            let p = Probe(), repo = FakeFlights()
            let row = TrackedFlight(id:"old",userId:"a",flightId:id)
            p.rows = [row]
            p.center.pending[leave] = p.now
            repo.tracked = [TrackedFlightDetails(tracking:row,flight:flight())]
            p.allowed = !fail
            p.center.blockNext = true
            let first = Task { await p.resync(flights:repo) }
            for _ in 0..<1000 where p.center.paused == nil { await Task.yield() }
            guard let paused = p.center.paused else { return XCTFail("Notification add never reached") }
            p.owner = "b"
            p.rows = [TrackedFlight(id:"new",userId:"b",flightId:id)]
            paused.resume()
            await first.value
            XCTAssertNil(p.center.pending[leave])
            p.allowed = true
            repo.tracked = [TrackedFlightDetails(tracking:p.rows[0],flight:flight())]
            await p.resync(flights:repo)
            XCTAssertNil(p.center.pending[leave])
        }
    }

    func testDetailCacheGapThenUntrack() async {
        let p = Probe()
        p.rows = [TrackedFlight(id:"row",userId:"a",flightId:id)]
        let model = WhenToLeaveModel(flightId:id,scheduler:p,health:nil,clock:ManualClock(p.now))
        await model.update(flight:flight(),pro:true)
        await model.setDrive(AirportDrive(flight:flight(),seconds:1200))
        let before = p.center.pending
        XCTAssertEqual(before.count,1)
        await model.update(flight:nil,pro:true)
        XCTAssertEqual(model.state,.hidden)
        XCTAssertEqual(p.center.pending,before)
        XCTAssertEqual(p.drives.flightIds,[id])
        p.rows = []
        await model.update(flight:nil,pro:true)
        XCTAssertTrue(p.center.pending.isEmpty)
        XCTAssertTrue(p.drives.flightIds.isEmpty)
    }

    func testMissingArchivedCancelledAndAccountReset() async {
        for mode in ["missing","archived","cancelled","account"] {
            let p = Probe(), repo = FakeFlights()
            var f = flight()
            var row = TrackedFlight(id:"row",userId:"a",flightId:id)
            p.drives.set(AirportDrive(flight:f,seconds:1200),for:f,now:p.now)
            p.center.pending = [leave:p.now,"invalid:leave":p.now,"gate":p.now]
            p.center.delivered = [leave]
            if mode=="archived" { row.archivedAt = p.now }
            if mode=="cancelled" { f.status = .cancelled }
            if mode != "missing" { p.rows = [row]; repo.tracked = [TrackedFlightDetails(tracking:row,flight:f)] }
            if mode=="account" { p.drives.clear(); await p.cancelAllLeaveReminders() }
            else { await p.resync(flights:repo) }
            XCTAssertEqual(p.center.pending,["invalid:leave":p.now,"gate":p.now],mode)
            XCTAssertEqual(p.center.delivered,[leave])
            XCTAssertTrue(p.drives.flightIds.isEmpty,mode)
        }
    }
}
