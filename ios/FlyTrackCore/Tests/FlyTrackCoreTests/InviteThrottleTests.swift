import Foundation
import XCTest
@testable import FlyTrackCore

final class InviteThrottleTests: XCTestCase {
    func testRateLimitIsDistinctFromFriendAndFamilyCapacity() {
        XCTAssertEqual(acceptInviteError(code: "PT429", message: "invite_rate_limited"), .rateLimited)
        XCTAssertEqual(acceptInviteError(code: nil, message: "invite_rate_limited"), .rateLimited)
        XCTAssertEqual(familyError(code: "PT429", message: "invite_rate_limited"), .rateLimited)
        XCTAssertEqual(acceptInviteError(code: "P0001", message: "friend_limit"), .friendLimit)
        XCTAssertEqual(familyError(code: "P0001", message: "family_full"), .full)
        XCTAssertEqual(acceptInviteError(code: "PT503", message: "invite_temporarily_unavailable"), .failed("invite_temporarily_unavailable"))
    }

    func testRefusalCannotParseAsAcceptedMembership() {
        let rate = Data(#"{"code":"PT429","message":"invite_rate_limited","details":null,"hint":null}"#.utf8)
        XCTAssertNil(parseAcceptedFriend(rate))
        XCTAssertNil(parseJoinedFamily(rate))
        XCTAssertEqual(acceptInviteResult(RemoteResult<AcceptedFriend>.refused(code: "PT429", message: "invite_rate_limited")), .rateLimited)
    }

    @MainActor
    func testRateLimitedAcceptNeverPublishesSuccess() async {
        let repo = FakeFriends()
        repo.acceptResult = .rateLimited
        let model = AcceptInviteModel(repository: repo)
        model.setInput("ABCD2345")
        await model.submit()
        XCTAssertEqual(model.state.error, .rateLimited)
        XCTAssertNil(model.state.accepted)
        XCTAssertFalse(model.state.isSubmitting)
    }
}
