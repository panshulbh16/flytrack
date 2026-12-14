# Connect Google Calendar (iPhone): design

Date: 2026-12-14. Status: approved by the owner on 2026-12-14.

## 1. What the owner asked for

"Add the functionality of auto fetching through Google Calendar or any other calendar, whatever is there in the phone."

The trigger was a 28 December flight that is in Google Calendar but not in FlightNudge. Re-fetch said "Calendar: no new flights", because the flight is not in the iPhone's own Calendar app (the owner checked), so the app had nothing to read.

**Decided by the owner:** when a flight is found, the app asks first. It never adds a flight on its own.

**Assumed:** iPhone first. Android already reads the phone's calendar store, which normally includes Google accounts.

**It works when:** the owner connects Google Calendar once, taps Re-fetch, sees the 28 December flight on the banner, and after **Track** (or **Review**, when several are waiting) it is in My flights. Later bookings show up by themselves when the app is opened.

## 2. What iPhone allows

| Calendar | How FlightNudge reads it |
|---|---|
| Any account added to the iPhone's Calendar app (iCloud, Google, Outlook, others) | Already built, through EventKit. |
| Google Calendar, account not added to the iPhone | **New:** sign in to Google once; the phone reads Google's Calendar API. |
| Any other calendar app whose account is not added to the iPhone | Not possible. Apple does not let one app read another app's data. The app says how to add the account. |

## 3. Approaches considered

1. **Recommended: add Google as a second source behind the existing calendar reader.** Both scans (the "Find my flights" screen and the quiet check) read through one protocol, `DeviceCalendarReading`. A combined reader returns iPhone events plus Google events. The parser, duplicate rule, banner, Track and results screen stay as they are.
2. **Only explain how to add the Google account to the iPhone.** No sign-in and no Google review, but it leaves several steps in iOS Settings to the user. We include the explanation, but not as the only answer.
3. **Read Google Calendar on our server.** Works while the app is closed, but we would hold people's Google tokens and calendar text. It breaks the promise that the calendar stays on the phone. Rejected.

## 4. What the user sees

1. **Connecting.** A **Connect Google Calendar** button in two places: Settings → Imports & calendar, and the "Find my flights" screen (start, "access is off" and "nothing found" states). Under it: "Read-only. Your events are read on this phone and never sent to FlightNudge."
2. Google's own sign-in opens. After it, the "Find my flights" list opens with everything found, and the user picks what to add.
3. **After that, by itself.** On app open, at most every 12 hours, and on every Re-fetch. New flights use the existing banner. One flight: "New flight found: 6E 2341 on 28 Dec" with **Track** and **Dismiss**. Several: "3 new flights found in your calendar" with **Review** and **Dismiss**; here Dismiss hides all of them for good, as today.
4. **Settings** shows the connected address and **Disconnect Google Calendar** (asks first; flights already added stay). If access is lost it shows **Reconnect Google Calendar**.
5. **The Re-fetch line tells the truth:**

| Situation | Line |
|---|---|
| Flights waiting on the banner (new or from before) | "Calendar: 2 to review" |
| Nothing to review | "Calendar: no new flights" |
| iPhone calendar could not be read | "Calendar unavailable" (as today) |
| Google could not be reached | adds "Google Calendar unavailable" |
| Google access lost | adds "Reconnect Google Calendar" |

The Google part is added after the first part, for example "Calendar: 2 to review · Google Calendar unavailable". When Google failed and nothing else was found, the line shows only the Google part, never "no new flights". The empty "Find my flights" screen says the same.

6. When "Find my flights" finds nothing and Google is not connected, it also explains how to add another account: iPhone Settings → Apps → Calendar → Calendar Accounts.

### Two fixes that come with this

1. **Fresh start.** Today the automatic check runs only when the app comes back from the background. After a full close and reopen it does not run, because the sign-in is still loading at that moment. It will also run once sign-in has loaded. The 12-hour limit still applies.
2. **Seen but not added.** Today a flight that was listed once in "Find my flights" but not added is marked as seen, and Re-fetch never mentions it again. **Re-fetch** will offer it again unless it was dismissed, is tracked, or is already on the banner. The automatic check keeps today's rule, so it does not nag.

## 5. How it works

- **Permission asked from Google:** `https://www.googleapis.com/auth/calendar.events.owned.readonly`: read events on calendars the user owns. It is the narrowest one that covers the main calendar, which Google's review requires. It cannot change anything.
- **Request:** `GET https://www.googleapis.com/calendar/v3/calendars/primary/events`, straight from the phone, with `singleEvents=true`, `orderBy=startTime`, `maxResults=2500`, `eventTypes=default` and `eventTypes=fromGmail`, and `fields=nextPageToken,items(id,status,summary,description,location,start,end,eventType)`. Guests are never requested.
- **Window and limit:** the same dates as the iPhone scan and at most 10,000 events. From now forward is read first, then the past, so the limit can only drop old events.
- **Main calendar only.** Shared calendars still work when the account is added to the iPhone.
- **Combined reader.** Returns the iPhone's events plus Google's, and Google's status (not connected, ok, unavailable, needs reconnect). The status travels with the result to the Re-fetch line and the results screen.
- **Two separate questions.** "Is iPhone calendar access on?" drives only the "Allow calendar access" row. "Is any calendar connected?" drives both scans, Re-fetch and the Settings summary. A Google account that needs reconnecting still counts as connected, so the user sees "Reconnect" and not "Connect your calendar".
- **Duplicates.** A Google event with the same title, start and end as an iPhone event is dropped before parsing, comparing moments in time and not text. After that the existing rule (flight number and date) applies.
- **Stored on the phone:** the connected address and a "needs reconnect" flag, as two optional fields in the existing calendar store, so stores saved by today's app still load. Google's library keeps the token in the keychain. Event text is never stored, logged or sent.
- **Sent to FlightNudge:** only what is sent today for a flight the user tracks.
- **Account changes during a scan.** A scan remembers the address it started with. If the user signs out, disconnects or switches account meanwhile, its result and any "needs reconnect" are thrown away. This covers both scans; today only the quiet one is protected.

### One Google sign-in shared by three features

Google's library holds one current account, used for signing in to FlightNudge, Gmail import and now the calendar. All three will go through one small helper:

- **One at a time.** Calls to Google's library wait for the one before them, and none starts while a Google sign-in window is open. Otherwise the library can lose an answer and Re-fetch would spin forever.
- **Permissions are kept.** Every sign-in asks for the permissions of whichever of Calendar and Gmail is connected, plus the new one. Without this, "Continue with Google" would drop the calendar permission. No address is suggested, so the user can still pick another account. A token that can read the calendar or Gmail is never passed to our server, as a plain sign-in token is.
- **A different Google account** takes over: the earlier feature shows "Reconnect", as Gmail does today.
- **Disconnect** removes waiting banner flights that came from Google. It ends Google's access only if the other feature is not connected. Google ends it for the user's other devices too, and the confirmation says so.
- **Signing out of FlightNudge** ends Google's access once, if either feature was connected. Today that happens only for Gmail.

### Errors

| Google's answer | What happens |
|---|---|
| 401 | Ask the library for a token again, retry once, then "Reconnect" |
| 403, permission missing | "Reconnect" |
| 403 for another reason, 429, 5xx, offline | "Unavailable"; stays connected and tries again next time |
| Sign-in closed or permission unticked | Stays not connected; no error screen |

## 6. Release switch and Google's review

`GOOGLE_CALENDAR_IMPORT_ENABLED`: on in debug builds, off in release builds, like Gmail's switch. With it off, the button is hidden, Google is never read, and a connection left by a test build is cleared at launch.

The TestFlight workflow gets an option to turn it on for one build, so the owner can test before Google approves. TestFlight and App Store builds are the same file, so such a build shows "Google test" in the app's version line, and the checklist says never to submit it to the App Store.

Google must review an app that reads calendars before everyone can use it. The outside security assessment that Gmail may need is only for "restricted" permissions; reading calendar events is "sensitive". The review still needs a verified domain, a privacy policy, a written reason and a demo video. A new `docs/google-calendar-release-checklist.md` will hold the steps, the text to paste, and the privacy page wording. Submitting is the owner's step, from their Google account. The privacy page changes only when the owner approves it.

**Owner's steps before the test build**, in Google Cloud: turn on the Google Calendar API and add the permission above. Then look at Google Auth Platform → Audience, because our own documents disagree about its status:

- **In production:** expect an "unverified app" warning. Every new user who passes it uses one of 100 places that can never be reset. If Google blocks the permission, use a separate test project.
- **Testing:** add the owner's address as a test user. Google asks to reconnect after 7 days.

Do not switch the live project from "In production" back to "Testing" without a separate decision: it could affect people who sign in with Google.

## 7. Tests

- **Google's replies:** timed, all-day, cancelled and from-Gmail events, unknown fields, several pages. The request has the right permission, dates, types and `nextPageToken`.
- **Combined reader:** both sources, either, neither, one failing; the same event in both appears once, including one with no flight number and one airport.
- **Re-fetch:** offers a seen flight again, never a dismissed or tracked one; two Re-fetches in a row leave one banner entry; every line in section 4.
- **Account safety:** sign-out, disconnect and account switch during each scan; which permissions each sign-in asks for; when access is ended; a store saved by today's app still loads.
- **App open:** the check runs after a fresh start and at most every 12 hours.
- The full app builds and its existing tests pass. New text is in English only, as the app is.
- **On the owner's iPhone:** connect, find the 28 December flight, Track, disconnect. This is the only check of the real Google sign-in, and of whether Google hands over events it made from Gmail. Google's pages suggest it does but do not promise it.

## 8. Not included

- Adding flights without asking.
- Checking in the background or sending a notification. The app checks when it is opened.
- A direct Outlook connection. Outlook works once the account is on the iPhone.
- Other Google calendars than the main one.
- Android, including the two fixes above. Whether Android has the same gaps is not checked yet.
- Turning on Gmail import.
