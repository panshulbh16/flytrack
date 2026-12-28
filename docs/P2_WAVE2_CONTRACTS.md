# P2 contracts, wave 2 (backend ⇄ Android ⇄ iOS)

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker (no "India-first" positioning); alerts and app text are English. See `supabase/migrations/20261202000041_english_only.sql`.

Renamed to FlightNudge on 2026-12-01; old names below are historical.

These names are fixed for wave 2. P1 and P2 wave 1 contracts still apply.

Migrations take numbers 17–20. Never edit migrations 01–16.

## 1. Friends ("Mom's flight has landed"), free

**Tables**

`friend_invites`
* Columns: `code` (pk, 8 chars from `ABCDEFGHJKMNPQRSTUVWXYZ23456789`), `user_id`, `created_at`, `expires_at` (+7 days), `used_by`, `used_at`.
* Owners can select their own rows.

`friendships`
* Columns: `user_low`, `user_high` (uuid, `user_low < user_high`, primary key on the pair), `created_at`.
* `notify_low` (bool, default true): `user_low` gets alerts for `user_high`'s flights. `notify_high` works the other way round.
* Each side can select their own rows.

**Changes to existing tables**
* `user_flights.share_with_friends` defaults to false. A direct write never grants access. Only an explicit share creates a grant for each connection at that moment.
* `profiles.display_name` is used for names, falling back to "Your friend" / "Aapka dost".

**RPCs** (authenticated)

| RPC | Behaviour |
|---|---|
| `create_friend_invite() returns text` | Reuses an unexpired, unused code |
| `accept_friend_invite(p_code text) returns jsonb` | Returns `{friend_id, display_name}`. Errors: `invalid_code` (P0002), `own_code` (22023), `already_friends` (23505), `friend_limit` (P0001, max 50) |
| `remove_friend(p_friend uuid)` | |
| `set_friend_alerts(p_friend uuid, p_enabled bool)` | Turns on or off the alerts I get for that friend |
| `my_friends() returns jsonb` | `[{friend_id, display_name, alerts_enabled, since}]` |
| `set_flight_sharing(p_flight_id uuid, p_enabled boolean)` | Create a 24-hour grant for each current connection, or revoke all grants for that flight |
| `flight_sharing_enabled(p_flight_id uuid)` | Read the effective sharing state |
| `dismiss_family_flight(p_friend uuid, p_flight uuid)` | Remove this share only for the caller |
| `friends_flights() returns jsonb` | Active grants only. Each row has `friend_id`, `display_name`, `flight_id`, public `flight`, `expires_at` and `server_time` |

**`can_read_flight`** checks an active grant for that recipient. Expiry, dismissal, disconnection, revocation or archival ends access. Family billing membership alone grants no access.

**Friend alerts**
* Event types: DEPARTED, LANDED, CANCELLED, REINSTATED, DIVERTED, DIVERTED_DEST, and DELAY only when `delayMin ≥ 30`.
* Sent only to current grant holders with alerts enabled who do not track the flight themselves. Dispatch rechecks the grant.
* Recipient role is `friend`, and the text names the friend:
  * en: "Asha's flight 6E 2341 has landed in Mumbai"
  * hi: "Asha की फ़्लाइट 6E 2341 मुंबई पहुँच गई"
  * hinglish: "Asha ki flight 6E 2341 Mumbai land ho gayi"
* FCM data adds `role="friend"` and `friend_name`.
* `get_flight_recipients` returns a `role` column (`tracker` | `friend`) and `friend_name`.
* Pro-only events (INBOUND_LATE) never go to friends.

## 2. Email forwarding import (Pro)

**Forwarding address**
* `profiles.inbox_token` (10 chars, unique, created on first request).
* RPC `my_forwarding_address() returns text` renders the template in `app_config` key `inbound_email_template` (migration 37), replacing `{token}`. The template must have the form `<local>+{token}@<domain>` (a check constraint refuses anything else), for example `<postmarkhash>+{token}@inbound.postmarkapp.com` to use Postmark's inbound address without a domain of our own. Without the key the address is `trips+{token}@{domain}`, with the domain from `app_config` key `inbound_email_domain`, default `in.heygate.app`. The token never changes when the template does.

**Edge Function `inbound-email`**
* POST, `verify_jwt = false`. Authenticated by the secret `INBOUND_EMAIL_SECRET`, compared in constant time, given either as the header `x-inbound-secret` or as the password of HTTP Basic auth (`Authorization: Basic`; the user name is not checked). Postmark cannot set custom headers, so its webhook URL carries the credentials: `https://postmark:<secret>@<project>.supabase.co/functions/v1/inbound-email`. The body shape never authenticates.
* Body, either:
  * provider-neutral (an adapter maps SendGrid / Cloudflare Email Workers to it):
    `{ "to": "...", "from": "...", "subject": "...", "text": "...", "html": "...", "attachments": [{ "filename", "content_type", "content_base64" }] }`
  * or Postmark's inbound JSON as is, detected by its shape (PascalCase keys such as `FromFull`, `ToFull`, `OriginalRecipient`, `MailboxHash`, `TextBody`, `HtmlBody`, `MessageID`, and no `to`). Mapped: `FromFull.Email`/`From` → from, `Subject`, `TextBody` → text (`StrippedTextReply` is ignored: for a forward it drops the itinerary), `HtmlBody` → html, `Attachments[{Name, Content, ContentType}]` → attachments.
* The inbox token is Postmark's `MailboxHash`, else the `+tag` of `OriginalRecipient`, of `ToFull[].Email` or of `To` (a Gmail auto-forward keeps the user's own address in `To`; the token is then only in `OriginalRecipient`). For provider-neutral bodies it is the `trips+{token}@` recipient, else any `<local>+{token}@` recipient.
* Processing:
  1. Find the user by token.
  2. Reject (200, ignored) if the user is not Pro (`is_pro`) or the email is over 5 MB.
  3. Strip HTML to text.
  4. Parse with the existing `parse-ticket` logic (`_shared/parse-ticket.ts`). PDF attachments only go through if text can be extracted; otherwise skip.
  5. For each leg found, run `searchFlight`, then track it with `source = 'email'` (add `email` to the `user_flights.source` check).
  6. Push `kind="import"`: "Added 2 flights from your email".
* Every attempt is stored in `email_imports(id, user_id, received_at, from_domain, subject_hash, status ('added'|'no_flights'|'not_pro'|'error'), flights_added int, error)`.
* The email body itself is **not** stored, for DPDP data minimisation.

## 3. Calendar (free)

**Feed**
* `profiles.calendar_token` (32 chars).
* RPCs: `my_calendar_url() returns text` and `rotate_calendar_token() returns text`.
* URL: `{SUPABASE_URL}/functions/v1/calendar-feed?t={token}`.

**Edge Function `calendar-feed`**
* GET, `verify_jwt = false`, returns `text/calendar; charset=utf-8`.
* It is RFC 5545 VCALENDAR with `X-WR-CALNAME:HeyGate flights` and `REFRESH-INTERVAL;VALUE=DURATION:PT1H`.
* It contains one VEVENT per tracked flight from the last 30 days and all future ones:
  * `UID` = `{flight_id}@heygate.app`
  * `DTSTART` / `DTEND` in UTC (best known dep and arr times)
  * `SUMMARY` = "✈ 6E 2341 DEL→BOM"
  * `LOCATION` = dep airport name + terminal
  * `DESCRIPTION` = status, gate, belt, last updated
* Lines are folded and text escaped per the RFC.

**Device calendar (apps)**
* "Add to calendar" on the detail screen writes one event, through Android `CalendarContract` insert intent / iOS EventKit.
* Settings → "Subscribe in Google/Apple Calendar" copies or opens the feed URL (`webcal://` for iOS).

## 4. Arrival forecast + on-time history (Pro)

**RPC `flight_forecast(p_flight_id uuid) returns jsonb`**
* Allowed when the caller can read the flight. The detail is null when they are not Pro for that flight.

```json
{ "history": { "samples": 23, "window_days": 60, "on_time_pct": 61, "avg_dep_delay_min": 14,
                "median_arr_delay_min": 6, "cancelled": 1 },
  "forecast": { "arr_p50": "...", "arr_p80": "...", "method": "history|schedule", "confidence": "low|medium|high" },
  "detail_locked": false }
```

**Source data**
* History comes from `flight_leg_history` for the same carrier + number in the last 60 days.
* When there are fewer than 5 samples, it uses the same carrier + route, and then just the route.
* Confidence: high at 20 or more samples, medium at 8 or more, otherwise low.

**Forecast**
* While not departed: `arr = current est/sched dep + sampled block time quantiles`.
* Once departed: `act_dep + block time`, capped against the provider's `est_arr`.
* If there is no history: `method = "schedule"`.

## 5. When to leave (Pro; computed on the device)

**`leaveBy(depTime, international, travelMinutes, fogAtDep, peak)`**

`leaveBy = depTime − buffer − travelMinutes`, where:

* the base buffer is 120 min for domestic and 180 min for international
* add 30 min when Airport Health for the departure airport shows `fog` or a level of `disrupted` or worse
* add 20 min in peak hours (05:00–09:00 and 17:00–21:00, departure airport local time)

**Travel time**
* The user enters it once per airport and the apps remember it (default 60 min).
* A "Get directions" button opens Google Maps / Apple Maps to the airport.

**Display**
* A card shows "Leave by 05:40".
* A local notification fires at `leaveBy − 15 min`. It is scheduled on the device, so no server is involved.

**Tests** use the same fixtures on Android and iOS.

## 6. Migration numbering

| File | Contents |
|---|---|
| `20261126000017_friends.sql` | friends |
| `20261126000018_email_import.sql` | email import, `app_config`, `email` source |
| `20261126000019_calendar.sql` | calendar tokens |
| `20261126000020_forecast.sql` | `flight_forecast` |

## 7. Ownership

| Area | Owns |
|---|---|
| backend-friends | migration 17; friend fan-out in `engine.ts` / `notify.ts` (friend templates in 3 languages); `get_flight_recipients` update; `can_read_flight` update; tests |
| backend-import-calendar-forecast | migrations 18–20; functions `inbound-email`, `calendar-feed`; `_shared/ics.ts`, `_shared/forecast.ts`, `_shared/email.ts`; tests |
| android-wave2 | `feature/friends/**`, `feature/forecast/**`, `feature/leave/**`, calendar actions, forwarding-address screen; minimal edits to detail, settings and nav |
| ios-wave2 | everything iOS for sections 1–5 |
| i18n | after the builders: Android `values-hi/strings*.xml` (every string file), iOS `hi` localisation |

## 8. Status (26 Nov 2026)

**Built**
* **Wave 1:** map with offline estimate, Airport Health + fog alerts, Passport + Year in Review, en/hi/hinglish alerts, quiet hours, DIVERTED_DEST, delivery receipts.
* **Wave 2:** Friends (with REINSTATED added to friend alerts), email forwarding import, calendar feed + device calendar, arrival forecast, when to leave.
* **Hindi:** full UI translation. Android `values-hi` has all 776 strings. The iOS `Localizable.xcstrings` has 501 keys.

**Verified here**

| Check | Result |
|---|---|
| Deno tests | 191 passed |
| `deno check` | every function passes |
| SQL suite | all files pass |
| Android unit tests | 840 passed |
| Android `assembleDebug` | succeeds |
| iOS | **not compiled**: no Swift toolchain here. On a Mac: `cd ios/FlyTrackCore && swift test`, then xcodebuild |

**Before going live**
* Apply migrations 13–20 before deploying the functions.
* Deploy the new functions: `refresh-airport-weather`, `ack-push`, `inbound-email`, `calendar-feed`.
* Set the secret `INBOUND_EMAIL_SECRET`.
* Choose an inbound email provider (Postmark / SendGrid / Cloudflare Email Routing). Point MX for `in.heygate.app` at it and write the small adapter to the contract body.
* **Postmark without a domain (supported directly, migration 37):** create a Postmark server, set its inbound webhook URL to `https://postmark:<INBOUND_EMAIL_SECRET>@<project>.supabase.co/functions/v1/inbound-email` (use a URL-safe secret: letters, digits, `-`, `_`), keep "Include raw email content" off, then set `insert into app_config (key, value) values ('inbound_email_template', '<postmark inbound hash>+{token}@inbound.postmarkapp.com') on conflict (key) do update set value = excluded.value;`. Addresses shown in the apps change at once; the old `trips+…` addresses stop receiving mail unless MX for the old domain still routes to a provider.
* Make sure the Vault `project_url` is set, because the calendar URL and the weather cron use it.

**Open issues (decide or fix before scale)**
* **Invite-code guessing is not rate limited.** `accept_friend_invite` raises on a bad code, so failed attempts can't be counted. The code space is 31^8 ≈ 8.5e11, which is fine at today's scale. Before a public launch, put an Edge Function with a per-user and per-IP limiter in front of it.
* **Gmail automatic forwarding cannot be switched on yet.** Gmail first sends a confirmation email (from `forwarding-noreply@google.com`) to the forwarding address and waits for its code or link. `inbound-email` treats it as an email with no flights (`no_flights`) and never shows it to the user, so only manual forwarding (and providers without such a check) works. Fix later: recognise that email for a known token and push the confirmation code to the user's devices (new en + hi text), without storing it.
* **Email forwarding addresses are open.** Anyone who knows a user's forwarding address can add flights to that account; the sender is not checked, and Flighty behaves the same way. Each user also has a daily parse limit. Consider requiring the sender to match the account's email, or a confirmation push.
* **Friends can't open a friend's alert history.** The apps show a read-only friend view instead.
* **Leave-by reminders are only scheduled** after a Pro user opens that flight's detail screen.
* **No device testing yet.** Android has had no real-device or emulator run. iOS has not been compiled.
