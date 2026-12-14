# Connect Google Calendar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** FlightNudge on iPhone finds flights in the user's Google Calendar as well as the iPhone's calendars, and asks before adding them.

**Architecture:** `CombinedCalendar` (core) implements the existing `DeviceCalendarReading` over the EventKit reader and a new `GoogleCalendarReader` (core, injected token and HTTP). Both existing scans use it unchanged otherwise. In the app, `GoogleSession` is the only code that talks to GoogleSignIn, one call at a time.

**Tech Stack:** Swift 6, SwiftUI, EventKit, GoogleSignIn 10.1, URLSession, XCTest, xcodegen.

**Spec:** `docs/superpowers/specs/2026-12-14-google-calendar-import-design.md`

**Execution:** native, in one session. The owner approved building without stopping between steps (2026-12-14); merge and TestFlight need a new yes.

## Global Constraints

- Scope: `https://www.googleapis.com/auth/calendar.events.owned.readonly` only.
- Event text, tokens and the Google address are never logged or sent to FlightNudge's server. A Google access token that carries a calendar or Gmail permission is never handed to Supabase.
- `GOOGLE_CALENDAR_IMPORT_ENABLED`: `NO` in Release, `YES` in Debug, `TEST` for an owner test build (on, and the version line says "Google test").
- The app never adds a flight by itself.
- English only; every new string is in `ios/FlyTrack/Localizable.xcstrings`.
- No new dependency. Stores saved by today's app must still load.

## Review Focus

1. Google fails while the iPhone calendar works: the flights from the iPhone show, and the line says Google was unavailable (Task 2, 3).
2. Same Google account also on the iPhone: each flight and each event once (Task 2).
3. Sign-out, disconnect or account switch during a scan: nothing from the old account is written (Task 2, 3).
4. Tapping Re-fetch twice with a flight waiting: still one banner entry (Task 3).
5. An older saved store without the new fields: switches and dismissed flights survive (Task 3).

### Task 1: Read Google's events (core)

**Files:** create `ios/FlyTrackCore/Sources/FlyTrackCore/GoogleCalendar.swift`; test `ios/FlyTrackCore/Tests/FlyTrackCoreTests/GoogleCalendarTests.swift`.

**Produces:**
- `enum GoogleCalendarStatus { notConnected, ok, unavailable, needsReconnect }`
- `enum GoogleCalendarRead { events([CalendarEvent], truncated: Bool), notConnected, unavailable, needsReconnect }`
- `protocol GoogleCalendarReading { var isConnected: Bool; func events(from:to:) async -> GoogleCalendarRead }`
- `func googleCalendarRequest(token:from:to:pageToken:) -> URLRequest`, `func parseGoogleEvents(_ data: Data) -> (events: [CalendarEvent], next: String?)?`
- `final class GoogleCalendarReader(store:tokens:now:fetch:isEnabled:)`

- [ ] Failing tests: request has scope-free URL parts (singleEvents, orderBy, maxResults 2500, both eventTypes, fields with nextPageToken), `+` in a page token survives; parse of timed, all-day, cancelled, fromGmail, unknown fields, bad JSON; paging; now-forward read first; event overlapping now appears once; 401 once then ok; 401 twice → needsReconnect and flag stored; 403 insufficientPermissions → needsReconnect; 403 rateLimitExceeded / accessNotConfigured, 429, 500, offline → unavailable and flag not stored; account changed during the read → notConnected and flag not stored.
- [ ] Run `swift test --filter GoogleCalendar` (fails), implement, run again (passes), commit.

### Task 2: One calendar from two sources (core)

**Files:** modify `CalendarImport.swift` (`DeviceCalendarRead.events` gains `google: GoogleCalendarStatus = .notConnected`; `CalendarResults.google`; scan guard), `GoogleCalendar.swift` (`CombinedCalendar`); tests in `GoogleCalendarTests.swift`.

- [ ] Failing tests: authorization is full access when either source is there; both merged; same title and moments once (offset versus UTC text, all-day by date); Google down keeps iPhone events with `google: .unavailable`; iPhone off and Google on; neither; request for access goes to the iPhone calendar; a wipe during a full scan writes nothing.
- [ ] Implement, run, commit.

### Task 3: Pickup rules and the Re-fetch line (core)

**Files:** modify `CalendarPickup.swift`; tests in `GoogleCalendarTests.swift`, adjust `CalendarImportV2Tests.swift` only if a signature forces it.

**Produces:**
- `CalendarPickupState.googleEmail: String?`, `.googleNeedsReconnect: Bool?`, `connectingGoogle(_ email:)`, `withoutGoogle()` (drops address, flag and waiting Google flights)
- `CalendarPickupStoring.generation: Int` (bumped on `clear()` and on account change through `accountChanged()`)
- `newCalendarFinds(_:state:manual:)`, `withAutoScan(_:now:manual:)`
- `CalendarAutoScanOutcome.scanned(added:google:)`
- `enum CalendarRefetchPart`, `func calendarRefetchParts(_ outcome:, waiting:) -> [CalendarRefetchPart]`

- [ ] Failing tests: manual offers a seen flight, not dismissed, pending or tracked; twice gives one entry and no duplicate seen rows; automatic keeps today's rule; literal JSON from today's app decodes with `autoPickup: false` and dismissed kept; disconnect removes only Google's waiting flights; every row of the line table.
- [ ] Implement, run the whole core suite, commit.

### Task 4: Google sign-in and the app's centre

**Files:** create `ios/FlyTrack/GoogleSession.swift`, `ios/FlyTrack/GoogleCalendarServices.swift`; modify `Gmail.swift` (`GmailAuth` uses the session), `Services.swift` (`GoogleLinker` uses it), `CalendarImportServices.swift`, `FlyTrackApp.swift`, `AppConfig.swift`, `Screens.swift`, `SettingsPages.swift`. Core: `googleScopes(adding:connected:)` with tests.

- [ ] `GoogleSession`: every GIDSignIn call runs after the one before it; `signIn(adding:)` asks for the scopes of every connected feature plus the new one; `revokeIfUnused(email:)` disconnects only when neither feature is connected and the library holds that address.
- [ ] `GoogleLinker` returns no access token when extra scopes were asked for.
- [ ] Centre: `hasAccess` (iPhone) stays for the Settings row; `hasSource` for Re-fetch and the Settings summary; `connectGoogle()`, `disconnectGoogle()`; `clear()` also revokes.
- [ ] `bootstrap()` runs the quiet check once the account is known, and drops a left-over connection when the switch is off.
- [ ] Simulator build, commit.

### Task 5: Screens and words

**Files:** modify `CalendarImportScreens.swift`, `Screens.swift`, `Localizable.xcstrings`.

- [ ] `GoogleCalendarConnectButton` in the explainer, "access is off", "nothing found" and Settings; `GoogleCalendarSettings` rows (address, Reconnect, Disconnect with confirmation); Google status on the results screen; how to add another account on the empty screen.
- [ ] Core suite (catalog tests) and simulator build, commit.

### Task 6: Switch, workflow, documents

**Files:** modify `ios/Config/Shared.xcconfig`, `ios/project.yml` (then `xcodegen generate`), `.github/workflows/ios-testflight.yml`, `docs/CALENDAR_IMPORT_V2_CONTRACTS.md`, `ios/ARCHITECTURE.md`; create `docs/google-calendar-release-checklist.md`.

- [ ] Workflow input `google_calendar_test` (default off) writes `GOOGLE_CALENDAR_IMPORT_ENABLED = TEST` into `Secrets.xcconfig`.
- [ ] Release build settings show `NO`; with the line added they show `TEST`. Commit.

### Task 7: Review and prove it

- [ ] Independent review of the branch; fix what is real.
- [ ] Simulator: every screen state in light, dark and large text with a stand-in Google source.
- [ ] Core suite, full app build, PR. Stop before merge.
