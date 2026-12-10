# FlightNudge sprint plan (Dec 2026 to Mar 2027), reviewed version

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker and ships in English for now. Alerts are always English (`profiles.alert_language` is kept for old builds and is always `en`, migration `20261202000041_english_only.sql`). `values-hi`, the iOS `hi` localizations, the alert-language setting and `scripts/check-android-translations.py` no longer exist.

## What I changed from the draft, and why

I checked the draft against the repo (read only) and the four audits. These are the changes that matter most.

1. **Your lifetime Pro would be lost in week 1. Fixed.** The draft said to keep your current install and link Sign in with Apple once it ships. That can't work. `ios/FlyTrack/Backend.swift:16` creates `SupabaseClient(supabaseURL:supabaseKey:)` with the default Keychain storage. Keychain items are tied to the Team ID prefix. When you switch from the free personal team to the paid team (needed for Sign in with Apple, push and App Groups), the app can't read the old session any more. It then creates a new anonymous user, and your flights and Pro stay on `fc9bcdeb…`. New step: before you switch, the agent writes a small account-merge SQL. After the switch you send it the new user id, and it moves your data and Pro across. After that, Sign in with Apple protects you from then on.
2. **Agents can't compile iOS. You are the iOS build step until Xcode Cloud runs.** The agent sessions run on Linux, and there is no `.github` folder. Every iOS change waits for you to build it in Xcode. The draft put about 8 iOS changes in Sprint 1, so I grouped iOS work into one or two build drops per sprint and added an "Owner time" line to every sprint. Xcode Cloud needs the paid account and the App Store Connect record, so it can't run on day 1. Until it does, the agent writes `scripts/ios-build-all.sh`, you run it on your Mac and paste back the log.
3. **Account deletion moves from Sprint 5 to Sprint 2.** The Play Console asks for the Data safety form, which includes an account-deletion URL for apps that create accounts, before you can publish to a **closed** track. Anonymous accounts count as accounts. The draft started the closed test in Sprint 2 but did deletion and Data safety in Sprint 5, so the 14-day clock could not have started. Apple also requires that an app using Sign in with Apple revokes the Apple token when an account is deleted. The draft's deletion task left this out; it is now included.
4. **Play's "App content" forms move to Sprint 2.** Privacy policy, Data safety, content rating, target audience, ads and app access must all be done before the closed test goes out. Sprint 5 now only brings them up to date.
5. **Sprint 1 was overloaded, and it depended on Apple approving you on day 1.** For individuals in India, enrolment can take more than a week when ID checks are slow. Sprint 1 is now just your phone on the paid team, with push, Apple sign-in and safe quota, plus an internal TestFlight build. Friends join through external TestFlight in Sprint 2, after Beta App Review.
6. **Accounts and paperwork with no dependencies start on day 1.** That covers the Play Console account (ID checks take days), the Paid Apps agreement and banking, and the CA call. The draft left payments paperwork until Sprint 3 and Play until Sprint 2. Bank and tax checks are the slowest thing in the whole plan.
7. **The iOS minimum version decision moves from Sprint 6 to Sprint 1.** Friends with an XR or XS can't install a beta that needs iOS 26. I grepped for APIs that only exist in iOS 26 (`glassEffect`, `tabViewBottomAccessory`, SwiftUI `WebView`, FoundationModels, AlarmKit) and found none, and there is no `#available` anywhere. So lowering the floor is probably cheap. Do it before the beta, not just before review.
8. **Captcha changed.** Supabase Auth captcha (Turnstile) also applies to anonymous sign-ins, and native apps would have to show Turnstile in a WebView. That is real work and adds friction on first launch. New approach: a strict per-IP limit on anonymous sign-ins in the Supabase Auth rate limits, the global provider budget, and signed-in-only for the costly features (trial, cloud parsing). Captcha through a WebView only if abuse actually shows up.
9. **The global budget and a basic Telegram alert come before friends, in Sprint 1.** The draft added the ops alerts in Sprint 3, two weeks after friends would already be draining a small paid quota.
10. **Testers no longer hit the search limit.** Anonymous users get 10 searches a day (`search-flight/index.ts:50`, `search-route/index.ts:48`). Beta testers who sign in, or who are on an allowlist, get the signed-in limit of 30.
11. **The Wear OS app is out of v1 alongside the Apple Watch app.** It shares `applicationId com.flightnudge.app` (`android/wear/build.gradle.kts:20`). Wear needs its own form-factor opt-in, screenshots and review. The draft dropped the Apple Watch but said nothing about Wear.
12. **Lite cadence is decided in Sprint 1 and built in Sprint 2, before friends' flights pile up.** The exit check "alert within 3 min" now applies only to Pro and trial flights, because lite cadence makes it impossible for free flights.
13. **Fixed in the cost section:** AeroDataBox on RapidAPI is sold as monthly tiers with included units, not per call. So cost goes up in steps and can't fall below the smallest tier. I added the cash you pay up front and the bundle-id risk, and removed terminal-map prebuild from the launch path (it's a low-priority Pro feature).
14. **Already fine, checked in the repo:** `targetSdk = 36` on `:app` and `:wear`, which meets Play's target-API rule. The paywall has "Restore purchases" (`PaywallScreen.swift:129`). There are no universal-link or app-link entitlements, so changing the domain or the Android id needs no `assetlinks.json` or AASA work.

---

## How this plan works
- Sprints are 2 weeks long. Sprint 1 starts Mon 1 Dec 2026. Public launch in India is targeted for early March 2027.
- Agents can build a lot. **Your time is what limits the plan:** accounts, money, store forms, building iOS in Xcode and testing on phones. Each sprint lists the owner actions first and gives a rough estimate of your hours.
- Size: S = under a day of agent work, M = 1 to 3 days, L = about a week.
- Tags: [iOS] [Android] [Backend] [Web] [CI] [Docs]
- **Definition of done for every task:** every new user-facing string has English and Hindi. Backend changes come with tests. The Linux CI is green. iOS changes are bundled into one "iOS drop" per sprint, which you build with `scripts/ios-build-all.sh`.

| Sprint | Dates | Goal |
|---|---|---|
| 1 | 1 to 14 Dec | Your iPhone runs on the paid team with real push, Apple sign-in and your Pro kept. Quota can't run away. Internal TestFlight build. |
| 2 | 15 to 28 Dec | Friends on TestFlight and Play. Play closed test (14-day clock) started. Account deletion live. Lite cadence and fog TAF. |
| 3 | 29 Dec to 11 Jan | Costs and ops under control (light sprint over the holidays) |
| 4 | 12 to 25 Jan | Import for Indian bookings: OTA emails reach FlightNudge. Apply for Play production access. |
| 5 | 26 Jan to 8 Feb | Store and DPDP compliance finished |
| 6 | 9 to 22 Feb | Payments live end to end, store listings in English and Hindi, iOS submitted by the end of the sprint |
| 7 | 23 Feb to 8 Mar | Review fixes and India-only launch |

---

## Sprint 1 (1 to 14 Dec): your phone, made safe

**Goal:** You use FlightNudge every day on your iPhone with real push alerts, an account that survives a reinstall and your lifetime Pro intact. Nobody can drain the AeroDataBox quota.

**Owner actions (about 8 to 10 hours)**
- [ ] **Day 1:** Enrol in the Apple Developer Program as an individual (Apple ID with 2FA, government ID). It can take 1 day to 2+ weeks. (USD 99/yr, about Rs 8,700)
- [ ] **Day 1:** Create the Google Play Console personal account. Identity checks take days, and nothing depends on this sprint. (USD 25 one-time, about Rs 2,100)
- [x] **Day 1:** Freeze the brand and ids (Decision 1). Done 2026-12-01: FlightNudge on the `flightnudge.com` subdomain (no new domain to buy); every hard-coded URL changed on branch `feat/rebrand-flightnudge`.
- [ ] Point `flightnudge.com` (and `in.flightnudge.com` for forwarded mail) at Cloudflare. Set up Pages and `support@flightnudge.com` with Cloudflare Email Routing. (Free)
- [ ] Decide Decisions 2, 3, 4, 7 and 8 so the agents can start.
- [ ] Upgrade AeroDataBox to the smallest paid tier. From the RapidAPI dashboard, write down the price, the included units and the **units per endpoint**. (About USD 5 to 30/mo, not verified)
- [ ] Do the free-team-to-paid-team switch once the agent's merge script is ready:
  1. Note your current user id. It's `fc9bcdeb…`; tell the agent where it shows in Settings if it does.
  2. Set `DEVELOPMENT_TEAM` and let automatic signing register the bundle ids. **If Xcode says a bundle id "is not available"** (the personal team may already hold it), stop and tell the agent; you may need to pick the final bundle id now.
  3. Install. Send the agent the new anonymous user id. The agent runs the merge and you check your flights and Pro.
- [ ] Once approved: create the APNs Auth Key (.p8). Create the Firebase project with the iOS app, upload the .p8 and add `GoogleService-Info.plist`. Set the `FCM_SERVICE_ACCOUNT_JSON` secret and remove `PUSH_DRY_RUN`. (Free)
- [ ] Turn on the Apple provider in Supabase Auth with your bundle id as the client id, and turn on manual linking. Create a Sign in with Apple key, which is needed to revoke tokens on account deletion. (Free)
- [ ] Once approved: start the **Paid Apps agreement**, bank account, W-8BEN and PAN details in App Store Connect, and enrol in the Small Business Program. Book the CA call (Sprint 2). (Free)
- [ ] Create the App Store Connect app record. Upload the first build to **internal** TestFlight (you only).
- [ ] Run `scripts/ios-build-all.sh` for each iOS drop and paste the log.

**Build work**
- [ ] [CI] Linux CI on GitHub Actions: `deno check`, `deno test`, the SQL tests in a postgres container, Android unit tests plus `assembleDebug`, and the Android Hindi check. (M) **Backend part done 2026-12-02**: `.github/workflows/backend-tests.yml` runs `deno test`, the SQL suite and the budget concurrency test in a postgres container; `mobile-builds.yml` already covers the apps. The Hindi check is obsolete (English only).
- [ ] [CI] `scripts/ios-build-all.sh`: `xcodegen`, `swift test` in FlyTrackCore, and Debug and Release builds of every remaining target with signing off. It prints a short summary to paste back. Use it to find and fix "Command Ld failed", which is often Firebase linked into an extension. (M)
- [ ] [Backend] Account-merge SQL (one-off, reviewed before it runs): move user_flights, friends, shares, forwarding, calendar and tripit tokens, and plan/pro_until from the old user id to the new one. (S)
- [x] [Backend] Global AeroDataBox budget. Daily and monthly units in `app_config`, and a `reserve_provider_units` RPC before every provider call. Priority order: tracked polls, then search, then route search, then aircraft lookup. Add a kill switch, a circuit breaker on 429s, and a Telegram message at 50/80/100% plus a heartbeat ping from poll-flights. (M) **Done 2026-12-02 on `feat/launch-core`** (migration 43, `docs/LAUNCH_CORE_SPEC.md` A; alerts through `OPS_ALERT_WEBHOOK_URL`). Not included: the heartbeat ping.
- [x] [Backend] Record units per endpoint in `provider_calls` using your measured weights, and save the RapidAPI `x-ratelimit-*` headers. (S) **Done 2026-12-02** (`provider_calls.budget_class` / `reserved_units`, weights in `app_config` `provider_unit_weights`, the rate-limit headers go to `budget_status()`).
- [ ] [Backend] Fix the search-route timeout. Return results from the snapshot and ingest only the flight the user taps Track on (or use one bulk upsert RPC). No alert fan-out from search. Default cap of 50, and a test that DB calls are O(1). (M)
- [ ] [Backend] Per-IP rate limit on anonymous sign-ins (Supabase Auth rate limits). Beta allowlist so testers get the 30-a-day search limit. (S)
- [ ] [Backend][iOS] Server feature flags. Radar, TripIt, email forwarding, Gmail, gifts and the paywall stay off until configured. (S)
- [ ] [iOS] **iOS drop 1:** Sign in with Apple (ASAuthorizationAppleIDProvider, then Supabase `linkIdentity` keeping the same user id); a "save your account" prompt after the first tracked flight; the feature flags; Crashlytics; remove the Watch and complication targets from v1 (Decision 8); lower the deployment target (Decision 7); automatic build numbers. (M)
- [ ] [iOS] Check push end to end: a `devices` row, a test push, and a Live Activity remote update. (S)
- [ ] [Web] Privacy policy (short v1 that matches the real data flows), support page and share page on Cloudflare Pages. Fix the placeholder in `web/share/config.js`. (S)
- [ ] [Docs] Rewrite DEPLOYMENT.md and GROK_HANDOFF.md to match what is live: migrations 01 to 38, 22 functions, real AeroDataBox, secret names only. (S)

**Exit criteria**
- Your phone is on the paid team, your flights and lifetime Pro are intact, and Apple sign-in is linked.
- After you delete and reinstall, signing in with Apple restores your flights and Pro.
- Your phone has a `devices` row. A real gate or delay change on a Pro flight reaches the lock screen within 3 minutes.
- Route search DEL to BOM on a cache miss returns in under 10 s.
- With a tiny test budget, polls stop at the cap and a Telegram alert arrives.
- Linux CI is green, and `ios-build-all.sh` builds every v1 target in Release.

**Risks**
- Apple approval is slow, so the Firebase and APNs steps slip. Backend work doesn't depend on Apple.
- The personal team may already hold the bundle id. Check this in the first Xcode session after approval.
- Firebase SPM link errors in the extensions. The build script finds them.

---

## Sprint 2 (15 to 28 Dec): friends beta, and the Play clock starts

**Goal:** 5 to 10 friends on iPhone (external TestFlight) and 12 or more Android testers in a Play **closed** test, with account deletion live.

**Owner actions (about 10 to 12 hours)**
- [ ] TestFlight external group. Fill in the beta description, feedback email and privacy URL, and submit for Beta App Review (about 1 day, maybe slower over the holidays).
- [ ] Add the Android app to Firebase **with the final package id** (after the rename below) and download `google-services.json`.
- [ ] Create the upload keystore and back it up offline, with its password in a password manager. Turn on Play App Signing.
- [ ] Google Cloud OAuth: consent screen, plus a Web client and an Android client with the debug, upload and Play-signing SHA-1s. Turn on the Supabase Google provider.
- [ ] Play Console app content, **before the closed test**: privacy policy URL, Data safety (include the account-deletion URL), IARC content rating, target audience 18+, ads = No, app access ("no login needed"), and the foreground-service and calendar declarations if asked. Distribution: India.
- [ ] Recruit **15 or more Android testers** (Android phones and Google accounts; iPhone friends don't count) into a Google Group. Start the closed test and write down day 1.
- [ ] Killed-app push test on 2 or 3 OEM phones (Xiaomi, Vivo, Samsung).
- [ ] CA call about GST and income tax. Finish W-8BEN and banking with the CA's input. (About Rs 3,000 to 15,000)
- [ ] Create the `flightnudge-staging` Supabase project. (Free)

**Build work**
- [x] [Android] Rename to FlightNudge and set the final applicationId `com.flightnudge.app` for `:app` and `:wear` (Decision 1) before anything is uploaded. Done on `feat/rebrand-flightnudge`.
- [ ] [Android] Remove `:wear` from the release bundle for v1. (S)
- [ ] [Android] Release signing from `local.properties` or env, plus automatic versionCode. Check 16 KB page alignment of the native libraries (ML Kit) with APK Analyzer. (S)
- [ ] [Android] Google sign-in through Credential Manager, linking to the anonymous user. Test-push button, plus a battery and autostart guide for each OEM. Crashlytics. A connectivity listener so the app refreshes when the network comes back. (M)
- [x] [Backend] `delete-account` Edge Function: revoke the Apple token, delete the auth user (FK cascades exist), clear the leftovers, delete the RevenueCat customer, log it. Add an SQL test that no user rows are left. (M) **Done 2026-12-02 on `feat/launch-core`** (migration 44; RevenueCat deletion runs when `REVENUECAT_SECRET_API_KEY` is set; the Apple token revocation hook is in place and empty until Sign in with Apple exists).
- [x] [iOS][Android] In-app "Delete account", with a note that subscriptions must be cancelled in the store. This is iOS drop 2. (S) **Built 2026-12-02 on `feat/launch-core`** (`docs/LAUNCH_CORE_SPEC.md` B.5).
- [x] [Web] Web page for account-deletion requests (the URL Play asks for). (S) **Done 2026-12-02**: `web/delete-account/` → https://flightnudge.com/delete-account/.
- [ ] [Backend] Lite cadence for free flights (about 20 to 25 calls per flight) and full cadence for Pro and trial. On-demand refresh when a free user opens a flight. Update the simulator. (M)
- [ ] [Backend] Free cap of 20 active flights, and the trial only for signed-in users (Decision 3). Update the "unlimited" wording in both apps. (S)
- [ ] [Backend] Fog v2: TAF forecast so warnings come **before** fog arrives (DEL, LKO, JAI, VNS, ATQ), plus RVR groups from Indian METARs. (M)
- [ ] [iOS][Android] Debug builds use staging with the mock provider. Release builds use prod. (S)
- [ ] [CI] Nightly `supabase db dump` to an encrypted private Cloudflare R2 bucket. iOS Hindi check script. (S)

- [ ] [Backend][iOS][Android] **Air Time** (the stats and history feature, renamed from Passport; owner's Flighty recording, 1 Dec; full list and exit checks in `docs/AIR_TIME_PLAN.md`): rename every user-facing "Passport": bottom tabs + Search button + profile menu; year tabs; summary card with long-haul and "x around the world"; delay card and full Delay report (percent delayed, hours lost, worst delay, airline ranking); most-flown aircraft; Past flights with search, sort/group and density toggle; route map with flags; 3D globe; share images. (L)
- [ ] [Backend][iOS][Android] Country setting and India-only Hindi/Hinglish (`docs/GLOBAL_COUNTRY.md`), global wording everywhere. (M)

**Exit criteria**
- An AAB is on the closed track and 12 or more testers have opted in. Day 1 of 14 is logged.
- 5 or more iPhone friends are tracking at least 1 flight each.
- Deleting a test account leaves 0 user rows (CI test), and the web deletion URL loads.
- A killed-app push arrives on at least 2 OEM phones.
- A test TAF that forecasts visibility under 1000 m creates a warning before fog is observed.
- Debug builds never call prod. One backup has been restored into a scratch project.

**Risks**
- Holidays: testers are slow to opt in and Beta App Review is slower. Recruit spares.
- Play reviews new accounts' first closed release, which can take several days.
- If a tester leaves, the 14-day count may restart. Keep 15 or more.

---

## Sprint 3 (29 Dec to 11 Jan): costs and ops (light holiday sprint)

**Goal:** You see and control cost per user, and you hear about any breakage within 10 minutes.

**Owner actions (about 3 to 4 hours)**
- [ ] Healthchecks.io check for the heartbeat. (Free)
- [ ] Follow up the Apple banking and tax checks, and set up the Play payments profile (individual, Indian bank account).
- [ ] Check the check-in rules for AI, IX, QP and SG and the minimum connection times against airline websites.

**Build work**
- [ ] [Backend] `ops_health()` run by pg_cron every 10 minutes, posting to Telegram. It checks the poll backlog, 429s, push failure rate, failed cron and pg_net runs, Edge 5xx, RevenueCat webhook failures, DB size and invocations. (M)
- [ ] [Backend] Don't poll flights no one can be alerted about (no device, or not seen in 30 days). Put them on lite cadence or pause them. Clean up dead anonymous users (no device and no activity for 60+ days). (S)
- [ ] [Backend] Retention: purge orphan route-search flights, old quota rows and old events. Roll `provider_calls` up into daily totals. (S)
- [ ] [Backend] Coverage probe on real data (gate, belt and terminal fill rates in India). Check the airport-departures and aircraft endpoints. (S)
- [ ] [Backend] Curated airline-to-terminal fallback for DEL, BOM, BLR, HYD, MAA and CCU. (S)
- [ ] [CI] SQL checks that every table has RLS and every SECURITY DEFINER sets `search_path`. Add gitleaks. (S)
- [ ] [Backend] Turn the Google nonce check back on (`skip_nonce_check = false`), or write down why not. (S)

**Exit criteria**
- The simulator shows 25 or fewer calls per free flight.
- A fake 80% budget or a stopped cron triggers Telegram within 10 to 15 minutes.
- Coverage results are recorded in DEPLOYMENT.md.

---

## Sprint 4 (12 to 25 Jan): import for Indian bookings

**Goal:** A Flipkart, MMT, Cleartrip, Goibibo, ixigo, Yatra or EaseMyTrip email adds the flight on its own.

**Owner actions (about 5 hours)**
- [ ] **Apply for Play production access** once the 14 days are done (about 29 Dec to 12 Jan) and answer the questionnaire. Review can take about 7 days.
- [ ] Cloudflare Email Routing catch-all for `in.<domain>`, sent to a Worker.
- [ ] Get an Anthropic API key and set a monthly spend limit. (About Rs 100 to 500/mo at first)
- [ ] Collect 10 to 20 real OTA emails and PDFs. Redact names and PNRs.

**Build work**
- [ ] [Backend] Cloudflare Email Worker adapter that sends mail to `inbound-email`. (M)
- [x] [Backend] Detect `forwarding-noreply@google.com` and push the Gmail confirmation code to the user. (S) **Done 2026-12-02** without a push: the link and code are stored and shown in the app (`my_forwarding_status()`, migration 45).
- [x] [Backend] Sender check on forwarding addresses. Gmail auto-forward keeps the original `From`, so check the envelope sender or DKIM against the user's verified address. (S) **Done 2026-12-02 in the form that works for anonymous users** (`docs/LAUNCH_CORE_SPEC.md` C.5): bounces and auto-replies ignored, 30 emails a day per user, duplicates by Message-ID dropped, the worker rejects every other address. A per-user allow-list of senders is not built.
- [ ] [Backend] Parsers and fixtures for each OTA: rules first, LLM as fallback. Signed-in users only, plus a global daily parse cap. (M)
- [ ] [iOS][Android] When calendar import finds 0 flights, offer "Forward your booking email" with Gmail filter steps. DPDP consent screen for forwarding. Turn the forwarding flag on. This is iOS drop 4. (S)
- [ ] [Backend] Schedule leave-by reminders for every Pro flight, not only after the detail screen is opened. (S)

**Exit criteria**
- All 7 OTA samples create the right flight, with tests in CI.
- A Gmail auto-forward filter can be switched on from start to finish.
- Mail from a stranger to someone else's address is rejected.

---

## Sprint 5 (26 Jan to 8 Feb): compliance finished

**Goal:** Everything Apple, Google and the DPDP Act check is done and consistent.

**Owner actions (about 5 hours)**
- [ ] Approve the full privacy policy and terms in English and Hindi. Lawyer review is optional. (Free, or Rs 10,000 to 30,000)
- [ ] Choose the DPDP grievance contact name and email.
- [ ] App Store privacy label and age-rating questionnaire. **Update** Play Data safety to match the final policy.

**Build work**
- [ ] [Web] Full privacy policy (every processor: Supabase in Singapore, AeroDataBox, Anthropic, Firebase, RevenueCat, the stores, Cloudflare, OSM; retention; grievance contact; 18+), terms, and Hindi versions. (S)
- [ ] [iOS] Accurate `PrivacyInfo.xcprivacy` for the app, plus manifests for the widget, share and activity extensions. (S)
- [ ] [iOS][Android] Friends consent screen, grievance contact in Settings, 18+ statement at first run, and an open-source licences screen. (S)
- [ ] [Backend] Rate limit on friend-invite codes (return error codes and count failures). Restrict `flight_view` without breaking share pages. Revoke share links when a flight is archived. (M)
- [ ] [Backend] Check-in rules for 9I, S5, IC, EK, QR, SQ, EY, TG and UL, each with a `verified` flag. (S)
- [ ] [Docs] One cross-check table: manifest vs label vs Data safety vs policy. (S)

**Exit criteria**
- The privacy, terms, support and delete URLs load in English and Hindi.
- Xcode's privacy report has no missing reasons, and the four sources agree.

---

## Sprint 6 (9 to 22 Feb): payments, listings, iOS submission

**Goal:** A real purchase unlocks Pro on both stores, the listings are ready, and the iOS build is submitted by 22 Feb.

**Owner actions (about 10 hours)**
- [ ] Confirm the Paid Apps agreement is active and Play payments are verified.
- [ ] Create the products using the chosen types (Decisions 5 and 6): `flightnudge_pro_yearly` Rs 4,999 and `flightnudge_pro_monthly` Rs 499 in one group, plus `flightnudge_trip_pass` Rs 99. Add a review screenshot for each IAP.
- [ ] RevenueCat: entitlement `pro`, offering `default`, the ASC IAP key, the Play service account, the webhook auth and the secret API key. Put the `appl_`/`goog_` keys in config.
- [ ] Sandbox purchase, refund and restore on both platforms.
- [ ] Move Supabase to Pro. (USD 25/mo, about Rs 2,200)
- [ ] Approve the screenshots and listing text. **Submit iOS for review with the IAPs attached** (the first subscriptions must go in with an app version).

**Build work**
- [ ] [Backend] The webhook ignores `environment = SANDBOX` except for an allowlist (you and the reviewers). Check that grants work for the chosen product types. (S)
- [ ] [iOS][Android] The paywall turns on only when offerings load. Restore after a reinstall. Gifts hidden. (S)
- [ ] [iOS][Android] Store assets: 6.9-inch iPhone screenshots, Play phone screenshots, a 512 px icon and a 1024x500 feature graphic, in English and Hindi. (M)
- [ ] [Docs] Listing text and review notes: no login needed, a sample flight, why background modes and push are used, and how to see Pro. (S)
- [ ] [CI] Xcode Cloud workflow for TestFlight uploads. fastlane supply or gradle-play-publisher for Play. (S)

**Exit criteria**
- A sandbox purchase sets `is_pro` within 1 minute. Restore works and a refund removes Pro.
- A sandbox purchase that isn't on the allowlist does not grant Pro on prod.
- The iOS build is in review.

**Risks**
- Banking or tax checks still pending means products are hidden. This is why that work started in Sprint 1.

---

## Sprint 7 (23 Feb to 8 Mar): review fixes and launch

**Goal:** Live on both stores, India only.

**Owner actions**
- [ ] Answer App Review messages the same day. Release Play to production (access granted in Sprint 4).
- [ ] India-only distribution on both stores.
- [ ] Check Telegram and Crashlytics every day of launch week. Post in WhatsApp groups and travel communities.

**Build work**
- [ ] [All] Fix review rejections quickly. Keep agent time free for this. (M)
- [ ] [Backend] Raise the AeroDataBox budget and tier for launch traffic, with degraded mode ready. (S)
- [ ] [Docs] Launch runbook: pause polling, roll back a function, re-grant or merge Pro, restore a backup. Plus a hotfix branch. (S)

**Exit criteria**
- Both apps are public in India. In week 1, crash-free sessions are above 99%, the budget never hits 100%, and Pro alert lag is under 3 minutes at p90.

---

## After launch (backlog, in order)
1. DGCA on-time data for each airline. [Backend][apps] M
2. iOS Notification Service Extension. [iOS] M
3. AeroDataBox webhooks: first verify the webhook subject and add an atomic update. [Backend] M
4. Apple Watch and Wear OS apps, plus two-way calendar sync on iOS. [iOS][Android] M
5. Terminal maps prebuilt offline for the top 20 airports, with on-demand Overpass kept off. [Backend] S
6. Crowdsourced security and DigiYatra queue times. M
7. WhatsApp "has landed" alerts (Business API). L
8. Seat maps. M
9. Radar, only after a licence check, a shared cache, a 30-second refresh and a global spend cap. M
10. Gmail OAuth import, once revenue covers CASA. L
11. TripIt. S
12. A second data source to verify alerts. L
13. Calendar feed TTL of 3 to 6 hours or a Cloudflare cache. Pin Edge Functions to the database region. S
14. Captcha through a WebView, if anonymous abuse appears. S
15. An organisation account, once revenue justifies it.

---

## Decisions needed from you (by the end of week 1 unless noted)

| # | Decision | Recommended |
|---|---|---|
| 1 | Brand and ids (permanent after the first upload) | **Decided 2026-12-01: FlightNudge** (store name "FlightNudge: Flight Tracker", Hindi एयरबॉर्न). iOS `com.flightnudge.ios` (Apple reports `com.flightnudge.app` unavailable), Android `com.flightnudge.app` (`:app` and `:wear`), App Group `group.com.flightnudge.app` (legacy `group.app.flytrack` dropped), URL scheme `flightnudge://`, domain `flightnudge.com`. See `docs/REBRAND_FLIGHTNUDGE.md`. |
| 2 | Free polling cadence | Lite for free flights (about 20 to 25 calls) and full for Pro and trial |
| 3 | Free limits | 20 active flights. Trial only for signed-in users. |
| 4 | Login | iOS: Apple in v1 (Google optional later). Android: Google. Anonymous start with a prompt to link. |
| 5 | Trip pass type | iOS: non-renewing subscription. Play: one-time product. Decide by Sprint 5. |
| 6 | Gifts | Not in v1 |
| 7 | Minimum iOS | iOS 17, done in Sprint 1 (no iOS 26-only APIs found) |
| 8 | Watch apps (Apple Watch and Wear OS) | Not in v1. Widgets and Live Activity stay. |
| 9 | Sandbox grants Pro | No, except an allowlist |
| 10 | Radar, Gmail OAuth, TripIt | Off behind flags |
| 11 | Staging | Yes, a free second project with mock data |
| 12 | Markets | India only |
| 13 | Family plan | Members' flights get lite cadence outside hot windows |
| 14 | iOS CI | A local script now, Xcode Cloud once the account exists |

---

## Money

**Up front, December:** Apple about Rs 8,700, Play about Rs 2,100, domain about Rs 1,000 to 1,700, and the CA call Rs 3,000 to 15,000, for a total of **about Rs 15,000 to 27,500**. After that, AeroDataBox's smallest tier from December (about USD 5 to 30/mo, not verified), and Supabase Pro from February.

**Monthly running cost (Rs, approximate)** at USD 0.002 per call (a guess), Rs 86 per USD, 4% of users paying, about Rs 300 net per payer per month (after 18% GST and 15% store fee).

| Item | 100 users | 1,000 users | 10,000 users |
|---|---|---|---|
| Apple (spread over 12 months) | 725 | 725 | 725 |
| Domain | 120 | 120 | 120 |
| Supabase Pro | 2,200 | 2,200 | 2,300 |
| AeroDataBox, lite cadence* | 800 (in practice the tier minimum) | 8,000 | 81,000 |
| AeroDataBox, current cadence (comparison) | 2,300 | 23,000 | 2,30,000 |
| Anthropic parsing (guess) | 100 | 500 | 3,000 |
| Firebase, Crashlytics, Cloudflare, healthchecks | 0 | 0 | 0 |
| RevenueCat | 0 | 0 | 0 (near the USD 2.5k limit) |
| **Total, lite cadence** | **about 3,900** | **about 11,500** | **about 87,000** |
| Total, current cadence | about 5,400 | about 26,500 | about 2,36,000 |
| Revenue (4% paying) | about 1,200 | about 12,000 | about 1,20,000 |

\*RapidAPI sells AeroDataBox as monthly tiers with included units, so the real cost goes up in steps and can't drop below the smallest paid tier. Every AeroDataBox number scales with the real price per unit, which you measure in Sprint 1. With lite cadence you break even at about 1,000 users. With the current cadence every user costs money. Income tax on profit isn't included.
