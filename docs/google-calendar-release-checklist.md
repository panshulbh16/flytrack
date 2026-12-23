# Google Calendar: release checklist

The owner works through this before `GOOGLE_CALENDAR_IMPORT_ENABLED` is switched on in release builds. Until then normal release builds hide "Connect Google Calendar". The design is in `docs/superpowers/specs/2026-12-14-google-calendar-import-design.md`.

The permission is `https://www.googleapis.com/auth/calendar.events.owned.readonly` (read events on calendars the user owns). Reading calendar events is a **sensitive** use, not a restricted one, so Google's outside security assessment (CASA) does not apply to it. Gmail import is separate: see `docs/gmail-release-checklist.md`.

## 1. Google Cloud, before the first test build

Use the project that holds the iOS OAuth client (`GOOGLE_IOS_CLIENT_ID`).

- [x] **APIs & Services → Library → Google Calendar API → Enable.**
- [x] **Google Auth Platform → Data access → Add or remove scopes:** add the permission above. Check that the console lists it as sensitive.
- [x] **Google Auth Platform → Audience** changed to In production on 22 December 2026. Approval remains outstanding. See [release hold](calendar-auto-handoff.md).
  - **In production:** Google shows an "unverified app" warning on this permission. Each new user who passes it uses one of 100 places for the life of the project; they cannot be reset. If Google blocks the permission, use a separate test project.
  - **Testing:** add the owner's address under **Test users**. Google asks to reconnect after 7 days.
  - Do not move the project from In production back to Testing without a separate decision: it can affect sign-in with Google.
- [ ] Check that ordinary "Continue with Google" still works for an account that is not a test user.

## 2. Owner test build

- [ ] GitHub → Actions → **iOS TestFlight** → Run workflow → tick **Owner test build with Google Calendar on**.
- [ ] The version line at the bottom of Settings ends in "Google test". **Never submit such a build to the App Store.** The next normal build hides the feature and forgets the connection.
- [ ] On the iPhone: Settings → Imports & calendar → **Connect Google Calendar**. The consent screen asks only to see events on calendars you own.
- [ ] A flight that Google added from a booking email is listed. This is the one thing no automatic test can show.
- [ ] Re-fetch, Track, fully close and reopen, **Disconnect Google Calendar**, sign out. After Disconnect or sign-out, myaccount.google.com/permissions no longer lists calendar access.

## 3. Privacy policy

- [ ] Publish on the privacy page, after the owner approves the text:

  > **Google Calendar.** If you choose to connect Google Calendar, FlightNudge asks Google for read-only access to events on the calendars you own (`calendar.events.owned.readonly`). It uses this access only to find flights in your main calendar and suggest them for tracking. If you separately enable automatic import, verified flights are added within your plan limits. It can't add, change or delete events, and it never asks Google for guest lists.
  >
  > Your events are fetched straight from Google and read on your phone only. Event text stays on your device. Automatic import sends candidate flight numbers and dates to FlightNudge for lookup even when no flight is added. Saved flights include airports and times. The app keeps on your phone the connected address and, for each flight it found, its flight number, airports, date, time and event ID. It can reuse events in memory during active checks. It never writes titles or notes to disk.
  >
  > The app checks on opening, during use, when you sync manually and when iOS permits background refresh. You can disconnect at any time in Settings → Imports & calendar → Disconnect Google Calendar. This removes the address and the flights it found from your phone and, when you're online, ends FlightNudge's access. Flights you added stay, and a flight you dismissed is remembered until two days after its date so that it isn't suggested again. Signing out or deleting your account does the same.

- [ ] Extend the page's existing Google API Limited Use statement from Gmail to Google Calendar.
- [ ] Update "What we collect" and the retention list, and the website's "Does FlightNudge read my calendar or email?" answer.

## 4. Google's review

- [ ] Branding, home page and verified domain as in sections 1 and 4 of the Gmail checklist.
- [ ] Reason for the permission:

  > FlightNudge is a flight tracker. With the user's permission it reads events from the user's main Google Calendar on their phone to find flight numbers and dates, then suggests flights or, with separate opt-in, looks up flight numbers and dates and tracks verified matches. It needs event titles, descriptions, locations and times, because that is where airlines and Google put the flight details. calendar.events.owned.readonly is the narrowest scope that returns them: the free/busy scopes have no event text. Events are processed only on the user's device. The app cannot change a calendar.

- [ ] Demo video (unlisted, in English, with made-up events): open the app, Connect Google Calendar, the full consent screen, the automatic tracking disclosure and opt-in, an automatic match, ambiguous review, disable import, Disconnect, then myaccount.google.com/permissions.
- [ ] Submit from **Google Auth Platform → Verification Center**. Google says this can take up to 10 days.

## 5. Switch it on

- [ ] Google has approved the permission, the privacy text is live, and the App Store privacy answers still match.
- [ ] Set `GOOGLE_CALENDAR_IMPORT_ENABLED = YES` in `ios/Config/Shared.xcconfig`, and make a normal build.
