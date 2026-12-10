# Rebrand to FlightNudge: rename map and file inventory

> **Historical plan.** This was written for the HeyGate -> Airbourne rename (migration
> `20261202000039_rebrand_airbourne`, which on live writes `in.airbourne.voylark.com` and `airbourne_*` ids). The
> Airbourne -> FlightNudge move (2026-12-10) is migration `20261210000050_rebrand_flightnudge`.

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker (no "India-first" positioning); alerts and app text are English. See `supabase/migrations/20261202000041_english_only.sql`.

Decided 2026-12-01 by the owner. The product is **FlightNudge**. This file is the plan for the
rename branch `feat/rebrand-flightnudge`: what changes, where, and what must stay as it is.

How the inventory was made: a case-insensitive grep of the whole repo for `heygate`, `flytrack`, `group.app.`,
`heygate.app`, `heygate://`, `flytrack://`, plus the Hindi resources (`values-hi/*.xml`, xcstrings `hi` values,
`hi.lproj`) for Devanagari spellings of either name. Result: about 4,700 matching lines, most of them the Kotlin
package `app.flytrack` and Swift module/target names (class C, unchanged). **No Devanagari spelling of HeyGate or
FlyTrack exists anywhere**: the Hindi strings use the Latin word inside Devanagari sentences. There is no
`flytrack://` scheme, and no `support@` / `privacy@` email address anywhere in code or docs.

Classes:

* **A**: brand text a user can see (UI strings, push/email/calendar text, web pages, store/display names).
* **B**: permanent id, domain, URL scheme or product id.
* **C**: internal code name. Must **not** change.
* **D**: historical document. Keep the old names and add the one-line note at the top.

---

## 1. Rename map (old -> new)

### Brand text (A)

| Old | New | Notes |
|---|---|---|
| `HeyGate`, `FlyTrack` (UI text, en) | `FlightNudge` | Both old names were in use: Android showed "FlyTrack", iOS and the web "HeyGate". Both become FlightNudge. |
| `HeyGate Pro`, `FlyTrack Pro` | `FlightNudge Pro` | |
| `HEYGATE` (iOS passport card, `Text(verbatim:)`), `FLYTRACK` (Android year-in-review card) | `FLIGHTNUDGE` | |
| Hinglish (Roman Hindi) text, e.g. "HeyGate pe mujhe add karo" | `FlightNudge` | Latin script, same as en. |
| Hindi (Devanagari) sentences, e.g. "HeyGate से ट्रैक किया" | `एयरबॉर्न` | Owner-given spelling. `Pro` stays Latin: "एयरबॉर्न Pro". See section 5.1 (decide once, apply everywhere). |
| App/display name: Android `app_name` (en and hi, `:app` and `:wear`), iOS `CFBundleDisplayName` / `INFOPLIST_KEY_CFBundleDisplayName` (all 5 targets, en and hi `InfoPlist.strings`) | `FlightNudge` | The home-screen name is `FlightNudge` in every locale. |
| Store listing name | `FlightNudge: Flight Tracker` | Store consoles only, nothing in the repo. Also the Google OAuth consent-screen name (docs/gmail-release-checklist.md). |
| Calendar feed `X-WR-CALNAME` "HeyGate flights" | `FlightNudge flights` | `supabase/functions/_shared/ics.ts` `CALENDAR_NAME` |
| ICS `PRODID` `-//HeyGate//Flight calendar 1.0//EN` | `-//FlightNudge//Flight calendar 1.0//EN` | |
| ICS event text "Live updates in the HeyGate app." | "Live updates in the FlightNudge app." | |
| ICS download file name `heygate.ics` | `flightnudge.ics` | |
| Test push title "HeyGate test alert" | "FlightNudge test alert" | `notify.ts` |
| User-Agent `HeyGate/1.0` (Overpass) and `FlyTrack/1.0` (aviationweather.gov) | `FlightNudge/1.0` | `terminal-maps.ts`, `weather.ts` |
| TripIt callback page title / text / button ("Open HeyGate") | `FlightNudge` | `_shared/tripit.ts` `callbackPage()` |
| Web page titles, header wordmark, footers, share texts | `FlightNudge` | `web/share`, `web/airports`, `web/report` |
| Android share file `flytrack-$year-in-review.png` | `flightnudge-$year-in-review.png` | Visible in the share sheet. |

### Permanent ids, domains, schemes, product ids (B)

| Old | New | Where |
|---|---|---|
| iOS bundle id `app.heygate.flytrack` | `com.flightnudge.ios` (Apple reports `com.flightnudge.app` unavailable) | `ios/Config/Shared.xcconfig`, `ios/Config/Secrets.xcconfig.example` (`FLYTRACK_BUNDLE_ID` value; the variable name stays), `supabase/functions/_shared/notify.ts` `IOS_BUNDLE_ID` (APNs topic) |
| `$(FLYTRACK_BUNDLE_ID).share` / `.activity` / `.widget` / `.watchkitapp` / `.watchkitapp.complication` | same suffixes on `com.flightnudge.ios` (and `.UITests`) | Derived in `ios/project.yml`; no edit beyond the xcconfig value. |
| `project.yml` `bundleIdPrefix: app.heygate` | `com.voylark` | |
| App Group `group.com.flightnudge.app` | `group.com.flightnudge.app` | entitlements, `project.yml`, `AppConfig.appGroup`, `ShareViewController.group` |
| Legacy App Group `group.app.flytrack` | **removed**; its users move to `group.com.flightnudge.app` | `WidgetContract.appGroup` (also used by `WatchContract.watchAppGroup`), widget / watch / complication entitlements, the second entry in `FlyTrack.entitlements`, `project.yml` |
| URL scheme `heygate` | `flightnudge` | iOS `Info.plist` + `project.yml` `CFBundleURLSchemes`, `TripItContract.callbackScheme`, `Repositories.swift resolveLaunch`, `Friends.swift`, `Family.swift`, `Gifts.swift`, widget / Live Activity `widgetURL`, share extension `heygate://import`; Android `AndroidManifest.xml` `<data android:scheme>`, `TripItContract.SCHEME`; backend `_shared/tripit.ts` `APP_*_URL` and the `startsWith("heygate://tripit/callback")` check, `tripit-callback/index.ts` |
| `CFBundleURLName` `com.flightnudge.app` | `com.flightnudge.app` | iOS `Info.plist`, `project.yml` |
| BGTask id `app.heygate.gmail-check` | `com.flightnudge.app.gmail-check` | iOS `Info.plist` + `project.yml` `BGTaskSchedulerPermittedIdentifiers`, `FlyTrackCore/GmailNotice.swift` `backgroundTaskId` (all three must match exactly) |
| Android `applicationId` `app.flytrack` (`:app` **and** `:wear`) | `com.flightnudge.app` (both) | `android/app/build.gradle.kts`, `android/wear/build.gradle.kts`. `namespace` stays `app.flytrack` / `app.flytrack.wear`. |
| `https://heygate.app/f/` (share base URL default) | `https://flightnudge.com/f/` | `android/app/build.gradle.kts`, `ShareText.kt` `DEFAULT_SHARE_BASE_URL`, `FlyTrackCore/Share.swift` `defaultBaseURL`, `ios/Config/Shared.xcconfig`, `Secrets.xcconfig.example` (keep the `https:/$()/` escape) |
| `https://heygate.app/terms`, `/privacy` | `https://flightnudge.com/terms`, `/privacy` | Android `strings_billing.xml` (`translatable="false"`), iOS `PaywallScreen.swift` |
| `https://heygate.app/share/`, `/airports/`, `/report/` | `https://flightnudge.com/...` | `web/airports/README.md`, `web/share/README.md` |
| ICS `UID:<flight_id>@heygate.app` | `UID:<flight_id>@flightnudge.com` | `ics.ts` (see 5.6) |
| Forwarding address `trips+{token}@in.heygate.app`, `inbound_email_domain` `in.heygate.app` | `trips+{token}@in.flightnudge.com`, `in.flightnudge.com` | migration 39 (app_config + `render_forwarding_address` fallback), `_shared/email.ts` comment, tests |
| Support email | `support@flightnudge.com` | None exists in the repo today; use this when one is added. |
| RevenueCat / store products `heygate_pro_yearly`, `heygate_pro_monthly`, `heygate_trip_pass` | `flightnudge_pro_yearly`, `flightnudge_pro_monthly`, `flightnudge_trip_pass` | `_shared/billing.ts`, Android `BillingContract.kt`, iOS `FlyTrackCore/Billing.swift`, SQL `family_owner_eligible` (migration 39) |
| Gift products `heygate_gift_year`, `heygate_gift_trip` | `flightnudge_gift_year`, `flightnudge_gift_trip` | `_shared/billing.ts` `GIFT_PRODUCTS`, Android `Gift.kt`, iOS `FlyTrackCore/Gifts.swift`, SQL `gift_codes` CHECK (migration 39) |
| Entitlement `pro`, RevenueCat package `trip_pass`, offering `default` | **unchanged** | |

---

## 2. Backend, web and docs (A and B)

### supabase/functions (code)

| File | Class | What |
|---|---|---|
| `_shared/billing.ts` | B | `PRO_PRODUCTS`, `TRIP_PASS_PRODUCT`, `GIFT_PRODUCTS` |
| `_shared/notify.ts` | A, B | "HeyGate test alert"; `IOS_BUNDLE_ID` (APNs `apns-topic`, incl. `.push-type.liveactivity`) |
| `_shared/ics.ts` | A, B | `CALENDAR_NAME`, `PRODID`, event description, `UID ...@heygate.app`, `filename="heygate.ics"` |
| `_shared/tripit.ts` | A, B | `APP_CONNECTED_URL` / `APP_FAILED_URL` / `APP_CALLBACK_URL`, `startsWith("heygate://tripit/callback")`, `callbackPage()` title/text/button, doc comment |
| `tripit-callback/index.ts` | B | `redirect("heygate://tripit/failed?error=internal")`, header comment |
| `tripit-complete/index.ts` | B (comment) | header comment |
| `_shared/terminal-maps.ts` | A | `USER_AGENT = "HeyGate/1.0"` |
| `terminal-map/index.ts` | A (comment) | header comment mentions the User-Agent |
| `_shared/weather.ts` | A | `USER_AGENT = "FlyTrack/1.0"` and the header comment |
| `_shared/email.ts` | B (comment) | default address in the header comment. `extractInboxToken()` has **no domain allow-list**: it accepts any `trips+{token}@` address, so mail to the old `in.heygate.app` keeps working with no code change. |
| `_shared/alert-text.ts` | none | Push alert texts (en / hi / hinglish) contain no brand name. Nothing to change. |

### supabase/functions/tests (keep behaviour, new names)

| File | Asserts |
|---|---|
| `tests/billing.test.ts` | `heygate_pro_monthly`, `heygate_pro_yearly[:yearly]` -> flightnudge ids. Leave the `FLYTRACK_SECRET_KEY` / `FLYTRACK_PUBLISHABLE_KEY` cases (C). |
| `tests/gifts.test.ts` | 22 product ids (`heygate_gift_*`, `heygate_pro_*`, `heygate_trip_pass`) |
| `tests/ics.test.ts` | `X-WR-CALNAME` "HeyGate flights", UID `@heygate.app` (2x), "Live updates in the HeyGate app." (2x) |
| `tests/tripit.test.ts` | 14 `heygate://tripit/...` strings and regexes, `replace("heygate://", "https://")`, "Return to the HeyGate app" |
| `tests/live-activity.test.ts` | `apns-topic` `com.flightnudge.ios.push-type.liveactivity` (2x) |
| `tests/terminal-maps.test.ts`, `tests/terminal-map.test.ts` | `"HeyGate/1.0"` User-Agent, test title |
| `tests/weather.test.ts` | test title says `FlyTrack/1.0` (the body compares with the `USER_AGENT` constant, so only the title changes) |
| `tests/public-web.test.ts` | `shareText()` "2026 in flights on HeyGate" (2x) -> the `web/report/report.js` text |
| `tests/inbound-email.test.ts` | 16 `@in.heygate.app` addresses. Switch the main cases to `in.flightnudge.com`, and **keep at least one case with the old `in.heygate.app` domain** to pin that old addresses still parse. `"HeyGate" <...>` display names -> "FlightNudge". |
| `tests/fixtures/email/postmark-inbound.ts` | display name "HeyGate trips" (2x) |

### supabase SQL

Migrations 01 to 38 are live and **must not be edited** (they contain `heygate_*` ids, `in.heygate.app`, and
"HeyGate"/"FlyTrack" in comments; leave them). New file:
**`supabase/migrations/20261202000039_rebrand_airbourne.sql`**, registered in `scripts/test-sql.sh` right after
`20261202000038_calendar_logbook.sql` (before `supabase/seed.sql`). It must:

1. `app_config`: `update ... set value = 'in.flightnudge.com' where key = 'inbound_email_domain' and value = 'in.heygate.app'`
   (only the old default; leave a custom value alone). If an `inbound_email_template` row ends in `@in.heygate.app`,
   rewrite its domain too; a Postmark `...@inbound.postmarkapp.com` template stays.
2. `create or replace function public.render_forwarding_address(text)`: same body as migration 37, fallback
   domain `'in.flightnudge.com'`. `create or replace` keeps its grants (service_role only); repeating the
   migration 37 `revoke` / `grant` lines is harmless.
3. `create or replace function public.family_owner_eligible(uuid)`: same body as migration 29 with the flightnudge
   ids. Recommended: accept **both** old and new ids
   (`in ('flightnudge_pro_yearly','flightnudge_pro_monthly','heygate_pro_yearly','heygate_pro_monthly')` and
   `in ('flightnudge_pro_yearly','heygate_pro_yearly')`), because `billing_events` is an append-only log and any
   pre-rename rows on live would otherwise stop counting. Do not rewrite `billing_events`. `create or replace` keeps the existing
   grants (migration 29: revoke from public/anon/authenticated, grant to service_role); repeating them is harmless.
4. `gift_codes.product_id` CHECK (from migration 33, inline so its name is `gift_codes_product_id_check`;
   check with `\d public.gift_codes`): `update public.gift_codes set product_id = replace(product_id, 'heygate_', 'flightnudge_') where product_id like 'heygate\_gift\_%'`,
   then `drop constraint` and `add constraint ... check (product_id in ('flightnudge_gift_year', 'flightnudge_gift_trip'))`.
   Gift products were never created in a store, so live should have no rows. The update makes it safe either way.
5. Nothing else in SQL embeds brand text a user sees. `create_gift_code` takes the product id as a parameter (no
   literal). Cron job names `flytrack-*` and `public.flytrack_housekeeping()` stay (C).

SQL tests to update (they run **after** all migrations, so they see migration 39's data):

| File | Change |
|---|---|
| `supabase/tests/sql/98_email_import.sql` | line 37 asserts default domain `in.heygate.app` -> `in.flightnudge.com`; line 68 regex `@in\.heygate\.app$` -> `@in\.flightnudge\.voylark\.com$`; line 98 reset value -> new domain |
| `supabase/tests/sql/99w1_email_template.sql` | "default" (line 10) and "fallback" (line 73) assertions -> new domain (the fallback checks the hard-coded default in the function); reset lines 16 / 36 / 66 and the bad-template list (49 to 56) -> new domain |
| `supabase/tests/sql/99u1_radar_tripit_gifts.sql` | `heygate_gift_year` / `heygate_gift_trip` -> flightnudge (the new CHECK rejects the old ids) |
| `supabase/tests/sql/99s4_family.sql` | `heygate_pro_monthly` / `heygate_pro_yearly` -> flightnudge. Optionally add a case where an old `heygate_pro_yearly` event still makes the owner eligible. |

### web

| File | Class | What |
|---|---|---|
| `web/share/index.html` | A | `<title>`, header `<span>HeyGate</span>`, footer "Shared with HeyGate, an India-first flight tracker." |
| `web/share/share.js` | A | `document.title`, "Can't reach HeyGate right now", header comment |
| `web/share/share.css` | comment | header comment only |
| `web/airports/index.html`, `web/airports/airport.html` | A | titles, og:title, header span, footer texts |
| `web/airports/airports.js` | A | "known to HeyGate", `document.title`, error text, header comment |
| `web/report/index.html` | A | title, description, og tags, header span, lede |
| `web/report/report.js` | A | `shareText()` "in flights on HeyGate", `document.title`, share title, header comment |
| `FLIGHTNUDGE_SHARE_CONFIG` in `web/share/config.js`, `share.js`, `airports.js`, `report.js` | C (keep) | Internal JS global. Not visible. Every deployed `config.js` defines it by this name, so renaming it would break a page whose `config.js` was not redeployed at the same time. Leave it. |
| `web/share/README.md`, `web/airports/README.md` | B | `https://heygate.app/...` example URLs |

### Docs: rewrite to FlightNudge (they describe the current product)

| File | Notes |
|---|---|
| `README.md` | Title "FlyTrack (working name)" -> FlightNudge; "HeyGate" for the iOS app; "FlyTrack on Android, HeyGate on iOS" -> one name; `app.heygate.gmail-check`; "Google matches ... package `app.flytrack`" -> `com.flightnudge.app`. Paths like `ios/FlyTrackCore`, `FlyTrack.xcodeproj`, `-scheme FlyTrack`, `android/app/src/main/kotlin/app/flytrack/...` stay (C). |
| `docs/DEPLOYMENT.md` | product ids, `SHARE_BASE_URL` default, MX for `in.heygate.app` -> `in.flightnudge.com`, migration count (now 01 to 39). Supabase project name `Flytrack` / ref `ovilmvrxgqdaapafqqix` and the `flytrack-*` cron names stay. |
| `docs/GROK_HANDOFF.md` | "FlyTrack ... iOS app is named HeyGate" -> FlightNudge; App Groups to register: only `group.com.flightnudge.app`; product list (5 ids); `SHARE_BASE_URL`; MX. The GitHub repo name `panshulbh16/flytrack` and `FLYTRACK_RULES.md` file name stay. |
| `docs/SPRINT_PLAN.md` | Decision 1 (row in "Decisions needed", line ~280) -> **Decided 2026-12-01: FlightNudge; iOS `com.flightnudge.ios`, Android `com.flightnudge.app`, App Group `group.com.flightnudge.app` (legacy `group.app.flytrack` dropped), domain `flightnudge.com`.** Tick or rewrite the Day 1 item (buy `heygate.app`) and the "[Android] Rename to HeyGate" item; product ids on line ~215; title; `heygate-staging` Supabase project name -> `flightnudge-staging`; remove "drop `group.app.flytrack`" from iOS drop 1 (done here). |
| `docs/design-brief.md` | "HeyGate and HeyTurbulence ..." -> FlightNudge. `ios/FlyTrack/Theme.swift`, `FlyTrackTheme` stay (C). |
| `android/ARCHITECTURE.md`, `ios/ARCHITECTURE.md` | product names, product ids, App Group, URL scheme, applicationId / bundle id. Package / module / file names stay. |
| `docs/gmail-release-checklist.md` | "Android shown as FlyTrack, iOS as HeyGate" -> both FlightNudge; OAuth clients for `com.flightnudge.app` (Android package) and `com.flightnudge.ios` (iOS bundle); consent-screen name `FlightNudge`. |
| `FLYTRACK_RULES.md` | Keep the **file name** (many references). Update the product name in the text; the repo URL stays. |
| `web/share/README.md`, `web/airports/README.md` | URLs (above). |
| `data/terminal-maps/LICENSE.md`, `data/terminal-maps/README.md` | "What this means for FlyTrack" -> FlightNudge; the path `ios/FlyTrack/Resources/TerminalMaps/` stays. |

### Docs: historical (D). Keep old names; add as the first line:

`Renamed to FlightNudge on 2026-12-01; old names below are historical.`

`docs/P1_CONTRACTS.md`, `docs/P2_CONTRACTS.md`, `docs/P2_WAVE2_CONTRACTS.md`, `docs/P3_CONTRACTS.md`,
`docs/P4_CONTRACTS.md`, `docs/CALENDAR_IMPORT_V2_CONTRACTS.md`, `docs/HANDOFF.md` (includes the original naming
shortlist), `docs/FLIGHTY_PARITY.md`, `FLYTRACK_ALERT_PLAN.md`, `docs/superpowers/plans/2026-11-24-gmail-ticket-import.md`,
`docs/superpowers/specs/2026-11-24-gmail-ticket-import-design.md`. For files that start with a `# Title`, put the note
on the line right after the title, or as line 1; pick one way and use it for all of them.

---

## 3. Android (A and B)

### Build / manifest (B)

| File | Change |
|---|---|
| `android/app/build.gradle.kts` | `applicationId = "com.flightnudge.app"` (line 32); `SHARE_BASE_URL` default `https://flightnudge.com/f/` (line 43). **Keep** `namespace = "app.flytrack"`. |
| `android/wear/build.gradle.kts` | `applicationId = "com.flightnudge.app"` (line 19) and update the comment on lines 16 to 18. **Keep** `namespace = "app.flytrack.wear"`. |
| `android/app/src/main/AndroidManifest.xml` | `<data android:scheme="heygate" android:host="tripit" />` -> `flightnudge`; comments at lines 30, 66, 74 to 75. `android:theme="@style/Theme.FlyTrack"` stays (C). FileProvider / startup authorities use `${applicationId}`, so they follow by themselves. |
| `android/wear/src/main/AndroidManifest.xml` | comment line 13 only |
| `android/settings.gradle.kts` | `rootProject.name = "flytrack"` may stay (C). |

### Kotlin (A / B)

| File | Class | Change |
|---|---|---|
| `feature/billing/BillingContract.kt` | B | `PRODUCT_ANNUAL`, `PRODUCT_MONTHLY`, `PRODUCT_TRIP_PASS` |
| `feature/gift/Gift.kt` | B | `PRODUCT_YEAR`, `PRODUCT_TRIP` |
| `feature/tripit/TripIt.kt` | B | `SCHEME = "heygate"` -> `"flightnudge"`, KDoc |
| `feature/share/ShareText.kt` | B | `DEFAULT_SHARE_BASE_URL` |
| `feature/passport/YearInReviewCard.kt` | A | `"FLYTRACK"` wordmark -> `"FLIGHTNUDGE"` |
| `feature/passport/PassportCardSharer.kt` | A | `flytrack-$year-in-review.png` -> `flightnudge-$year-in-review.png` |
| comments only: `TrackedFlight.kt`, `Results.kt`, `SharedContentHolder.kt`, `AuthRepository.kt`, `PlayGmailAuth.kt`, `GmailConnection.kt`, `BillingGateway.kt`, `Entitlement.kt`, `TripItViewModel.kt`, `TripItSettingsSection.kt`, `TripItRepository.kt`, `FlyTrackNavHost.kt` (line 179), `Routes.kt`, `SettingsViewModel.kt`, `SettingsRoute.kt` | doc | product-name / scheme mentions; update for accuracy |

### Strings (A). Every file in both `values/` and `values-hi/` (the translation check script compares the two)

`:app`: `strings.xml` (`app_name`), `strings_airporthealth.xml`, `strings_alertextras.xml`, `strings_billing.xml`
(text, plus `billing_terms_url` / `billing_privacy_url` (B, en only, `translatable="false"`)), `strings_calendar.xml`,
`strings_calendarimport.xml`, `strings_family.xml`, `strings_flights.xml`, `strings_forwarding.xml`,
`strings_friends.xml`, `strings_gift.xml`, `strings_gmail.xml`, `strings_import.xml`, `strings_passport.xml`,
`strings_push.xml`, `strings_radar.xml`, `strings_settings.xml`, `strings_terminalmap.xml`, `strings_tripit.xml`.

`:wear`: `android/wear/src/main/res/values/strings.xml` and `values-hi/strings.xml` (`app_name`, `wear_empty_body`).

Note: `values-hi/strings_gift.xml` `gift_share_english` is English text in the hi file; it gets `FlightNudge`, not the
Devanagari spelling. The same applies to every Latin-script (`*_english`, `*_hinglish`) string.

### Android tests (update to the new names, same behaviour)

| File | Asserts |
|---|---|
| `test/.../tripit/TripItTest.kt` | 20 `heygate://` links, including the upper-case `HEYGATE://` cases (-> `FLIGHTNUDGE://`, keep them: they test case-insensitivity) |
| `test/.../gift/GiftTest.kt` | product ids, gift share messages "HeyGate Pro" (en and Hinglish) |
| `test/.../friends/FriendsTest.kt` | invite texts "HeyGate pe mujhe add karo", "Add me on HeyGate" |
| `test/.../share/ShareTextTest.kt`, `ShareRepositoryTest.kt`, `FakeShareRepository.kt`, `test/.../flights/FlightDetailViewModelTest.kt` | `https://heygate.app/f/` |
| `test/.../calendar/CalendarAndForwardingTest.kt` | `trips+...@in.heygate.app` (4x) |
| `test/.../billing/EntitlementRulesTest.kt` | `heygate_trip_pass[...]`, `heygate_tip_jar` (an arbitrary non-trip-pass id; rename for consistency) |

Tests that read strings through `R.string` follow the resources by themselves. Robolectric tests that compare
rendered text with a literal: grep `test/` for "FlyTrack" after the string change.

---

## 4. iOS (A and B)

### Ids, entitlements, plists (B)

| File | Change |
|---|---|
| `ios/Config/Shared.xcconfig` | `FLYTRACK_BUNDLE_ID = com.flightnudge.ios`; `SHARE_BASE_URL = https:/$()/flightnudge.com/f/` |
| `ios/Config/Secrets.xcconfig.example` | same two values |
| `ios/project.yml` | `bundleIdPrefix: com.flightnudge`; `CFBundleDisplayName` / `INFOPLIST_KEY_CFBundleDisplayName: FlightNudge` (lines 90, 99, 172, 206, 241, 283, 291, 331); usage descriptions 107 / 109 / 111; `BGTaskSchedulerPermittedIdentifiers` `com.flightnudge.app.gmail-check`; `CFBundleURLName: com.flightnudge.app`, `CFBundleURLSchemes: [flightnudge]`; App Groups: lines 148 + 150 (app: only `group.com.flightnudge.app`), 187 (share), 258 (widget), 303 (watch), 343 (complication), with comments 149 / 212 / 355 |
| `ios/FlyTrack/Info.plist` | `CFBundleDisplayName`, `BGTaskSchedulerPermittedIdentifiers`, `CFBundleURLName`, `CFBundleURLSchemes`, 3 usage descriptions. Must match `project.yml` (XcodeGen writes the plist from it). |
| `ios/ShareExtension/Info.plist`, `ios/FlightActivity/Info.plist`, `ios/FlyTrackWidget/Info.plist`, `ios/FlyTrackWatch/Info.plist`, `ios/FlyTrackWatchComplication/Info.plist` | `CFBundleDisplayName` -> FlightNudge. `$(FLYTRACK_BUNDLE_ID)` stays. |
| `ios/FlyTrack/FlyTrack.entitlements` | two groups -> one: `group.com.flightnudge.app` |
| `ios/ShareExtension/Share.entitlements`, `ios/FlyTrackWidget/FlyTrackWidget.entitlements`, `ios/FlyTrackWatch/FlyTrackWatch.entitlements`, `ios/FlyTrackWatchComplication/FlyTrackWatchComplication.entitlements` | `group.com.flightnudge.app` |
| `ios/FlyTrack/en.lproj/InfoPlist.strings`, `ios/FlyTrack/hi.lproj/InfoPlist.strings` | display name `FlightNudge` (both); en usage texts FlightNudge; hi usage texts एयरबॉर्न (section 5.1) |

### Swift constants (B)

| File | Change |
|---|---|
| `ios/FlyTrack/AppConfig.swift` | `appGroup = "group.com.flightnudge.app"` |
| `ios/FlyTrackCore/.../WidgetSnapshot.swift` | `WidgetContract.appGroup = "group.com.flightnudge.app"` (also feeds `WatchContract.watchAppGroup`), comment line 4. `kind = "FlyTrackWidget"` stays (C). |
| `ios/ShareExtension/ShareViewController.swift` | `group = "group.com.flightnudge.app"`, `URL(string: "flightnudge://import")`, comment |
| `ios/FlyTrackCore/.../TripIt.swift` | `callbackScheme = "flightnudge"`, comments |
| `ios/FlyTrackCore/.../Repositories.swift` | `url.scheme?.lowercased() == "flightnudge"`, comment |
| `ios/FlyTrackCore/.../Friends.swift`, `Family.swift`, `Gifts.swift` | scheme checks and `inviteLink` / `familyInviteLink` / `giftRedeemLink`; `Gifts.swift` `productYear` / `productTrip` |
| `ios/FlyTrackCore/.../Billing.swift` | `productAnnual`, `productMonthly`, `productTripPass` (+ comment). `packageTripPass = "trip_pass"` stays. |
| `ios/FlyTrackCore/.../Share.swift` | `defaultBaseURL` |
| `ios/FlyTrackCore/.../GmailNotice.swift` | `backgroundTaskId = "com.flightnudge.app.gmail-check"` |
| `ios/FlyTrackWidget/FlyTrackWidget.swift` | `widgetURL` `flightnudge://flight/...`, comment line 6 |
| `ios/FlightActivity/FlightLiveActivity.swift` | `URL(string: "flightnudge://flight/...")` |
| `ios/FlyTrack/PaywallScreen.swift` | terms / privacy URLs |

Keychain: no `kSecAttrService` / access group / suite name embeds an old id (grep found none), so nothing else to
rename. `UserDefaults(suiteName:)` uses only `WidgetContract.appGroup` / `WatchContract.watchAppGroup`, which follow
the constant.

### Swift UI text (A)

`ios/FlyTrack/PaywallScreen.swift`, `Screens.swift`, `P3Screens.swift`, `P4Screens.swift`, `PassportScreen.swift`
(includes `Text(verbatim: "HEYGATE")`), `FriendsScreen.swift`, `GmailScreens.swift`, `Wave2Screens.swift`,
`IntelScreens.swift`, `CalendarImportScreens.swift`, `ios/FlyTrackWidget/FlyTrackWidget.swift` (2x "Track one in
HeyGate"), `ios/FlyTrackWatch/FlyTrackWatchApp.swift`, `ios/FlyTrackWatchComplication/FlyTrackWatchComplication.swift`,
`ios/fastlane/Fastfile` (`desc` only; `project: "FlyTrack.xcodeproj"`, `scheme: "FlyTrack"` stay).
Comments only: `Services.swift`, `Backend.swift`, `Cache.swift`, `Gmail.swift`, `IntelServices.swift`,
`P4Services.swift`, `WatchSync.swift`, `FlyTrackCore/Model.swift`.

### String catalogs (A)

| File | Keys with the brand | `value`s with the brand |
|---|---|---|
| `ios/FlyTrack/Localizable.xcstrings` | 35 | 45 |
| `ios/FlyTrackWidget/Localizable.xcstrings` | 1 ("Track one in HeyGate") | 1 |
| `ios/FlyTrackWatch/Localizable.xcstrings` | 1 ("Track one in HeyGate on your iPhone.") | 1 |
| `ios/FlyTrackWatchComplication/Localizable.xcstrings` | 1 ("Track one in HeyGate") | 1 |
| `ios/FlightActivity/Localizable.xcstrings` | 0 | 0 |

### iOS tests (FlyTrackCore, `swift test` cannot run here; edit carefully)

`Tests/FlyTrackCoreTests/P4Tests.swift` (TripIt scheme incl. `HEYGATE://`, authorizer scheme `"heygate"`, gift ids,
gift link, "HeyGate Pro" message), `P1Tests.swift` (trip pass / pro ids, share URLs), `Wave2Tests.swift` (invite
links, "Follow my flights on HeyGate", "My HeyGate code is", forwarding addresses), `BehaviorTests.swift`
(`heygate://flight/...`), `P3SearchSocialTests.swift` (family links), `WidgetSnapshotTests.swift` (asserts
`appGroup == "group.app.flytrack"` -> new group; `kind == "FlyTrackWidget"` stays), fixtures `my_gifts.json`
(product ids) and `invite_code_cases.json` (one input text; iOS-only fixture).

---

## 5. Tricky spots

1. **Hindi spelling.** Today every Hindi string writes the brand in Latin script inside a Devanagari sentence. The
   owner gave `एयरबॉर्न`. Rule for this branch: Devanagari sentences (`values-hi` Hindi texts, xcstrings `hi`
   values, `hi.lproj/InfoPlist.strings` usage texts) use `एयरबॉर्न` ("एयरबॉर्न Pro"); the app/display name stays
   `FlightNudge` in every locale (`app_name` in `values-hi`, `CFBundleDisplayName` in `hi.lproj`); Hinglish and English
   texts, including the English strings that live in `values-hi`, use `FlightNudge`. Check every edited Hindi
   sentence still reads well: `HeyGate` was often followed by postpositions (`HeyGate से`, `HeyGate को`,
   `HeyGate में`), which work the same after `एयरबॉर्न`. If the owner prefers the Latin wordmark in Hindi, it is a
   single search-and-replace back.
2. **xcstrings keys change with the source.** The English source string is the key. When `String(localized: "...HeyGate...")`
   changes in Swift, rename the matching key in the catalog **and** the `en` value where one exists, or the `hi`
   translation is silently lost (Xcode shows the English text). Rename the key **in place**: do not move entries to
   a re-sorted position, keep the 2-space ` : ` formatting, and keep the file's final bytes (`"version" : "1.1"\n}`,
   no newline after the brace). Validate with `python3 -m json.tool` after editing. Keys with interpolation
   (`"HeyGate %@"`, `"My %@ in the air: ... Tracked with HeyGate."`) keep their `%@` / `%1$@` order unchanged.
3. **App Group is shared by four processes.** The app writes the widget snapshot and the share-extension inbox; the
   widget, watch app and complication read. `AppConfig.appGroup`, `WidgetContract.appGroup` (and through it
   `WatchContract.watchAppGroup`), `ShareViewController.group`, five `.entitlements` files and six `project.yml`
   entitlement blocks must all say `group.com.flightnudge.app`. One mismatch = an empty widget or a share that never
   arrives, with no error. Today there are two groups (`group.com.flightnudge.app` for share import,
   `group.app.flytrack` for widget/watch); after the rename there is one.
4. **URL scheme in three places per platform.** iOS: `Info.plist` and `project.yml` `CFBundleURLSchemes`, plus every
   Swift scheme check and link builder. Android: `AndroidManifest.xml` `<data android:scheme>` plus `TripItContract.SCHEME`.
   Backend: `_shared/tripit.ts` redirect constants **and** the `startsWith("heygate://tripit/callback")` check in
   `callbackPage()` (miss it and every successful TripIt connect renders the failure page), plus `tripit-callback/index.ts`.
   An app build with the old scheme cannot finish a TripIt connect against the renamed backend. Ship backend and
   apps together; nothing is in a store yet, so no compatibility shim is needed.
5. **BGTask identifier.** `GmailNotice.backgroundTaskId` must equal an entry in `BGTaskSchedulerPermittedIdentifiers`
   (`Info.plist` and `project.yml`), or `BGTaskScheduler.register` traps at launch.
6. **ICS UID domain.** Changing `UID:...@heygate.app` to `@flightnudge.com` changes every event's identity.
   Calendars already subscribed to the feed will drop the old events and add new ones once. Acceptable before
   launch; `ics.test.ts` asserts the exact UID.
7. **Live data needs migration 39.** `app_config.inbound_email_domain` on live is `in.heygate.app` (seeded by
   migration 18); `render_forwarding_address()` hard-codes `in.heygate.app` as its fallback (migration 37);
   `family_owner_eligible()` hard-codes the pro product ids (migration 29); `gift_codes` has an inline CHECK on the
   gift ids (migration 33). Without 39 the apps would show the old forwarding address and the backend would reject
   new gift purchases. SQL test `98_email_import.sql` asserts the seeded default and must expect the new one.
8. **Inbound mail on the old domain.** `extractInboxToken()` has no domain allow-list, so mail to
   `trips+...@in.heygate.app` still resolves; keep one test pinning that. (The MX for the new domain is an ops step:
   DEPLOYMENT.md.)
9. **APNs topic.** `notify.ts` `IOS_BUNDLE_ID` is the APNs topic for alerts and `.push-type.liveactivity`. It must equal
   the new bundle id, or APNs answers `DeviceTokenNotForTopic`. Device tokens registered by an
   `app.heygate.flytrack` build stop working after the switch (new app install anyway).
10. **New ids mean a new install.** `com.flightnudge.ios` (iOS) and `com.flightnudge.app` (Android) are different apps: local data (Room
    `flytrack.db`, DataStore, SwiftData cache, App Group contents) does not carry over, and the anonymous Supabase
    session in the old app's keychain/storage is not visible to the new one. **The owner's lifetime Pro lives on an
    anonymous user in the current install** (SPRINT_PLAN item 1): link Google (or Sign in with Apple) on the old
    build first, or grant Pro to the new user by hand, before deleting the old app.
11. **Outside the repo** (ops, not this branch): Apple developer account (App IDs for the 6 bundle ids, App Group
    `group.com.flightnudge.app`), new `GoogleService-Info.plist` and `google-services.json` for the new ids
    (both gitignored), Google OAuth clients for Gmail (Android package + SHA-1s, iOS bundle), RevenueCat apps and the
    five `flightnudge_*` products, DNS for `flightnudge.com` and `in.flightnudge.com`, hosting of `web/`.
12. **Android `namespace` vs `applicationId`.** Only `applicationId` changes. `R`, `BuildConfig`
    (`app.flytrack.BuildConfig.VERSION_NAME` in `SettingsViewModel.kt`) and all imports stay under `app.flytrack`.
    `:wear` must keep the **same** `applicationId` as `:app` (Wearable Data Layer pairing) and keep its own
    `versionCode` range.
13. **Screenshot previews are regenerated by the unit tests.** `ScreenPreviewTest` writes the 18 tracked PNGs in
    `docs/screenshots/preview/` on every `:app:testDebugUnitTest` run. After the string change they will differ (new
    name on screen). Commit them as part of the rebrand, or restore them, but do not mistake the diff for a regression.
14. **`FLIGHTNUDGE_SHARE_CONFIG`** stays (section 2, web). Future greps for "heygate" will still hit it and the live
    migrations; that is expected.

---

## 6. Class C: must NOT change

| Pattern | Where | Why |
|---|---|---|
| Kotlin package `app.flytrack` / `app.flytrack.*`, `namespace = "app.flytrack"` and `"app.flytrack.wear"`, folder `kotlin/app/flytrack/` | all Android code, proguard rules (`-keep class app.flytrack.**`) | code namespace; owner decision |
| Kotlin names `FlyTrackApp`, `FlyTrackDatabase`, `FlyTrackJson`, `FlyTrackNavHost`, `FlyTrackMessagingService`, `FlyTrackTopBar`, `FlyTrackShell`, `FlyTrackTheme`, `FlyTrackShapes`, `FlyTrackTypography`, `FlyTrackExtraType`, `LocalFlyTrackExtraType`, `FlyTrackExtras`, `FlyTrackDatabaseMigrationTest` | Android | internal |
| `Theme.FlyTrack` style | `values/themes.xml`, `values-night/themes.xml`, manifest | internal resource name |
| Room file name `flytrack.db` (`FlyTrackDatabase.NAME`) | Android | internal; renaming loses local data for nothing |
| Log tags `FlyTrackGmail`, `FlyTrackLive`, `FlyTrackCalendar`, `FlyTrackLeave`, `FlyTrackWear` | Android | internal |
| Intent / notification-group strings `app.flytrack.GMAIL_SUGGESTIONS`, `app.flytrack.TRACK_GMAIL_SUGGESTION`, `app.flytrack.live.DISMISSED` | Android | internal broadcast / group keys, not ids anyone registers |
| MapLibre style names "FlyTrack offline", "FlyTrack radar (offline)", "HeyGate terminal map (offline)", image id `flytrack-plane` | `FlightMapStyle.kt`, `RadarMapStyle.kt`, `TerminalMapStyle.kt` | never shown; renaming is optional and adds nothing |
| `rootProject.name = "flytrack"` | `android/settings.gradle.kts` | may stay |
| Swift module / target / folder names `FlyTrack`, `FlyTrackCore`, `FlyTrackCoreTests`, `FlyTrackWidget`, `FlyTrackWatch`, `FlyTrackWatchComplication`, `FlightActivity`, `ShareExtension`; `FlyTrack.xcodeproj`, scheme `FlyTrack`; `project.yml` `name: FlyTrack` | iOS | owner decision |
| Swift types `FlyTrackWatchApp`, `FlyTrackWidgetBundle`, `FlyTrackWidget`, `FlyTrackWatchComplication`; `FlyTrackCore.` qualified calls; `import FlyTrackCore` | iOS | internal |
| `WidgetContract.kind = "FlyTrackWidget"`, `WatchContract.complicationKind = "FlyTrackWatchComplication"` | `FlyTrackCore` | WidgetKit `kind` strings: internal, and changing them makes users re-add widgets |
| xcconfig / build-setting variable name `FLYTRACK_BUNDLE_ID` (only its value changes) | `ios/Config/*.xcconfig`, `project.yml`, plists | variable name, not visible |
| Env / secret names `FLYTRACK_SECRET_KEY`, `FLYTRACK_PUBLISHABLE_KEY`, `FLIGHT_PROVIDER`, etc. | `supabase/functions/.env.example`, `_shared/supabase-keys.ts`, `tests/billing.test.ts` | owner decision: secret names unchanged |
| Supabase project name `Flytrack`, ref `ovilmvrxgqdaapafqqix`, `supabase/config.toml` `project_id = "flytrack"` | | owner decision |
| pg_cron job names `flytrack-poll`, `flytrack-housekeeping`, `flytrack-airport-weather`, `flytrack-tripit-sync`, `flytrack-terminal-map-prefetch`; function `public.flytrack_housekeeping()` | live migrations 02, 13, 32, 36 | live jobs; renaming means unschedule + reschedule for no user benefit |
| Everything inside migrations 01 to 38 | `supabase/migrations/` | applied on live; never edit |
| Test DB name `flytrack_test` | `scripts/test-sql.sh` | internal |
| `FLIGHTNUDGE_SHARE_CONFIG` | `web/*` | see section 2 |
| Repo name `panshulbh16/flytrack`, file names `FLYTRACK_RULES.md`, `FLYTRACK_ALERT_PLAN.md` | docs | referenced from many places |
| RevenueCat entitlement `pro`, package `trip_pass`, offering `default` | billing code | owner decision |
| Paths in docs and comments such as `ios/FlyTrack/...`, `ios/FlyTrackCore/...`, `android/app/src/main/kotlin/app/flytrack/...` | everywhere | they name real folders that keep their names |

---

## 7. Checks after the edit

```
# Nothing user-visible or permanent left (expect only class C hits and migrations 01-38):
rg -n -i 'heygate|flytrack|group\.app\.' -g '!.git' -g '!supabase/migrations/2026112*' -g '!supabase/migrations/20261201*' \
  | grep -v -E 'app\.flytrack|FlyTrack(Core|Widget|Watch|App|Database|Json|NavHost|Messaging|TopBar|Shell|Theme|Shapes|Typography|Extra)|FLYTRACK_(BUNDLE_ID|SECRET_KEY|PUBLISHABLE_KEY)|flytrack-|flytrack_|FLIGHTNUDGE_SHARE_CONFIG'
# xcstrings still valid JSON, tail unchanged:
for f in ios/*/Localizable.xcstrings; do python3 -m json.tool "$f" >/dev/null && tail -c 3 "$f" | od -c; done
cd supabase/functions && deno test -A
service postgresql start; su postgres -c "bash scripts/test-sql.sh"
cd android && ./gradlew --continue -q :app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest
# (scripts/check-android-translations.py was removed on 2026-12-01: the app is English only)
```
