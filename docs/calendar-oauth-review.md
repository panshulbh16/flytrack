# FlightNudge Google review packet

Project flytrack-f2f29. The owner chose to retain both read-only permissions. Verification Centre showed Testing on 22 December 2026. The production app keeps both imports disabled. Use separate explicit grants in a development build. Do not upload that build for public App Review.

## Scope explanations for the reviewer

**calendar.events.owned.readonly** — FlightNudge identifies flights in the user's primary Google calendar. Airport codes, flight numbers, dates and times can be in titles, descriptions, locations and event times. Free/busy access lacks this information. We parse these fields on the device. Users may review suggestions or opt in to automatic lookups and tracking. Candidate numbers and dates are sent for flight lookup. Saved flights include airports and schedules. We never edit events. For automatic refresh we use events.watch. Google sends change notifications to our server, which verifies the channel and requests a silent refresh on the registered phone. This path carries no event content or Google grants.

**gmail.readonly** — Separately, a user can ask FlightNudge to find booking confirmations in Gmail. We search for booking-related messages and parse message bodies and itinerary attachments on device to identify flights for review. Metadata alone cannot provide the itinerary. We do not modify, delete or send messages. Tracking a selected flight uses its flight information. Gmail is optional and independent of Calendar. Confirm the precise data flows on both platforms and ask Google to determine whether a restricted-scope assessment is required before making any compliance declaration or committing to costs.

## Evidence still required

1. Verify ownership of flightnudge.com and public access to the updated home page and privacy policy. Confirm OAuth branding matches the listing, support email and developer contacts. Match client IDs against the actual builds.
2. Use an isolated FlightNudge account, synthetic calendar and a Google test account with no private mail, contacts or bookings. On iOS use a signed development build with both flags enabled. On Android demonstrate Gmail per gmail-release-checklist.md. Show the English consent screen, app name, full requested scopes and client details. Keep credentials, codes and tokens out of the recording.
3. Show Calendar opt-in, connecting, adding an upcoming synthetic booking with a verified schedule, one automatic import, duplicate prevention, an ambiguous item for review, disabling and disconnecting. Demonstrate Gmail separately with a synthetic itinerary, review and disconnect. Show Google account revocation after the last connected feature is removed. Provide the real unlisted video URL. Do not substitute a mock or a promotional video.
4. Confirm the shared project's transition out of Testing when evidence is ready. Submit at https://console.cloud.google.com/auth/verification?project=flytrack-f2f29 and retain the confirmation and any reviewer questions. Do not equate publishing status with approval.

## Staging and failure checks

Apply 20261222000064_calendar_watch.sql and deploy only calendar-change to staging with its config.toml entry. Check the HTTPS callback is reachable from Google. Use an existing registered iOS FCM device and enable automatic import. Confirm the watch ID matches on phone and in the private table without logging credentials. Confirm a real edit triggers a priority-5 APNs wake and one scan. Test message replay, muted notifications, token rotation, renewals and loss of connectivity during disconnect. A disabled or stale local channel must never trigger a lookup. The hourly expired-row cleanup requires pg_cron. Registration also prunes expired records. Stop by disabling auto tracking, disconnecting Google and removing the relay deployment. Existing manual scans work without a relay.
