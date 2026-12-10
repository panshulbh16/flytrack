# Handoff prompt for Codex (updated 4 Dec 2026)

Paste everything below the line into Codex, with this repository (`panshulbh16/flytrack`) attached.

---

You are taking over **Airbourne** (by Voylark), a live flight tracker for iPhone and Android, from another
coding agent. Read this whole brief before changing anything.

## How to work with the owner

- The owner is a solo developer. Explain things in **simple English or Hinglish**, short and concrete.
- **Ask before any big decision** and before anything that changes live systems: applying a database
  migration, deploying Edge Functions, merging into `main`, changing DNS, secrets or store settings.
- **Never hardcode secrets** and never ask for them in chat. Keys live in Supabase secrets, GitHub secrets
  and the owner's local `ios/Config/Secrets.xcconfig` / `android/local.properties` (both gitignored).
- Report honestly: say what was tested, what was not, and what is unverified.
- This repo is **only Airbourne**. The owner's other apps (Roamly / Voykoo, other repos) are separate
  projects: do not touch them unless the owner asks.

## Product decisions already made (do not re-open)

- Name **Airbourne** (with the "u"), by **Voylark**. Website https://airbourne.voylark.com (GitHub Pages
  from `web/` on `main`; DNS on Cloudflare). Permanent ids: iOS bundle id and Android applicationId
  `com.voylark.airbourne`, App Group `group.com.voylark.airbourne`, URL scheme `airbourne://`. Internal
  code names stay `FlyTrack` / `app.flytrack` (not user-visible; do not rename).
- **Global, English only.** No Hindi, no Hinglish, no "India-first" wording, no country setting.
- Design: **Midnight & Pearl** palette, true dark mode, **system fonts only** (no serif, no italics), plain
  wording without aviation jargon. See `docs/UI_LIVELY_SPEC.md`, `docs/UI_FRIENDLY_PASS.md`.
- Free vs Pro (`docs/PRO_TIERS.md`): free = 5 active flights, core alerts, all imports, last 12 months of
  stats; Pro = Rs 499/month, Rs 4,999/year, Trip Pass Rs 99. First flight gets Pro free.
- The stats and history feature is called **Air Time** (never "Passport" in user-facing text), with its own
  look. Android shows a flat route map; iOS also has a globe. Friends' flights live in the Friends tab.
- The owner has a paid **Apple Developer account** and a **Google Play Console** account.

## What is live today

- **Supabase** project ref `ovilmvrxgqdaapafqqix`. Migrations applied: **01 to 42 and 44**.
  Not yet applied: **43** (provider budget), **45** (email forwarding), **46** (account merge) and
  **47** (Apple tokens). Edge Functions are deployed from `main` except the ones those migrations need.
- Real flight data comes from **AeroDataBox via RapidAPI** (free plan, about 600 calls a month, so every
  provider call matters). The mock provider is refused on hosted projects.
- Live and working: route search (about 10 s), terminal maps for 39 airports, Pro tiers (5 free flights,
  slower polling for free flights), English-only alerts, Air Time stats and the flight log, and account
  deletion (`delete-account` function + https://airbourne.voylark.com/delete-account/).
- The owner's own anonymous account has a manual lifetime Pro (`profiles.plan = 'pro'`,
  `pro_until = null`) and tracks 6E 331. Do not remove it.
- Not set up yet (owner actions, all listed in `docs/RELEASE_RUNBOOK.md`): Firebase / APNs push,
  Supabase Auth providers (Apple, Google), RevenueCat products, Cloudflare Email Routing + the email
  worker, the Anthropic key for ticket parsing, App Store Connect record and TestFlight, Play Console app.

## Stack and commands

- Backend: `supabase/` (Postgres migrations, Deno Edge Functions in `supabase/functions`).
  - Deno: `cd supabase/functions && deno test -A`
  - SQL (local Postgres): `su postgres -c "bash scripts/test-sql.sh"` (sort with `COLLATE "C"` in tests:
    CI's database uses `en_US.utf8`).
  - Budget concurrency proof: `scripts/test-budget-concurrency.sh`
- Android: `android/` (Kotlin, Compose, Hilt, Room; modules `:app`, `:wear`).
  `cd android && ./gradlew :app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest`
- iOS: `ios/` (SwiftUI, XcodeGen `ios/project.yml`, logic in the `FlyTrackCore` package).
  `cd ios && xcodegen && open FlyTrack.xcodeproj`; tests `cd ios/FlyTrackCore && swift test`.
- Cloudflare email worker: `cloudflare/email-worker` (`npm test`).
- Website: static files in `web/`; deploys by `.github/workflows/pages.yml` on push to `main`.
- **CI on every pull request:** `mobile-builds.yml` (Android tests + build; iOS `swift test` + an unsigned
  simulator build on Xcode 27) and `backend-tests.yml` (Deno, SQL on postgres:16, worker tests). A green
  PR is the only place iOS gets compiled if you have no Mac. Release CD (from #35):
  `ios-testflight.yml` (tag `ios-v*`), `android-play-internal.yml` (tag `android-v*`), `deploy-backend.yml`.

## Open pull request

- **#30 `feat/accounts-release`** — all CI green, not merged, nothing from it is live:
  - "Save your account": Sign in with Apple (iOS) and Google (both) linked to the current guest; if the
    identity already has an account, sign in and offer to merge the guest's data (`begin_guest_merge`,
    `merge-guest`; migration 46). Apple token revocation on deletion (`apple-token`; migration 47).
  - iOS: entitlements, version numbers, export compliance, `ios/scripts/testflight.sh`.
  - Android: release signing from env / `local.properties`, CI versionCode, R8 rules.
  - `docs/RELEASE_RUNBOOK.md` (every owner step) and `docs/ACCOUNTS_RELEASE_SPEC.md`.
  Merge it only with the owner's OK.

## Tasks, in order

1. **Help the owner verify on a real iPhone.** Nothing has been run on a device since the big UI changes.
   The owner builds `main` (after #30, that branch) in Xcode; fix whatever they report. To run it they need
   `ios/Config/Secrets.xcconfig` with `SUPABASE_URL`, `SUPABASE_ANON_KEY` (the publishable key from the
   Supabase dashboard), `FLYTRACK_BUNDLE_ID = com.voylark.airbourne` and `DEVELOPMENT_TEAM`.
   **Before switching the build to the paid Apple team**, follow `docs/RELEASE_RUNBOOK.md` section (g) so
   the owner's guest account (lifetime Pro, 6E 331) is not stranded.
2. **Quota protection go-live (migration 43).** Ask the owner for the AeroDataBox plan figures on RapidAPI
   (monthly limit, whether some endpoints cost more than 1 unit, reset day). Set `provider_budget_*` and
   `provider_unit_weights` in `app_config` (SQL in `docs/LAUNCH_CORE_SPEC.md`), then with the owner's OK
   apply 43 and deploy the functions listed there. Default is 540 units a month at 1 unit per request.
3. **Email forwarding go-live (migration 45).** Owner does the Cloudflare steps in
   `cloudflare/email-worker/README.md` (Email Routing for `in.airbourne.voylark.com` only — never touch
   voylark.com's own MX records — and `wrangler deploy` with `INBOUND_EMAIL_SECRET`). Then apply 45 and
   deploy `inbound-email` and `parse-ticket`; test with a forwarded booking and a Gmail confirmation.
4. **Accounts go-live (#30).** After merge and the owner's Supabase Auth / Apple / Google setup
   (runbook b, a, d), apply 46 and 47 and deploy `merge-guest`, `apple-token`, `delete-account`.
5. **Push notifications.** Owner creates the APNs key and Firebase apps (runbook a3, c); then set
   `FCM_SERVICE_ACCOUNT_JSON`, unset `PUSH_DRY_RUN`, and test a real push and a Live Activity update.
6. **TestFlight and Play internal test** via the runbook and the release workflows.
7. **Payments:** RevenueCat products and offerings (`docs/SPRINT_PLAN.md` Sprint 6).
8. Remaining sprint items in `docs/SPRINT_PLAN.md` (monitoring alerts, CI hardening, store listings).

## Known traps

- Never edit applied migrations; add new ones and register them in `scripts/test-sql.sh`. Next free
  number after 47 is `20261204000048`.
- Apply migrations to live inside one transaction and record them in
  `supabase_migrations.schema_migrations`. `supabase functions deploy --use-api` works without Docker.
- Do not add polling, tests or scripts that call the real AeroDataBox API.
- Applying migration 43 starts enforcing the budget immediately; set the numbers first.
- On-demand terminal maps outside the prebuilt 39 airports can time out (Overpass is slow from Supabase);
  re-run `.github/workflows/terminal-maps.yml` with more airports instead.
- The owner's iPhone uses an anonymous account today: a reinstall or a signing-team change creates a new
  user. Use the Save-your-account flow (after #30) or `scripts/admin-merge-accounts.sql`; ask first.
- VariFlight (a second flight-data provider) was contacted on 1 Dec for a trial; no reply yet.
