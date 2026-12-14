# FlightNudge for iOS

FlightNudge (renamed from HeyGate / FlyTrack on 2026-12-01; bundle id `com.flightnudge.ios`, URL scheme `flightnudge://`, web `https://flightnudge.com`). This is the iOS app; the Xcode project, targets and Swift modules keep their internal `FlyTrack` names. Behaviour matches the Android app in `android/ARCHITECTURE.md`: anonymous sign-in, Google linking, add-flight, the flight list and detail, settings, ticket import, and a push tap that opens the flight.

The Mac this was written for is macOS 27.2.1 with Xcode 27.2 (build 27B52). That Xcode has the iOS 27 SDK and simulator runtimes 26.5 and 27.2. There is no Xcode on the Linux machine that produced this tree, so the app target was not compiled here. `ios/FlyTrackCore` was.

## Deployment target

| Setting | Value |
|---|---|
| SDK | iOS 27, the SDK that ships with Xcode 27.2 |
| Deployment target | iOS 26.0 |
| Swift language mode | 6 |
| Xcode project format | `xcode27_0` (pbxproj, generated) |
| Scheme | `FlyTrack` |

iOS 26.0 is the floor so the installed 26.5 simulator can launch the app. A deployment target of 27 would refuse that runtime. SwiftData, Observation, Photos-less document import, and time-sensitive notifications are all available on iOS 26. The project does not call any API that exists only in the iOS 27 SDK.

## Layout

```
ios/
  project.yml                 XcodeGen spec. The .xcodeproj is generated and gitignored.
  Config/Shared.xcconfig      committed defaults, optional #include of Secrets.xcconfig
  Config/Secrets.xcconfig.example
  FlyTrackCore/               Swift package. swift build / swift test on Linux.
  FlyTrack/                   SwiftUI app, SwiftData cache, supabase-swift, PDFKit, Vision, Firebase
  ShareExtension/             share sheet for PDF, images and text
  fastlane/Fastfile           archive lane. It does not upload.
  ARCHITECTURE.md             this file
```

`FlyTrackCore` holds models, the flight-number parser, the ticket parser, time-zone formatting, push payload mapping, launch routing, and the view-model state machines. Views in `FlyTrack/` are stateless aside from holding those models. The UI reads SwiftData. Network results are written into SwiftData and the models reload, the same way the Android UI reads Room.

Packages pinned in `project.yml`:

| Package | Version |
|---|---|
| supabase-swift | 2.55.7 |
| firebase-ios-sdk | 13.2.0 (FirebaseCore, FirebaseMessaging) |
| GoogleSignIn-iOS | 10.1.0 |
| purchases-ios-spm (RevenueCat) | 5.102.3 |

## P1 (docs/P1_CONTRACTS.md)

| Feature | Core (tested on Linux) | App |
|---|---|---|
| Billing | `Billing.swift`: contract names, `EntitlementRules` (server profile + CustomerInfo, trip pass = latest `flightnudge_trip_pass` + 7 days), `ProService`, `PaywallModel`, `PlanPricing` | `Billing.swift`: `RevenueCatBilling` (purchases-ios 5.x), `ProCenter`; `PaywallScreen.swift` |
| Trial flight | `UserProfile.trialFlightId`, `ProState.access(for:)`; the detail model refreshes the profile once while no trial is recorded (the server trigger grants it on the first add) | "Pro free for this flight / Is flight pe Pro free" badge on the detail screen; "Show on Lock Screen" (Live Activity) needs Pro or the trial flight |
| Share | `Share.swift`: `shareURL`, `shareMessage`, `whatsAppSendURL` | `LiveFlightSharing` (`create_flight_share`), WhatsApp when installed, else `UIActivityViewController` |
| Check-in | `Checkin.swift`: `checkinWindow`, `checkinCard`, `safeCheckinURL`, `notificationTap` | `LiveCheckinRules` (table cached 12 h in UserDefaults), card on the detail screen, `checkin_url` tap opens the airline page |
| Scan source | `TrackSource.scan` | `ScanScreen` adds with `source = scan` |
| Booking editor | `FlightDetailScreenModel` editor with cabin | sheet on the detail screen; PATCH writes `pnr`, `seat`, `cabin` (null clears) |

Billing setup:

* RevenueCat app user id = Supabase user id. `ProCenter.identifyAndReload()` runs at launch and on every auth user change: the first call configures the SDK with that id, later calls `logIn`.
* Purchase and restore end with `POST sync-entitlement` and a profile refresh. Pro shows immediately from CustomerInfo (optimistic) and is marked "Confirming…" until the profile agrees.
* `REVENUECAT_IOS_KEY` in `Secrets.xcconfig` (the public `appl_…` key) reaches Info.plist as `RevenueCatAPIKey`. Blank or a placeholder: `UnavailableBilling`, the paywall says "Pro coming soon", nothing crashes.
* App Store Connect: auto-renewing `flightnudge_pro_yearly` (₹4,999) and `flightnudge_pro_monthly` (₹499) in one subscription group, consumable `flightnudge_trip_pass` (₹99). Prices live only in App Store Connect; the app shows the offering's `localizedPriceString`.
* RevenueCat: offering `default` with packages `$rc_annual`, `$rc_monthly` and custom `trip_pass`. Attach only the two subscriptions to entitlement `pro`.
* Add the In-App Purchase capability on the `FlyTrack` app target before archiving.

`SHARE_BASE_URL` (Info.plist `ShareBaseURL`) defaults to `https://flightnudge.com/f/`. In an xcconfig `//` starts a comment, so URLs are written `https:/$()/host/path`; a value cut short falls back to the default. `LSApplicationQueriesSchemes` lists `whatsapp` so `canOpenURL` can see WhatsApp.

## P2 (docs/P2_CONTRACTS.md, wave 1)

| Feature | Core (XCTest in `P2Tests.swift`) | App |
|---|---|---|
| Offline estimate (section 5) | `Estimate.swift`: `GreatCircle`, `estimatePosition` (same algorithm as Android `core/estimate`, tested on the same `estimate_cases.json`), `Flight.position(now:)` (Live when the fix is < 20 min old, else Estimated; fresh data that says "not departed" keeps the plane at the gate, fresh data that says "in the air" past the planned arrival keeps it airborne, same rules as Android), `Flight.progressFix(now:)`; `FlightCard.progress` / `progressSource` / `progressArrival` | `FlightProgressLine` (bar, "Lands in …", Live/Estimated chip) on the flight row and the detail screen; the list and the detail re-render from the cache every minute, so airplane mode still moves the bar |
| Map (section 5) | `FlightMap.swift`: `Flight.mapModel(now:)` (flown/remaining split under the plane, state, bounds) | `FlightMapView.swift`: SwiftUI `Map`, `.standard(emphasis: .muted)` (= `.mutedStandard`), `MKGeodesicPolyline` route in #DF754E (flown solid, rest dashed), cream airport dots with an orange ring, SF `airplane` rotated to the bearing (no map rotation, so north stays up), Live/Estimated chip. Card on the detail screen, full-screen on tap. Offline: no tiles, but route, airports and the estimated plane still draw |
| Airport Health (section 1) | `AirportHealth.swift`: parser, `typedHeadline` (the server's fixed English sentences → localised text), `healthSides(phase)`, `presentWeather`, `loadAirportHealth`; `FlightDetailScreenModel(airportHealth:)` loads on open/refresh and again after 15 min | `LiveAirportHealth` (`get_airport_health`, 5 min cache); `AirportHealthCard` (level pill + headline for all, delays/cancellations/METAR line for Pro, upsell for free) |
| Passport + Year in Review (section 2) | `Passport.swift`: parser, `monthBars`, stat tiles, `shareCard` / `yearInReviewCard`, `PassportModel` (overview / year tabs, cached per tab) | `PassportScreen.swift` (now the "All stats" sections of the Route map, see Air Time below): by-month chart, highlights, lists, CO₂ estimate; share image via `ImageRenderer` (360 × 450 pt at 3×, Paper or Night palette) + `UIActivityViewController` |
| Quiet hours (section 3; alerts are English only, the old `alert_language` setting is gone) | `AlertPrefs.swift`: `AlertPrefs`, `alertPrefsPatch` (every change also writes `quiet_tz` = phone zone), `AlertPrefsModel` (optimistic; a refused save rolls back only itself, overlapping saves are kept) | `AlertPrefsSection` in Settings; `LiveAlertPrefs` reads/PATCHes the quiet-hours columns of `profiles` and never touches `alert_language` |
| Passive alerts (section 3) | `PushContract.keyQuiet` / `channelQuiet`; `parseIncomingPush` marks an info alert quiet on `quiet = "1"` or APNs `interruption-level: passive`; critical alerts are never quiet | Foreground: a passive alert is listed without banner or sound; alerts the app posts itself use `.passive` and no sound |
| Delivery receipts (section 3) | `PushAck.swift`: `parsePushEventId`, `PushAckRequest` (`{event_id, received_at}`), `AckedEvents` (once per event), `pushAcks` | `PushReceipts` + `LivePushAck` (`POST ack-push`, failures ignored). Acked on `willPresent`, on open (with the delivery time), when the app posts an alert itself, and on every foreground for alerts from the last 24 h still in Notification Center (stamped with `UNNotification.date`, i.e. when iOS delivered them) |
| New alert types | `AlertType.fogAlert` / `.divertedDest` (both critical), `AlertGroup.weather` (FOG_ALERT), DIVERTED_DEST in `.disruption`, tag group `diverted` | "Fog and low visibility" toggle |

## P2 wave 2 (docs/P2_WAVE2_CONTRACTS.md)

| Feature | Core (XCTest in `Wave2Tests.swift`) | App |
|---|---|---|
| Friends (section 1) | `Friends.swift`: invite codes (`normalizeInviteCode`, `extractInviteCode`, `formatInviteCode`, `inviteInput`, `flightnudge://friend?code=` links; `invite_code_cases.json`), parsers for `my_friends` / `friends_flights` (`flight_public_json` → `Flight`) / `accept_friend_invite`, `acceptInviteError` (P0002 / 22023 / 23505 / P0001), `FriendsModel`, `AcceptInviteModel`, `FriendsFlightsModel`, `ShareWithFriendsModel`; friend alerts in `Push.swift` (`PushAlert.isFriend` / `friendName`; only CANCELLED / DIVERTED / DIVERTED_DEST are time-sensitive for friends, as `friend-alerts.ts`) | `FriendsScreen.swift` (invite on WhatsApp / share sheet; "Copy my code" gets the open code, copies it and shows only a "Code copied" pop-up; friends' flights, friends with an alert switch and remove), `AcceptInviteScreen` (8 code boxes over one text field, Paste, connects as soon as 8 valid characters are typed or pasted; a code from `flightnudge://friend?code=…` only fills the boxes), toolbar `person.2` button and Settings row; `LiveFriends`; "Friends can see this flight" switch on the detail screen (`user_flights.share_with_friends`). A tap on a friend's flight or friend alert opens the normal detail screen read-only (`can_read_flight` lets `flight_view` return it) |
| Email forwarding (section 2) | `isForwardingAddress`, `TrackSource.email`, `IncomingPush.imported` (`kind = "import"`) | `ForwardingScreen` (Settings → Import by email): address, copy, share, Pro note; `LiveForwarding`. An import push refreshes the flight list |
| Calendar (section 3) | `CalendarLinks.swift`: `isFeedURL`, `webcalURL`, `googleCalendarSubscribeURL`, `calendarEvent(for:)` (same SUMMARY as the feed, departure + 2 h when the arrival is unknown) | "Add to calendar" on the detail screen: `EKEventEditViewController` (EventKitUI, out of process, so no calendar permission is asked); Settings → Calendar: subscribe in Apple Calendar (`webcal://`), Google Calendar, copy link, reset link (`rotate_calendar_token`). The feed URL is only created when the user taps one of them |
| Forecast (section 4) | `Forecast.swift`: `parseFlightForecast`, `forecastCardState` (times at the arrival airport, minutes against schedule), `FlightForecastModel` (asks again only when est/act departure or est arrival change; errors keep the earlier answer) | `ForecastCardView` / Pro teaser on the detail screen; `LiveForecast` |
| When to leave (section 5) | `LeaveBy.swift`: `LeaveRules`, `leaveBy`, `isPeakHour`, `leavePlan`, `AirportHealth.slowsDeparture`, directions links, `whenToLeaveState`, `reminderAction`, `replanReminder`, `WhenToLeaveModel`; tested on Android's `leave_by_cases.json` (copied unchanged) | `WhenToLeaveCardView` (leave-by time, reasons, travel-time stepper remembered per airport in UserDefaults, Apple Maps / Google Maps); `LocalLeaveReminders`: a time-sensitive local notification `<flightId>:leave` at `leaveBy − 15 min` |

iOS cannot re-check a reminder when it fires (Android's WorkManager job does). Instead `AppShell.resyncLeaveReminders()` re-plans every pending reminder from the cache after each push and whenever the app comes to the foreground, so a delay moves it and a cancellation removes it. The fog flag travels in the pending request because Airport Health is not asked from there. Without Pro the resync leaves a reminder alone; the detail screen cancels it once it knows the Pro state.

Not done here: a Notification Service Extension. It would ack the moment an alert lands even when the app is never opened, but it needs the user's JWT in a shared keychain group; the foreground sweep stamps the true delivery time instead, so only alerts the user never opens and clears before opening the app go unacknowledged.

## P3 flight intelligence and widgets (docs/P3_CONTRACTS.md)

| Feature | Core (XCTest in `P3IntelTests.swift`, `WidgetSnapshotTests.swift`) | App |
|---|---|---|
| New alert types (section C) | `AlertType` gains `gateClosed`, `takeoff`, `atGate` (info), `aircraftSwap`, `connectionAtRisk` (Pro, critical), in EVENT_TYPES order; `alertTagGroup` follows notify.ts (GATE_CLOSED → boarding, TAKEOFF → departed, CONNECTION_AT_RISK → connection); `AlertGroup.boarding` / `.takeoffAndLanding` take the milestones, new groups `.aircraftSwap`, `.connections` (Pro) | toggles "Aircraft swap (Pro)", "Connection at risk (Pro)" |
| Block times + aircraft (A2, A5, section E) | `Flight.depOffblockAt` / `depRunwayAt` / `arrRunwayAt` / `arrOnblockAt` / `aircraftIcaoType` / `aircraftAgeYears` from `flight_view`, the cache JSON and the sync push (`ofb`, `rwd`, `rwa`, `onb`; a payload without a key keeps the cache) | `WireFlight` reads the new columns |
| Timeline (A2) | `Timeline.swift`: `parseFlightTimeline`, `timelineRows` (times in the airport of each milestone, Pro detail as typed `TimelineNote`s), `localTimeline` (offline fallback from the cached row, same state rules as the server) | `TimelineCardView` on the detail screen |
| Prediction (B1) | `Intel.swift`: `parseDelayPrediction`, `delayPredictionCard`, `Flight.wantsDelayPrediction` (72 h window); labels in English (`p_lang` is always `en`) | `DelayPredictionCardView` ("Prediction", never "forecast"); teaser for free users inside the window |
| Gate prediction (B2) | `parseGatePrediction` (`count` of `samples`), `Flight.wantsGatePrediction` (no real gate yet) | "Usually gate 42B (7 of 9)" |
| Taxi times (B3) | `parseTaxiStats`, `taxiCard` (≥ 5 samples) | "Usually from gate to take-off at DEL: 18 min" |
| Aircraft (A5) | `aircraftCard` (type for everyone, age + swap history for Pro), `parseAircraftSwaps` (AIRCRAFT_SWAP rows of `flight_events`) | `AircraftCardView` |
| Connections (B4) | `parseConnections`, `ConnectionRisk` (contract rules), `ConnectionsModel` | per-flight cards on the detail screen, `ConnectionsScreen` (`Route.connections`) |
| Airport trends (B7) | `parseAirportTrends`, `AirportTrends.worstHour`, `AirportTrendsModel` (1–90 days) | `AirportTrendsScreen` (`Route.airportTrends(iata)`, Swift Charts by hour and by day) |
| Widgets (A4) | `WidgetSnapshot.swift`: `WidgetContract` (`group.com.flightnudge.app`, key `widget_snapshot_v1`, kind `FlyTrackWidget`), `widgetSnapshot`, `widgetFlight` (current, else next; a landed flight stays 1 h), `widgetDisplay`, `widgetMilestones` / `widgetEntryDates` (entries at boarding, departure, arrival and roll-over), codec | `WidgetPublisher` writes the snapshot after every sync (`LiveFlightRepository.onCacheChanged`: refresh, sync push, track, untrack, archive) and reloads only when it changed; cleared on sign-out. Extension `FlyTrackWidget/` (small, medium, accessoryRectangular, accessoryInline), shares `Theme.swift` |

`FlightIntelModel` drives the detail block: the timeline is asked once the screen knows whether the user is Pro for the flight (the offline timeline shows until then), and again only when a field it depends on or the Pro access changes, the prediction at most every 15 min (the server cache), connections every 5 min, gate / taxi / swaps once. `pro_required` (42501) turns a card into the teaser; other errors keep the earlier answer. Crew mode (B12) hides the teasers, the age hint and the links that only lead to a teaser.

The widget uses the same App Group `group.com.flightnudge.app` as the share extension (one group for the app and every extension). Register it in the developer portal for the app and the widget (`$(FLYTRACK_BUNDLE_ID).widget`) before archiving.

## P3 search, social and Apple Watch (docs/P3_CONTRACTS.md)

| Feature | Core (XCTest in `P3SearchSocialTests.swift`) | App |
|---|---|---|
| Pro tiers (docs/PRO_TIERS.md; supersedes A1) | `UserProfile.freeTrackingLimit` = 5 active flights / `proTrackingLimit` = 300 anti-abuse cap; `trackingLimitProblem(hint:profile:now:)` reads the server's `free_limit` / `abuse_cap` hint; `TrackingQuota` (`tracking_quota()`) stops calendar Track all at the free limit (`CalendarRowStatus.needsPro`, no search); `TrackSource.calendar` | The free limit is an upsell (accent colour, "See Pro plans"); the 300 cap only asks to archive; crew mode shows no Pro. Settings and the paywall name the free limit. A fresh Live Activity refused with `pro_required` is ended |
| Calendar import v2, "Find my flights" (free; docs/CALENDAR_IMPORT_V2_CONTRACTS.md) | `CalendarParser.swift`: Swift port of HeyTurbulence `calendar-parser.js` (same steps as Android's `CalendarFlightParser.kt`), tested on `Fixtures/calendar_events.json`, a byte-for-byte copy of Android's fixture; `AirportCatalog.swift`; `CalendarFinds.swift`: `buildCalendarFinds` (±365 days, upcoming / past, the "same flight" dedupe, confidence, tracked / in-Passport state), `pickCalendarLeg`; `CalendarBulk.swift`: `CalendarBulkRunner` (past to the logbook per 200, then up to 20 upcoming one at a time); `CalendarLogbook.swift` (`add_logbook_legs`, `delete_logbook_leg`, `my_logbook` JSON); `CalendarPickup.swift` (12 h auto-pickup, seen / dismissed / pending store); `CalendarImport.swift`: `CalendarImportModel` (no prompt before the tap, bulk run, finish teaser) | `DeviceCalendar` (EventKit full access, asked only on "Find my flights"; `NSCalendarsFullAccessUsageDescription`), `CalendarImportScreens.swift` (`Route.calendarImport` from the empty Flights screen, the one-time card, Re-fetch on My flights and Settings; results, progress, finish with haptic and count-up that honour Reduce Motion; banner; Settings section; Passport "Added from your calendar"), `CalendarImportServices.swift` (`LiveLogbook`, `UserDefaultsCalendarPickupStore`, `CalendarAutoPickup` on `scenePhase == .active`). Past flights never call the flight-data provider |
| Google Calendar as a second source (docs/superpowers/specs/2026-12-14-google-calendar-import-design.md; off in release builds, `GOOGLE_CALENDAR_IMPORT_ENABLED`) | `GoogleCalendar.swift`: `GoogleCalendarReader` (the account's main calendar, read-only), `CombinedCalendar` (iPhone + Google behind `DeviceCalendarReading`, so both scans read both), `calendarRefetchParts` | `GoogleSession.swift`: the only caller of GoogleSignIn, one call at a time, for FlightNudge sign-in, Gmail import and Google Calendar; `GoogleCalendarServices.swift`; `GoogleCalendarConnect` in `CalendarImportScreens.swift`. Before switching it on: docs/google-calendar-release-checklist.md |
| Route search (B5) | `RouteSearch.swift`: `RouteSearchQuery` (server rules), `RouteSearchWindow` (−2 / +30 days), `RouteSearchModel` (prefill from a calendar suggestion, swap, airline filter, results soonest first) | "By route" tab on Add flight: From / To boxes that list up to 6 matching airports of the bundled `airports.json` (a copy of Android's asset, `AirportList.search`) while typing, Today / Tomorrow / Other date chips, optional airline, `search-route` (2 search units), one card per departure with a Track pill |
| Past flights (B6) | `PastSearchWindow` (365 days back to tomorrow UTC), `AddFlightModel.setPastMode` / `PastFlightSearching` | "Already flew? Add a past flight" switch under Search flight; `search-flight` with `mode: "past"`; insert with `source = manual`, `archived_at = now()` |
| Compare Passports (B10) | `SocialP3.swift`: `parseFriendPassport`, `comparePassports`, `sharedCountries`, `FriendCompareModel`; `not_shared` (42501) is one typed state | "Compare Passports" on each friend → `FriendCompareScreen` ("You vs Asha", overview / this year); Settings switch "Friends can compare Passports with me" |
| Crew mode (B12) | `ProfileFlags`, `ProfileFlagsModel` (optimistic, rolls back), `blockMinutes`, `Passport.blockMinutes` | Settings switch; cached per user (`P3Center.crewMode`). On: leave reminders cancelled, Pro upsells hidden (Settings, Passport, Airport Health, family), block time card on the detail screen, "Block hours" in Passport |
| Family sharing (B13) | `Family.swift`: `parseFamily` (`my_family`, SQL null = no family), `familyError`, `FamilyModel` (create invite, join, leave, remove); `FamilyGrant` + `EntitlementRules.resolve(…, family:)` (`ProSource.family`: a member has no Pro of their own in `profiles`) | `FamilyScreen` (`Route.family`, `flightnudge://family?code=…`); `FamilyGrantCache` keeps `my_family().pro_via_family` per user and feeds `ProService`, so members get Pro screens; "Pro via {owner}'s family" in Settings |
| Apple Watch (B9) | `WatchPayload.swift`: compact flight shape (same short keys as the sync push and Android's Wear payload), `watchPayload` (the widget's choice and order), codec, App Group storage | `WatchSender` (`WCSession.updateApplicationContext`, key `next_flight`, sent from `AppShell.publishWidgets` when it changed). Targets `FlyTrackWatch` (SwiftUI next-flight screen) and `FlyTrackWatchComplication` (WidgetKit rectangular, inline, circular, corner; timeline at the flight's milestones), both on `FlyTrackCore` (now also `.watchOS("26.0")`) |

The watch app and complication share `FlyTrackWatch/WatchWording.swift` and the App Group `group.com.flightnudge.app` (on the watch it only holds the last payload). Register `$(FLYTRACK_BUNDLE_ID).watchkitapp` and `….watchkitapp.widgets` with that group before archiving. The watch is embedded in the app's `Watch` folder; the `FlyTrackWatch` scheme runs it on a paired watch simulator.

## P4 radar, TripIt, Gift Pro, terminal maps (docs/P4_CONTRACTS.md)

| Feature | Core (XCTest in `P4Tests.swift`) | App |
|---|---|---|
| Radar (section 1, Pro) | `Radar.swift`: `RadarContract` (5 / 75 km, 10 s refresh, 60 s after `rate_limited`), `roundToRadarCell` (0.05°, also rounded on the phone before sending), `RadarRequest.queryItems`, `parseRadarResponse`, `radarFailure` (body first, then status), `radarRows` (ground mode keeps aircraft on the ground, nearest first; label = matched flight, else callsign, else registration), `RadarModel` (near me waits for the tap; `nextRefreshDelay` is nil when refreshing cannot help; `feed_error` keeps the planes on screen and retries; an unavailable or unlicensed feed is "Radar is coming soon", never an error), `CoarseLocating` | `RadarScreen` (`Route.radar(RadarTarget)`): SwiftUI `Map` with the radius circle and rotated `airplane` annotations labelled by callsign / flight, list with "Track". The refresh loop runs in `.task(id:)` keyed on `scenePhase == .active`, so it stops when the screen is gone or the app is in the background. `LiveRadar` (`GET functions/v1/radar` through `P4Functions`). `CoarseLocation`: `requestWhenInUseAuthorization` + `requestLocation`, `kCLLocationAccuracyReduced`, `NSLocationDefaultAccuracyReduced = true`. Entry points: "Planes at DEL" under the departure / arrival blocks of the detail screen (`P4AirportLinksView`), "Planes near this flight" while airborne (no permission needed), "Planes near me" in Settings and in the flight list's overflow menu |
| TripIt (section 2, Pro) | `TripIt.swift`: `parseTripItStatus`, `parseTripItSyncSummary`, `parseTripItAuthorizeURL` (https on www.tripit.com only), `tripItFailure`, `parseTripItCallback` (`flightnudge://tripit/callback?code=...`, legacy `/connected`, `/failed?error=...`), `TripItModel` (connect → sign-in sheet → callback code → `tripit-complete` as the signed-in user (`not_your_link` when another account started the link) → status, then asks the status twice more for the background first sync; sync now; disconnect; `tripit_revoked` → "Connect again"; `not_configured` disables the row) | `TripItRows` in Settings → "Radar and TripIt". `WebTripItAuthorizer`: `ASWebAuthenticationSession` with `.customScheme("flightnudge")`, not ephemeral. `LiveTripIt`: `tripit-connect` / `tripit-complete` / `tripit-sync` (429 `cooldown`) / `tripit-disconnect` (POST) and `tripit_status()`. An `flightnudge://tripit/...` link opened by the system goes through `P4Center.pendingTripItCallback` to Settings |
| Gift Pro (section 3) | `Gifts.swift`: `GiftProduct` (`flightnudge_gift_year` 365 d, `flightnudge_gift_trip` 7 d, never a trip pass), `normalizeGiftCode` / `giftCodeInput` / `extractGiftCode` (invite alphabet, `XXXX-XXXX-XXXX`), `giftRedeemLink` / `giftCode(fromURL:)` (`flightnudge://gift?code=`), `parseMyGifts`, `parseRedeemGift` / `redeemGiftError`, `GiftStore`, `GiftPurchaseModel` (buys, then polls `my_gifts()` for a new unused code of that product; "appears in My gifts in a minute" when the webhook is late), `RedeemGiftModel` (a short code is never sent, so it never spends one of the 10 attempts), `MyGiftsModel` | Paywall tab "Gift Pro" (`PaywallScreen(initialTab:)`, `Route.giftPro`): `GiftProTab`, `GiftCodeCard` (WhatsApp, share sheet, copy; the gift line + the redeem link). `RevenueCatBilling: GiftStore` fetches the two consumables by product id (`Purchases.products`, `purchase(product:)`), so they need no offering and no entitlement. `RedeemGiftScreen` (`Route.redeemGift`, also `flightnudge://gift?code=`) and `MyGiftsScreen` (`Route.myGifts`) in Settings → "Gifts". A redemption refreshes the profile and the Pro state |
| Terminal maps (section 4, Pro) | `TerminalMap.swift`: `parseTerminalMap` (the `data/terminal-maps` format: kind, ref, name, level, anchor, bounds), `gateKeys` / `matchGate` (ref, else name; "Gate 042B" = "42B", "T3-42B" = "42B"; the flight's terminal decides between reused numbers), `matchBeltArea`, `matchTerminal`, `terminalPOIs` / `filterPOIs` (every word in the name, category label or level; case and diacritics ignored), `TerminalMapRequest.departure` / `.arrival`, `TerminalMapModel` | `TerminalMapScreen` (`Route.terminalMap`): `TerminalMKMapView` (MKMapView; the bundled file decoded with `MKGeoJSONDecoder` into `MKPolygon` / `MKMultiPolygon` / `MKPolyline` overlays and gate / POI markers; the user's gate, belt area and terminal in the accent colour; Apple POIs hidden), "© OpenStreetMap contributors (ODbL)" on the map, POI list with search and category chips, "Terminal map not available yet" without a file. `BundledTerminalMaps` reads `Resources/TerminalMaps/{IATA}.geojson` (folder reference in project.yml); the detail screen only offers the map when the file is in the bundle |

`P4Center` (`AppShell.p4`) owns the services. P4 Edge Function calls go through `P4Functions` (URLSession with the session's access token and the anon key) because the screens need the `{ "error": ... }` body of non-2xx answers; RPCs use `Wave2Backend`.

## Air Time and the app shell (docs/AIR_TIME_SPEC.md)

"Air Time" is the stats and history feature (the old stats screen; internal names such as `Passport.swift`,
`my_passport` and `Route.passport` stay). No user-facing text uses the old name: `AirTimeTests.swift` guards the
five string catalogs and every string literal under `ios/FlyTrack`.

| Area | FlyTrackCore | App |
|---|---|---|
| Shell (section 1) | | `AppTabs.swift`: `AppTab`, the one shared `Route` switch (`AppDestinations`, every pushed screen hides the tab bar), `ProfileAvatar`, `ProfileMenuButton`. `RootView` is a `TabView` of `Tab`s (My flights, Friends, Air Time, and the search-role tab holding Add flight), one `NavigationStack` per tab; `AppShell.path` is a computed property over the current tab's stack, so `shell.path.append(...)` pushes where the user is. `AppShell.searchPushesAddFlight` switches between the two forms of spec 1.2 (false = the fallback: the Search tab is selected and shows Add flight) |
| Numbers (section 8.2) | `AirTime.swift`: `parseAirTime` (the migration 42 additions of `my_passport`, with the defaults for an older server), formatters (`airTimeText`, `lostTimeText`, `durationText`, `lostShare`, `earthLapsText`, `flagEmoji`, `routeArcs`, `barFraction`), `airTimeChips`, `AirTimeModel` (one kept answer per chip; a kept chip shows at once and refreshes; `invalidate()` after a calendar flight is removed or a past flight is added: the next visit asks again, and a request already running still shows its answer) | `LivePassport.airTime(year:)` (`P2Services.swift`); `AirTimeStore` lives on `AppShell`, shared by `AirTimeScreen.swift`, `FlightLogScreen.swift`, `RouteMapScreen.swift`, `DelayReportScreen.swift`; cards and chips in `AirTimeCards.swift` |
| Flight log (section 3) | `FlightLog.swift`: `parsePastFlights`, `flightLogSections`, `nextSort`, `FlightLogModel` (pages of 50, search after 0.3 s, a stale answer is dropped) | `LivePastFlights` (`AirTimeServices.swift`, `my_past_flights`); `FlightLogScreen.swift` (`.searchable`, sort chips, pinned group headers) |
| Monogram tiles (3.7) | `AirlineMonogram.swift`: curated colours, FNV-1a fallback, `airlineDisplayName` | `AirlineMonogramTile` |
| Route map (section 4) | | `RouteMapScreen.swift`: flat MapKit map (`MapPolyline` per arc, split at the antimeridian), countries and airports rows, stats block, and the "All stats" sections (`AirTimeAllStats` in `PassportScreen.swift`, with the Year in the air card) |
| Share image (2.9) | | `AirTimeShareCards.swift`: fixed dark `SharePalette`, `renderAirTimeCard` (`ImageRenderer`, 360 × 450 pt at 3×) |
| Profile (section 7) | `Initials.swift`: `cleanDisplayName`, `initials`, `EditProfileModel` | `EditProfileScreen.swift`, `LiveDisplayName` (an update of the caller's own `profiles.display_name`) |

Built after the MVP line (docs/LAUNCH_CORE_SPEC.md D): the globe (`AirTimeGlobe.swift`: `AirTimeGlobeCard` inline at
the top of the Air Time tab, its expand button opens `AirTimeGlobeScreen` as a `fullScreenCover`; MapKit imagery, geodesic `MapPolyline`s, no auto-spin, Reduce Motion sets
the camera directly), the Route map and Delay report share images (`renderRouteMapCard`, `renderDelayReportCard` in
`AirTimeShareCards.swift`, drawn on a `Canvas` from the bundled `Resources/land-110m.json`), and compact rows in the
Flight log (`@AppStorage("flightLogDensity")`). Pure parts in `AirTimeExtras.swift` (`effectiveDensity`,
`projectEquirect`, `ShareMap`, `parseLandRings`, `routeMapShareContent`, `delayShareContent`, `globeCentre`). Not
built yet: the step 12 extras.

## Launch core (docs/LAUNCH_CORE_SPEC.md)

| Area | FlyTrackCore | App |
|---|---|---|
| Paused lookups (A.9) | `ProviderBudget.swift`: `searchFailureResult` (`provider_budget` before the generic 5xx), `SearchResult.providerBudget`, `SearchUiState` / `RouteSearchUi.providerBudget`, `CalendarRowStatus.budget`; `ProviderStatusModel` (RPC `provider_status`, at most once per 10 minutes, failures ignored) | Add flight and route search show "Flight lookups are paused" with Try again; calendar import stops with the budget line; `ProviderStatus.swift` (`ProviderStatusStore` on `AppShell`, `ProviderStatusNotice` on My flights and flight detail); `LiveProviderStatus` (`Wave2Services.swift`) |
| Account deletion (B.5) | `AccountDeletion.swift`: `deleteConfirmMatches`, `deleteAccountOutcome`, `AccountDeletionService` (a 401 `unauthorized` is confirmed by a session refresh before the wipe), `DeleteAccountModel` | `AccountDeletionScreen.swift`: `LiveAccountDeletion` (Edge Function `delete-account`), `DeleteAccountScreen` (Settings → Account & plan → Delete account), `AppShell.finishAccountDeletion()` (the sign-out wipe plus preferences, reminders, notifications, Pro, widgets; back to My flights with a one-time toast) |
| Forwarding (C.9) | `Forwarding.swift`: `parseForwardingStatus`, `forwardingOutcome`, `isGmailConfirmLink`, `ForwardingModel` | `ForwardingScreen` (`Wave2Screens.swift`): free users see only the Pro teaser and How it works (no address); Pro: address card with Copy / Share, pending Gmail confirmation, Gmail steps, recent imports; `LiveForwarding` falls back to `my_forwarding_address` when `my_forwarding_status` is missing (PGRST202) |

## Language (English only)

English only since 2026-12-01: Hindi and Hinglish were removed, and there is no language setting.

* Code uses `String(localized:)` (or SwiftUI string literals); English text is the key. `SWIFT_EMIT_LOC_STRINGS` lets Xcode add new keys to the catalog on build.
* `FlyTrack/Localizable.xcstrings` holds every app key (`sourceLanguage` `en`, no other language); `FlightActivity/Localizable.xcstrings` holds the Live Activity's own keys (the extension is a separate bundle), and the widget, the watch app and its complication have theirs. Plurals use catalog plural variations, with substitutions where a string has two counts (`%lld hr %lld min`).
* Info.plist text (camera prompt, display name) is in `FlyTrack/en.lproj/InfoPlist.strings`; `CFBundleLocalizations` lists `en` only.
* Alerts are written by the server in English. The share texts (flight link, gift code, friend invite) are one English message each.
* The airport suggestions list the airports of the phone's region first (`deviceCountryName`), not a fixed country.
* `FriendlyCopyTests.testTheAppIsEnglishOnly` fails when a catalog gains another language.

## User-friendly pass (docs/UI_FRIENDLY_PASS.md)

* **Type**: the system font only (SF Pro through `Font.TextStyle`, so Dynamic Type works). `FlyFont.text(_:weight:)`, `statusWord`, `statusWordSmall`, `caption`; `FlyFont.sans` is a shim that ignores its size. Big numbers use `.numeralFont(_:weight:)` (`@ScaledMetric` relative to `.largeTitle`, tabular digits). No bundled fonts, no italic, captions in sentence case.
* **First-run tour**: `FirstRunTour.swift` in core (`tourDecision`, `tourPrimaryAction`, `tourShowsSkip`, `tourPages`), `FirstRunTourView` in the app, shown over `FlightsScreen` as a `fullScreenCover`. Flag `first_run_tour_seen` in `DeviceSettings` (`SettingsStore.firstRunTourSeen`). `AppShell.openedFromLink` holds the tour back on a launch from a link or a notification. The notification ask waits until the tour is closed.
* **Confirmations**: Stop tracking (detail), Sign out (`signOutWarning` picks the guest or Google message) and Disconnect Gmail ask first.
* **States**: `StateViews.swift` (`FlyStateView`, `FlyStateText.offline` / `.error`): what happened, what to do, one button.
* Tests: `UIFriendlyTests.swift` (tour decision, sign-out warning, copy guards over every `Localizable.xcstrings`, system-font guard over the app sources).

## Push

One backend path. FCM HTTP v1 already delivers to Android. The same message now includes an `apns` object, which FCM applies only when the token is an iOS app. Android still reads `android.notification.channel_id` and `tag`. Nothing in the Android block changed.

| Android | iOS |
|---|---|
| channel `flight_critical` | `aps.interruption-level = time-sensitive` |
| channel `flight_updates` | `aps.interruption-level = active` |
| channel `flight_quiet` (info alert in quiet hours, data `quiet = "1"`) | `aps.interruption-level = passive`, no `sound` |
| notification tag `<flightId>:<group>` | `apns-collapse-id` and `aps.thread-id` set to that same tag |
| data-only `sync`, collapse key `sync:<id>` | background push, `apns-push-type: background`, priority 5, collapse id `sync:<id>`, `content-available: 1` |

Priority 5 is what Apple accepts for a background content-available push. A priority-10 background push is throttled. The alert itself is the visible notification.

The app uses the Firebase iOS SDK so the token stored in `devices.fcm_token` is still an FCM token. Direct APNs would have meant a second sender, a key on the Edge Function, and a different token shape. The APNs auth key is uploaded to Firebase, not to this repo.

`devices.platform` now allows `ios`. `register_device` gained `p_platform text default 'android'`. The Android client keeps calling the five-argument form. Migration: `supabase/migrations/20261122000004_ios_devices.sql`.

If `GoogleService-Info.plist` is missing, the app never calls `FirebaseApp.configure()` or `Messaging.messaging()`. Settings shows that push is not configured.

Foreground alerts the app posts itself use the tag as the notification identifier, so a newer gate alert replaces the previous one. Time-sensitive requires the entitlement `com.apple.developer.usernotifications.time-sensitive`, which is in `FlyTrack.entitlements`.

## What was not compiled here

Everything that imports UIKit, SwiftUI, SwiftData, PDFKit, Vision, UserNotifications, Firebase or Google Sign-In:

* `ios/FlyTrack/` (the whole app target, including `Backend.swift`, `Services.swift`, `Screens.swift`, `Cache.swift`, `FlyTrackApp.swift`)
* `ios/ShareExtension/ShareViewController.swift`
* `ios/FlyTrackWidget/` (WidgetKit extension) and the P3 app files `IntelScreens.swift`, `IntelServices.swift`
* `ios/FlyTrackWatch/`, `ios/FlyTrackWatchComplication/` and the P3 app files `P3Services.swift`, `P3Screens.swift`, `RouteSearchViews.swift`, `WatchSync.swift`
* the P4 app files `P4Services.swift`, `P4Screens.swift` and the P4 edits in `Billing.swift`, `PaywallScreen.swift`, `Screens.swift`, `FlyTrackApp.swift`
* `ios/project.yml` (XcodeGen input; the project is generated on the Mac)

`ios/FlyTrackCore` was compiled and tested with Swift 6.4.3 on Linux up to P2. The P3 and P4 additions (calendar parser, route search, social, family, watch payload, intel, widget snapshot, radar, TripIt, gifts, terminal maps and their tests) were written without a Swift toolchain: run `swift test` in `ios/FlyTrackCore` on the Mac before shipping.

## Commands on the Mac

Install XcodeGen. Fastlane is only for the archive lane.

```bash
brew install xcodegen
brew install fastlane   # optional
```

Xcode 27.2 already includes Swift. No separate toolchain is required.

```bash
cd ios
cp Config/Secrets.xcconfig.example Config/Secrets.xcconfig
```

Edit `Secrets.xcconfig`: Apple Team ID, bundle id, Supabase URL, anon key, Google iOS client id, Google web client id, and the reversed iOS client id (the Google Sign-In URL scheme). Drop `GoogleService-Info.plist` into `ios/FlyTrack/`. Do not commit either file.

```bash
cd ios
xcodegen generate
```

That writes `ios/FlyTrack.xcodeproj`. XcodeGen 2.48 writes each target's `Info.plist` and entitlements from `project.yml` (`info.path` and `entitlements.path` are required). Scheme name: `FlyTrack`.

iPhone 17 is installed for both the 26.5 and 27.2 runtimes, so the `OS=26.5` suffix is what selects the older simulator.

Build and test on the iOS 26.5 simulator. iPhone 17 shipped with iOS 26, so that runtime has it. The `OS=26.5` suffix selects that runtime rather than the iOS 27.2 one.

```bash
cd ios
xcodebuild -project FlyTrack.xcodeproj -scheme FlyTrack \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  build
xcodebuild -project FlyTrack.xcodeproj -scheme FlyTrack \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  test
```

`test` runs `FlyTrackCoreTests` (the same cases as `swift test`) and compiles the app and the share extension.

If the simulator list uses a different device name:

```bash
xcrun simctl list devices available
xcodebuild -project FlyTrack.xcodeproj -scheme FlyTrack \
  -destination 'platform=iOS Simulator,id=<UDID from the iOS 26.5 list>' \
  test
```

Archive for TestFlight. This does not upload.

```bash
cd ios
xcodebuild -project FlyTrack.xcodeproj -scheme FlyTrack -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$PWD/build/FlightNudge.xcarchive" \
  archive
```

Or, after `bundle install` / `brew install fastlane`:

```bash
cd ios && fastlane archive
```

Open the archive in Xcode Organizer and upload it yourself. Nothing in this repo uploads a build.

Before the first archive, on the `FlyTrack` app target in Signing & Capabilities, add **Push Notifications**. Xcode then injects `aps-environment` (development locally, production in the App Store profile). The time-sensitive entitlement and the app group `group.com.flightnudge.app` are already in the entitlements files. Create that app group in the developer portal for the app, the share extension, the widget, the watch app and the complication.

## TestFlight checklist

1. Apple Developer Program membership, and the Team ID copied into `Secrets.xcconfig`.
2. A bundle id (the placeholder is `com.flightnudge.ios`) registered, and an App Store Connect app record with that id.
3. Automatic signing. The project uses `CODE_SIGN_STYLE = Automatic`. Replace `TEAMID` before building.
4. An APNs Auth Key (`.p8`) created in the Apple developer account and uploaded to Firebase Cloud Messaging for the same Firebase project as Android. Do not commit the key.
5. `GoogleService-Info.plist` downloaded for the iOS app in that Firebase project and added to the `FlyTrack` app target. It is gitignored.
6. Supabase Auth: anonymous sign-ins on, and manual linking on (needed for "Link Google account").
7. Google provider in Supabase: the web client id and the iOS client id, comma-separated if the dashboard asks for one field. Enable skip-nonce if the iOS ID token has no nonce. The iOS app sends the ID token from Google Sign-In with the web client as `serverClientID`, so the audience matches the Android web client.
8. Apply migrations, including `20261122000004_ios_devices.sql` (`supabase db push`), so `register_device` accepts `p_platform = 'ios'`.
9. App group `group.com.flightnudge.app` on the app, share extension, widget, watch app and complication, and the Push Notifications capability on the app.
10. Export compliance is already `ITSAppUsesNonExemptEncryption = false` (HTTPS only).

## What needs a real device

The 26.5 simulator can run the UI, the core tests, PDFKit, Vision, the document picker and the share extension. These need a physical iPhone:

* An FCM token and a delivered alert (the simulator does not get APNs).
* Time-sensitive alerts breaking through Focus.
* A TestFlight install.

Google sign-in can be tried on the simulator once the URL scheme and client ids are real. The unconfigured path (no plist, blank xcconfig) is what a fresh checkout runs, and it must not crash.
