import Foundation
import XCTest
@testable import FlyTrackCore

@MainActor final class SavedManagementTests: XCTestCase {
    private let row = TrackedFlight(id:"saved",userId:"a",flightId:"f",source:.manual,notifyPrefs:[.delay:false])
    private let screen = UUID()
    private func target(_ gate: FirstSaveAlerts, owner:String = "a", rows:[TrackedFlight]? = nil) -> SavedAlertTarget? {
        SavedAlertTarget(session:.signedIn(userId:owner,isAnonymous:false,email:nil),
                         verifiedOwner:owner,flight:"f",rows:rows ?? [row],epoch:gate.managementEpoch,screen:screen)
    }

    func testRestartAndRestorationNeverIssueReceipt() async throws {
        var archived = row
        archived.archivedAt = Date(timeIntervalSince1970: 50)
        for scenario in ["saved","restored","lost response"] {
            let gate = FirstSaveAlerts()
            XCTAssertNil(target(gate,rows:[archived]))
            var restored = archived
            restored.archivedAt = nil
            let rows = [scenario == "restored" ? restored : row]
            let item = try XCTUnwrap(target(gate,rows:rows))
            XCTAssertNil(gate.receipt)
            var events = [String]()
            let enable = {
                await gate.enableManaged(item,current:{ self.target(gate,rows:rows) },priorChoice:{ false },
                    read:{ .notDetermined },persist:{ events.append("attempt") },request:{ events.append("request") })
            }
            XCTAssertTrue(events.isEmpty)
            await enable()
            await enable()
            XCTAssertEqual(events,["attempt","request"])
            XCTAssertNil(gate.receipt)
            XCTAssertEqual(rows,[row])
        }
    }

    func testDenialPriorChoiceAndStaleCallbacks() async throws {
        for mode in ["denied","authorized","provisional","asked","switch","ABA","background","removed","sheet","changed while reading"] {
            let gate = FirstSaveAlerts()
            let item = try XCTUnwrap(target(gate))
            var current: SavedAlertTarget? = item
            var prior = mode == "asked"
            await gate.enableManaged(item,current:{ current },priorChoice:{ prior },read:{
                await Task.yield()
                switch mode {
                case "denied": return .denied
                case "authorized": return .authorized
                case "provisional": return .provisional
                case "switch": current = self.target(gate,owner:"b")
                case "ABA","background": gate.invalidate()
                case "removed","sheet": current = nil
                case "changed while reading": prior = true
                default: XCTFail(mode)
                }
                return .notDetermined
            },persist:{ XCTFail(mode) },request:{ XCTFail(mode) })
            XCTAssertNil(gate.receipt)
        }
    }

    func testBusyAndOwnerGuards() async throws {
        let gate = FirstSaveAlerts()
        XCTAssertNil(target(gate,rows:[row,row]))
        XCTAssertNil(target(gate,owner:"b"))
        XCTAssertNil(target(gate,rows:[]))
        let item = try XCTUnwrap(target(gate))
        var count = 0
        await gate.enableManaged(item,current:{ item },priorChoice:{ false },read:{
            await gate.enableManaged(item,current:{ item },priorChoice:{ false },read:{ .notDetermined },
                                     persist:{ XCTFail() },request:{ XCTFail() })
            let nested = await gate.pickup { XCTFail(); return true }
            XCTAssertFalse(nested)
            return .notDetermined
        },persist:{ count += 1 },request:{ count += 1 })
        XCTAssertEqual(count,2)
    }
}
