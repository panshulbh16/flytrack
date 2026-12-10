import Foundation
import XCTest
@testable import FlyTrackCore

final class FlightNudgeScenarioTests: XCTestCase {
    private let today = LocalDate(year: 2031, month: 12, day: 8)
    private let flightDay = LocalDate(year: 2031, month: 12, day: 12)
    private let departure = Date(timeIntervalSince1970: 1_797_050_200)
    private let flightID = "cb74b419-5afa-45f7-9a5c-7ee836fa9ae1"
    private let checkin = "https://airline.example/check-in"

    private func suggestion(_ flight: String = "6E 552", date: LocalDate? = nil,
                            status: GmailSuggestionStatus = .pending, time: Int64 = 1) -> GmailSuggestion {
        let day = date ?? flightDay
        return GmailSuggestion(id: GmailSuggestions.suggestionId(flightCompact: GmailSuggestions.compact(flight), date: day),
                               messageId: "mail-\(time)", flight: flight, date: day, fromIata: "PNQ", toIata: "GOI",
                               pnr: nil, subject: "Flight booking", status: status, foundAt: time)
    }

    private func finds(_ ticketText: String, subject: String = "Booking confirmed") -> [GmailSuggestion] {
        GmailSuggestions.fromTicket(parseTicketText(ticketText, today: today), messageId: "synthetic",
                                    subject: subject, today: today, foundAt: 1)
    }

    private func flight(_ id: String, _ from: String, _ to: String, date: LocalDate? = nil) -> Flight {
        Flight(id: id, carrierIata: "6E", flightNumber: "552", flightDate: date ?? flightDay, depIata: from, arrIata: to)
    }

    private func leg(_ id: String, _ from: String, _ to: String, _ start: Double, _ end: Double,
                     owner: String = "traveller", pnr: String? = nil) -> TrackedFlightDetails {
        var item = flight(id, from, to)
        item.schedDep = departure.addingTimeInterval(start)
        item.schedArr = departure.addingTimeInterval(end)
        var tracking = TrackedFlight(id: "tracking-\(id)", userId: owner, flightId: id)
        tracking.pnr = pnr
        return TrackedFlightDetails(tracking: tracking, flight: item)
    }

    private func uber(_ lat: Double, _ lon: Double, name: String = "Example International Airport") -> URL? {
        airportUberURL(Airport(iata: "PNQ", name: name, city: "Pune", tz: "Asia/Kolkata", lat: lat, lon: lon))
    }

    private func query(_ url: URL?, _ key: String) -> String? {
        url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == key }?.value
    }

    private func calendar(_ events: [CalendarEvent], tracked: [Flight] = []) -> CalendarFinds {
        let pune = CatalogAirport(iata: "PNQ", name: "Pune Airport", city: "Pune", country: "IN", lat: 13.2, lon: 77.7, tz: "Asia/Kolkata")
        let goa = CatalogAirport(iata: "GOI", name: "Goa Airport", city: "Goa", country: "IN", lat: 28.4, lon: 79.4, tz: "Asia/Kolkata")
        let parser = CalendarFlightParser(catalog: AirportList([pune, goa]))
        return buildCalendarFinds(events.flatMap(parser.candidates), trackedUpcoming: tracked, known: .empty, today: today)
    }

    private func event(_ id: String, _ date: String, title: String = "Flight 6E 552 PNQ → GOI",
                       type: String? = nil, status: String? = nil) -> CalendarEvent {
        CalendarEvent(id: id, summary: title, start: CalendarEventTime(dateTime: "\(date)T10:20:00+05:30"),
                      end: CalendarEventTime(dateTime: "\(date)T13:20:00+05:30"), status: status, eventType: type)
    }

    private func invite(_ input: String) throws -> String? {
        inviteCode(fromURL: try XCTUnwrap(URL(string: input)))
    }

    // MARK: - Account and first launch

    func testGuestSignOutWarnsAboutLocalFlights() {
        XCTAssertEqual(signOutWarning(.anonymous(userId: "guest")), .guestLosesFlights)
    }

    func testCloudAccountWithoutEmailKeepsTrackedFlights() {
        XCTAssertEqual(signOutWarning(.google(email: nil)), .linkedKeepsFlights)
    }

    func testMailboxCaseDifferencePreservesTheGrantedSession() {
        XCTAssertEqual(GmailAccount.silentResult(.granted("fixture"), restoredEmail: "P@Example.com", storedEmail: "p@example.com"), .granted("fixture"))
    }

    func testSwitchedGoogleAccountRequiresNewConsent() {
        XCTAssertEqual(GmailAccount.silentResult(.granted("fixture"), restoredEmail: "b@example.com", storedEmail: "a@example.com"), .needsUser)
    }

    func testSignOutDuringRestoreCannotReconnectTheMailbox() {
        XCTAssertEqual(GmailAccount.silentResult(.granted("fixture"), restoredEmail: "a@example.com", storedEmail: nil), .needsUser)
    }

    func testOfflineAuthRestoreStaysRetryable() {
        XCTAssertEqual(GmailAccount.silentResult(.offline, restoredEmail: nil, storedEmail: "a@example.com"), .offline)
    }

    func testFirstLaunchWaitsForTheLocalFlightCache() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: nil, openedFromLink: false), .wait)
    }

    func testFreshInstallShowsTourAfterAnEmptyCacheLoads() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 0, openedFromLink: false), .show)
    }

    func testNotificationLaunchDoesNotInterruptWithOnboarding() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 0, openedFromLink: true), .none)
    }

    func testRestoredFlightsSkipFirstRunTour() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 1, openedFromLink: false), .markSeenSilently)
    }


    // MARK: - Gmail booking import

    func testTicketWithDurationImportsOnlyTheIndigoFlight() {
        let result = finds("6E - 552 | Economy\n12 Dec 2031\n2h 50m\nPNQ → GOI")
        XCTAssertEqual(result.map(\.flight), ["6E 552"])
        XCTAssertEqual(result.first?.toIata, "GOI")
    }

    func testWrittenCancellationWithAValidItineraryIsExcluded() {
        XCTAssertTrue(finds("6E 552 PNQ → GOI on 12 Dec 2031", subject: "Booking cancellation confirmed").isEmpty)
    }

    func testRefundEmailWithOriginalTicketAttachedIsExcluded() {
        XCTAssertTrue(finds("AI 101 DEL → BOM on 12 Dec 2031", subject: "Refund for your trip").isEmpty)
    }

    func testPastLegInATicketIsNotOffered() {
        XCTAssertTrue(finds("6E 552 PNQ → GOI on 07 Dec 2031").isEmpty)
    }

    func testDepartureTodayIsStillImportable() {
        XCTAssertEqual(finds("6E 552 PNQ → GOI on 08 Dec 2031").first?.date, today)
    }

    func testDurationOnlyEmailProducesNoTrackableFlight() {
        XCTAssertTrue(finds("PNQ → GOI\n2h 50m\n12 Dec 2031").isEmpty)
    }

    func testDuplicateCopiesInOneTicketBecomeOneSuggestion() {
        let text = "6E 552 PNQ → GOI on 12 Dec 2031"
        XCTAssertEqual(finds(text + "\n" + text).count, 1)
    }

    func testUndatedBookingCannotBecomeAnUpcomingFlight() {
        XCTAssertTrue(finds("Booking confirmed: 6E 552 PNQ → GOI").isEmpty)
    }

    func testLeadingZerosAndSuffixSurviveTicketImport() {
        XCTAssertEqual(finds("AI 0017A DEL → BOM on 12 Dec 2031").first?.flight, "AI 17A")
    }

    func testNewYearBookingWithoutAYearUsesNextJanuary() {
        XCTAssertEqual(finds("6E 552 PNQ → GOI on 02 Jan").first?.date, LocalDate(year: 2032, month: 1, day: 2))
    }


    // MARK: - Gmail refresh and cached suggestions

    func testRestoredDurationCardDoesNotObscureTheTrackedFlight() {
        let key = TrackedKey(flightCompact: "6E552", date: flightDay)
        XCTAssertTrue(GmailSuggestions.visible([suggestion("2H 50M"), suggestion()], today: today, tracked: [key]).isEmpty)
    }

    func testSourceCopiesOfTheSameNewBookingKeepTheNewest() {
        let old = suggestion(time: 1), new = suggestion(time: 2)
        XCTAssertEqual(GmailSuggestions.newOnly([new, old], existingIds: [], tracked: []), [new])
    }

    func testManualRefreshHonorsAnExistingDismissal() {
        let dismissed = suggestion(status: .dismissed)
        XCTAssertTrue(GmailSuggestions.newOnly([suggestion()], existingIds: [dismissed.id], tracked: []).isEmpty)
    }

    func testAFlightTrackedOnAnotherDayStillAppears() {
        XCTAssertEqual(GmailSuggestions.visible([suggestion()], today: today, tracked: [TrackedKey(flightCompact: "6E552", date: today)]).count, 1)
    }

    func testAddedBookingCannotBeReopenedFromAnOldGmailAlert() {
        XCTAssertNil(GmailNotice.trackPrefill(suggestion(status: .added)))
    }

    func testDismissedBookingCannotBeReopenedFromAnOldGmailAlert() {
        XCTAssertNil(GmailNotice.trackPrefill(suggestion(status: .dismissed)))
    }

    func testStaleGmailAlertsCannotOpenMissingOrInvalidBookings() {
        XCTAssertNil(GmailNotice.trackPrefill(nil))
        XCTAssertNil(GmailNotice.trackPrefill(suggestion("2H 50M")))
    }

    func testPendingNoticeCarriesBothSourceAndSuggestionID() throws {
        let row = suggestion()
        let prefill = try XCTUnwrap(GmailNotice.trackPrefill(row))
        XCTAssertEqual(prefill.source, .gmail)
        XCTAssertEqual(prefill.gmailSuggestionId, row.id)
    }

    func testOfflineReconnectDoesNotStartBackgroundImports() {
        XCTAssertFalse(GmailNotice.autoCheckEnabled(importEnabled: true, accountEmail: "a@example.com", autoCheck: true, needsReconnect: true))
    }

    func testClockRollbackDoesNotSuppressFutureGmailChecks() {
        XCTAssertTrue(GmailNotice.appOpenCheckDue(lastCheck: 4_000, now: 3_000))
    }


    // MARK: - Calendar import and deduplication

    func testUpcomingEventGoesIntoUpcoming() {
        XCTAssertEqual(calendar([event("a", "2031-12-12")]).upcoming.map(\.flight), ["6E 552"])
    }

    func testYesterdayEventGoesIntoPast() {
        XCTAssertEqual(calendar([event("a", "2031-12-07")]).past.map(\.flight), ["6E 552"])
    }

    func testTodayEventDoesNotMoveIntoHistoryAtMidnight() {
        let result = calendar([event("a", "2031-12-08")])
        XCTAssertEqual(result.upcoming.first?.date, today)
        XCTAssertTrue(result.past.isEmpty)
    }

    func testSameFlightFromTwoCalendarsProducesOneRow() {
        XCTAssertEqual(calendar([event("work", "2031-12-12"), event("home", "2031-12-12")]).upcoming.count, 1)
    }

    func testReturnOnAnotherDayStaysSeparate() {
        XCTAssertEqual(calendar([event("out", "2031-12-12"), event("back", "2031-12-14", title: "Flight 6E 552 GOI → PNQ")]).upcoming.count, 2)
    }

    func testCancelledCalendarInvitationIsIgnored() {
        XCTAssertTrue(calendar([event("a", "2031-12-12", status: "cancelled")]).upcoming.isEmpty)
    }

    func testOutOfOfficeCalendarEventIsNotABooking() {
        XCTAssertTrue(calendar([event("a", "2031-12-12", type: "outOfOffice")]).upcoming.isEmpty)
    }

    func testBirthdayWithAirportTextIsNotABooking() {
        XCTAssertTrue(calendar([event("a", "2031-12-12", type: "birthday")]).upcoming.isEmpty)
    }

    func testCalendarSearchSelectsCorrectSegmentByDeparture() {
        let wrong = flight("wrong", "DEL", "GOI"), right = flight("right", "PNQ", "GOI")
        XCTAssertEqual(pickCalendarLeg([wrong, right], date: flightDay, fromIata: "PNQ", toIata: "GOI")?.id, right.id)
    }

    func testAmbiguousCalendarSearchRequiresManualSelection() {
        let first = flight("first", "PNQ", "GOI"), second = flight("second", "PNQ", "GOI")
        XCTAssertNil(pickCalendarLeg([first, second], date: flightDay, fromIata: "PNQ", toIata: "GOI"))
    }


    // MARK: - Family invite links and acceptance

    func testInviteLinkRoundTripsIntoTheAcceptScreen() throws {
        XCTAssertEqual(try invite(inviteLink(code: "QWER7892")), "QWER7892")
    }

    func testLowercaseCodeInAnExternalLinkIsNormalized() throws {
        XCTAssertEqual(try invite("flightnudge://friend?code=qwer7892"), "QWER7892")
    }

    func testSpacesInTheSharedCodeAreDecoded() throws {
        XCTAssertEqual(try invite("flightnudge://friend?code=QWER%207892"), "QWER7892")
    }

    func testOlderPathStyleInviteRemainsReadable() throws {
        XCTAssertEqual(try invite("flightnudge://friend/QWER-7892"), "QWER7892")
    }

    func testSubscriptionInviteDoesNotOpenFlightSharing() throws {
        XCTAssertNil(try invite("flightnudge://family?code=QWER7892"))
    }

    func testUnexpectedSchemeDoesNotClaimAnInvite() throws {
        XCTAssertNil(try invite("https://friend?code=QWER7892"))
    }

    func testIncompleteCodeDoesNotEnableAccept() {
        XCTAssertNil(normalizeInviteCode("QWER-789"))
    }

    func testAmbiguousCharactersCannotConnectAnAccount() {
        XCTAssertNil(normalizeInviteCode("QWER-0O1I"))
    }

    func testOwnCodeGivesAnActionableError() {
        XCTAssertEqual(acceptInviteError(code: "22023", message: "own_code"), .ownCode)
    }

    func testExistingFamilyConnectionCannotBeAddedTwice() {
        XCTAssertEqual(acceptInviteError(code: "23505", message: nil), .alreadyFriends)
    }


    // MARK: - Cab reminder timing

    func testShortCityDriveKeepsTheFourHourMinimum() {
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 12 * 60), departure.addingTimeInterval(-14_400))
    }

    func testFortyFiveMinuteDriveMeetsTheMinimumExactly() {
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 45 * 60), departure.addingTimeInterval(-14_400))
    }

    func testOneSecondAboveTheThresholdMovesTheReminderEarlier() {
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 2_701), departure.addingTimeInterval(-14_401))
    }

    func testFiftyFiveMinuteDriveIncludesPickupAndAirportTime() {
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 3_300), departure.addingTimeInterval(-15_000))
    }

    func testNinetyMinuteDriveSchedulesFourHoursFortyFiveMinutesEarly() {
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 5_400), departure.addingTimeInterval(-17_100))
    }

    func testRemoteAirportCanRequireMoreThanFiveHours() {
        XCTAssertEqual(airportCabReminderTime(departure: departure, driveSeconds: 3 * 3_600), departure.addingTimeInterval(-22_500))
    }

    func testAirlineRescheduleShiftsReminderByTheSameInterval() {
        let original = airportCabReminderTime(departure: departure, driveSeconds: 3_300)
        let delayed = airportCabReminderTime(departure: departure.addingTimeInterval(4_200), driveSeconds: 3_300)
        XCTAssertEqual(delayed.timeIntervalSince(original), 4_200)
    }

    func testMidnightDepartureNotifiesThePreviousDay() throws {
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2030-01-01T00:00:00Z"))
        XCTAssertEqual(ISO8601DateFormatter().string(from: airportCabReminderTime(departure: midnight, driveSeconds: 900)), "2029-12-31T20:00:00Z")
    }

    func testSameDepartureInstantGivesSameReminderAcrossOffsets() throws {
        let formatter = ISO8601DateFormatter()
        let local = try XCTUnwrap(formatter.date(from: "2030-12-12T10:20:00+05:30"))
        let utc = try XCTUnwrap(formatter.date(from: "2030-12-12T04:50:00Z"))
        XCTAssertEqual(airportCabReminderTime(departure: local, driveSeconds: 3_300), airportCabReminderTime(departure: utc, driveSeconds: 3_300))
    }

    func testUpdatedTrafficFromThirtyToSeventyFiveMinutesMovesReminderByThirty() {
        let early = airportCabReminderTime(departure: departure, driveSeconds: 30 * 60)
        let heavy = airportCabReminderTime(departure: departure, driveSeconds: 75 * 60)
        XCTAssertEqual(early.timeIntervalSince(heavy), 1_800)
    }


    // MARK: - Uber handoff

    func testAirportLinkOpensTheOfficialRideHost() {
        XCTAssertEqual(uber(13.2, 77.7)?.host, "m.uber.com")
        XCTAssertEqual(uber(13.2, 77.7)?.scheme, "https")
    }

    func testRideStartsAtTheUsersCurrentLocation() {
        XCTAssertEqual(query(uber(13.2, 77.7), "pickup"), "my_location")
    }

    func testRideHandoffIsOnlyARequestForOptions() {
        XCTAssertEqual(query(uber(13.2, 77.7), "action"), "setPickup")
    }

    func testAirportCoordinatesRemainInLatitudeLongitudeOrder() {
        let url = uber(13.2, 77.7)
        XCTAssertEqual(query(url, "dropoff[latitude]"), "13.2")
        XCTAssertEqual(query(url, "dropoff[longitude]"), "77.7")
    }

    func testSpecialCharactersInAirportNameRoundTrip() {
        let name = "Aéroport A & B / T2"
        XCTAssertEqual(query(uber(48.7, 2.4, name: name), "dropoff[nickname]"), name + " (PNQ)")
    }

    func testUnknownZeroCoordinatesCannotOpenAnOceanDropoff() {
        XCTAssertNil(uber(0, 0))
    }

    func testEquatorialAirportWithKnownLongitudeIsValid() {
        XCTAssertNotNil(uber(0, -78.49))
    }

    func testSouthernAndWesternCoordinatesRetainTheirSigns() {
        let url = uber(-34.8, -58.5)
        XCTAssertEqual(query(url, "dropoff[latitude]"), "-34.8")
        XCTAssertEqual(query(url, "dropoff[longitude]"), "-58.5")
    }

    func testInvalidLatitudeProducesNoRideLink() {
        XCTAssertNil(uber(90.01, 10))
    }

    func testMissingLongitudeCannotBecomeARideDestination() {
        XCTAssertNil(uber(12, .nan))
    }


    // MARK: - Notification routing and receipts

    func testBackgroundNotificationFinishesOnTheUIThreadAfterSuspension() async {
        let completed = await Task.detached {
            await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                finishNotificationOnMain({
                    await Task.yield()
                    return notificationTap(userInfo: ["kind": "test"])
                }, completion: { route in
                    MainActor.preconditionIsolated()
                    #if canImport(Darwin)
                    done.resume(returning: route == .ignore && Thread.isMainThread)
                    #else
                    done.resume(returning: route == .ignore)
                    #endif
                })
            }
        }.value
        XCTAssertTrue(completed)
    }

    func testGateAlertOpensTheReferencedFlight() {
        XCTAssertEqual(notificationTap(userInfo: ["flight_id": flightID, "event_type": "GATE_CHANGE"]), .openFlight(flightID))
    }

    func testUnrecognizedFlightReferenceDoesNotNavigate() {
        XCTAssertEqual(notificationTap(userInfo: ["flight_id": "unknown"]), .ignore)
    }

    func testValidFlightSurvivesAnUnavailableCheckinLink() {
        XCTAssertEqual(notificationTap(userInfo: ["flight_id": flightID, "checkin_url": ""]), .openFlight(flightID))
    }

    func testCheckinLinkRetainsFlightContext() throws {
        XCTAssertEqual(notificationTap(userInfo: ["flight_id": flightID, "checkin_url": checkin]), .checkin(url: try XCTUnwrap(URL(string: checkin)), flightId: flightID))
    }

    func testCheckinCanOpenWithoutAFlightIdentifier() throws {
        XCTAssertEqual(notificationTap(userInfo: ["checkin_url": checkin]), .checkin(url: try XCTUnwrap(URL(string: checkin)), flightId: nil))
    }

    func testInvalidCheckinLinkCannotOpenAnUnrelatedApp() {
        XCTAssertEqual(notificationTap(userInfo: ["checkin_url": "otherapp://checkin"]), .ignore)
    }

    func testRemoteTestWithNoEventIDCreatesNoReceipt() {
        XCTAssertTrue(pushAcks(for: [(nil, departure)], acked: AckedEvents()).isEmpty)
    }

    func testForegroundAndTapKeepTheEarlierDeliveryTime() {
        let acked = AckedEvents()
        let result = pushAcks(for: [("17", departure.addingTimeInterval(20)), ("17", departure)], acked: acked)
        XCTAssertEqual(result, [PushAckRequest(eventId: 17, receivedAt: departure)])
        XCTAssertTrue(pushAcks(for: [("17", departure)], acked: acked).isEmpty)
    }

    func testMalformedReceiptDoesNotDropOtherEventsInTheBatch() {
        let result = pushAcks(for: [("bad", departure), ("19", departure), ("0", departure)], acked: AckedEvents())
        XCTAssertEqual(result.map(\.eventId), [19])
    }


    // MARK: - Connecting flights

    func testConnectionIsRecognizedWithUnorderedInput() {
        let a = leg("a", "JFK", "LHR", 0, 600), b = leg("b", "LHR", "CDG", 900, 1_800)
        XCTAssertEqual(flightJourney(containing: "b", tracked: [b, a]).map(\.id), ["a", "b"])
    }

    func testDifferentTravellersCannotFormOneJourney() {
        let a = leg("a", "JFK", "LHR", 0, 600), b = leg("b", "LHR", "CDG", 900, 1_800, owner: "family")
        XCTAssertTrue(flightJourney(containing: "a", tracked: [a, b]).isEmpty)
    }

    func testDifferentBookingReferencesDoNotJoin() {
        let a = leg("a", "JFK", "LHR", 0, 600, pnr: "AA1234"), b = leg("b", "LHR", "CDG", 900, 1_800, pnr: "BB1234")
        XCTAssertTrue(flightJourney(containing: "b", tracked: [a, b]).isEmpty)
    }

    func testBookingReferenceCasingAndWhitespaceDoNotBreakAConnection() {
        let a = leg("a", "JFK", "LHR", 0, 600, pnr: " aa1234 "), b = leg("b", "LHR", "CDG", 900, 1_800, pnr: "AA1234")
        XCTAssertEqual(flightJourney(containing: "a", tracked: [a, b]).count, 2)
    }

    func testCancelledOnwardFlightCannotJoinAnItinerary() {
        let a = leg("a", "JFK", "LHR", 0, 600)
        var b = leg("b", "LHR", "CDG", 900, 1_800)
        b.flight.status = .cancelled
        XCTAssertTrue(flightJourney(containing: "a", tracked: [a, b]).isEmpty)
    }

    func testArchivedInboundFlightCannotJoinAnItinerary() {
        var a = leg("a", "JFK", "LHR", 0, 600)
        a.tracking.archivedAt = departure
        let b = leg("b", "LHR", "CDG", 900, 1_800)
        XCTAssertTrue(flightJourney(containing: "b", tracked: [a, b]).isEmpty)
    }

    func testFlightsAtDifferentLondonAirportsDoNotAutoConnect() {
        let a = leg("a", "JFK", "LHR", 0, 600), b = leg("b", "LGW", "CDG", 900, 1_800)
        XCTAssertTrue(flightJourney(containing: "a", tracked: [a, b]).isEmpty)
    }

    func testOverlappingTimetablesDoNotJoin() {
        let a = leg("a", "JFK", "LHR", 0, 600), b = leg("b", "LHR", "CDG", 500, 1_800)
        XCTAssertTrue(flightJourney(containing: "a", tracked: [a, b]).isEmpty)
    }

    func testTwentyFourHourStopIsTheLastAllowedConnection() {
        let a = leg("a", "JFK", "LHR", 0, 600), b = leg("b", "LHR", "CDG", 87_000, 88_000)
        XCTAssertEqual(flightJourney(containing: "a", tracked: [a, b]).count, 2)
    }

    func testLongStopoverIsASeparateJourney() {
        let a = leg("a", "JFK", "LHR", 0, 600), b = leg("b", "LHR", "CDG", 87_001, 88_000)
        XCTAssertTrue(flightJourney(containing: "a", tracked: [a, b]).isEmpty)
    }


    // MARK: - Calendar sharing, search and recovery

    func testAppleCalendarKeepsThePrivateFeedPath() {
        XCTAssertEqual(webcalURL(feedURL: "https://calendar.example/feed/sample.ics")?.absoluteString, "webcal://calendar.example/feed/sample.ics")
    }

    func testSubscriptionRejectsARelativeFeed() {
        XCTAssertNil(webcalURL(feedURL: "/feed/sample.ics"))
    }

    func testGoogleCalendarEncodesTheWholeFeedAsOneParameter() {
        let url = googleCalendarSubscribeURL(feedURL: "https://calendar.example/feed/sample.ics?a=1&b=2")
        XCTAssertEqual(query(url, "cid"), "webcal://calendar.example/feed/sample.ics?a=1&b=2")
    }

    func testFlightSearchAcceptsACopiedNonbreakingSpace() {
        XCTAssertEqual(parseFlightNumber("AI\u{00A0}0017A")?.display, "AI 17A")
    }

    func testHyphenatedCodeshareSearchKeepsTheOperatingSuffix() {
        XCTAssertEqual(parseFlightNumber("ba-0042b")?.display, "BA 42B")
    }

    func testPastedBookingReferenceIsNotAFlightDesignator() {
        XCTAssertNil(parseFlightNumber("ABC92X"))
    }

    func testTypingOnlyACarrierKeepsTheSearchIncomplete() {
        XCTAssertEqual(checkFlightInput("AI-"), .incomplete)
    }

    func testGmailServerOutageRemainsRetryable() {
        XCTAssertEqual(gmailFailure(status: 503, body: Data()), .rateLimited)
    }

    func testGmailPermissionRevocationRequiresReconnect() {
        let body = Data(#"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#.utf8)
        XCTAssertEqual(gmailFailure(status: 403, body: body), .accessLost)
    }

    func testExpiredMailboxTokenCanBeDistinguishedFromRateLimiting() {
        XCTAssertEqual(gmailFailure(status: 401, body: Data()), .unauthorized)
        XCTAssertEqual(gmailFailure(status: 429, body: Data()), .rateLimited)
    }

}
