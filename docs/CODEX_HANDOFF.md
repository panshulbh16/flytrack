# Handoff prompt for Codex (written 1 Dec 2026)

Paste everything below the line into Codex, with this repository (`panshulbh16/flytrack`) attached.
The second repo, `panshulbh16/panshulbh16.github.io` (the owner's portfolio), is only needed for task 1c.

---

You are taking over **Airbourne** (by Voylark), a live flight tracker for iPhone and Android, from another
coding agent that had to stop. Read this whole brief before changing anything.

## How to work with the owner

- The owner is a solo developer. Explain things in **simple English or Hinglish**, short and concrete.
- **Ask before any big decision** and before anything that changes live systems: applying a database
  migration, deploying Edge Functions, merging into `main`, or changing DNS/secrets.
- **Never hardcode secrets** and never ask for them in chat. Keys live in Supabase secrets and in the
  owner's local `ios/Config/Secrets.xcconfig` / `android/local.properties` (both gitignored).
- Report honestly: say what was tested, what was not, and what is unverified.

## Product decisions already made (do not re-open)

- Name **Airbourne** (with the "u"), by **Voylark**. Website: https://airbourne.voylark.com (live, GitHub
  Pages from `web/` on `main`, DNS on Cloudflare).
- Permanent ids: iOS bundle id and Android applicationId `com.voylark.airbourne`; App Group
  `group.com.voylark.airbourne`; URL scheme `airbourne://`. Internal code names stay `FlyTrack` /
  `app.flytrack` (not user-visible; do not rename).
- **Global, English only.** No Hindi, no Hinglish, no "India-first" wording, no country setting. Fog
  alerts and check-in reminders stay because they are driven by flight data.
- Design: **Midnight & Pearl** palette (midnight #1C2433, ivory #F7F4EE, pearl silver #8E96A3, muted
  status colours, true dark mode). **System fonts only** in the apps (SF Pro / Roboto), no serif, no
  italics. Plain wording, no aviation jargon. See `docs/UI_LIVELY_SPEC.md`, `docs/UI_FRIENDLY_PASS.md`.
- Free vs Pro (`docs/PRO_TIERS.md`): free = 5 active flights, core alerts, all imports, last 12 months of
  stats; Pro = Rs 499/month, Rs 4,999/year, Trip Pass Rs 99. First flight gets Pro free.
- The stats/history feature is called **Air Time**, never "Passport", with our own look (no passport
  imagery). Plan: `docs/AIR_TIME_PLAN.md`.
- Sprint plan to launch (early March 2027): `docs/SPRINT_PLAN.md`.

## What is live today

- **Supabase** project ref `ovilmvrxgqdaapafqqix`: migrations **01 to 40** applied, 22 Edge Functions
  deployed from `main`. Real flight data through AeroDataBox (RapidAPI free plan, about 600 calls a
  month, so every provider call matters). The mock provider is refused on hosted projects.
- Terminal maps for 39 Indian airports are loaded (built by `.github/workflows/terminal-maps.yml`).
- Route search answers in about 10 s. Pro tiers (5 free flights, lite polling) are live.
- The owner's own anonymous account has a manual lifetime Pro (`profiles.plan = 'pro'`,
  `pro_until = null`). Do not remove it.
- Not set up yet (owner actions, see the sprint plan): Apple Developer Program, Play Console, Firebase /
  APNs push, RevenueCat products, Anthropic key for ticket parsing, email forwarding, radar licence.

## Stack and commands

- Backend: `supabase/` (Postgres migrations, Deno Edge Functions in `supabase/functions`).
  - Deno tests: `cd supabase/functions && deno test -A`
  - SQL tests (needs a local Postgres): `su postgres -c "bash scripts/test-sql.sh"`
- Android: `android/` (Kotlin, Compose, Hilt, Room; modules `:app`, `:wear`).
  - `cd android && ./gradlew :app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest`
- iOS: `ios/` (SwiftUI, XcodeGen `ios/project.yml`, logic in the `FlyTrackCore` package).
  - `cd ios && xcodegen && open FlyTrack.xcodeproj`; tests: `cd ios/FlyTrackCore && swift test`
  - **Important:** most recent iOS code was written without a Swift toolchain and has never been
    compiled. If you have macOS, compiling and fixing the iOS app is the single most valuable thing.
- Website: static files in `web/`; deploys by `.github/workflows/pages.yml` on push to `main`.

## Branches and their state

| Branch | State |
|---|---|
| `main` | Matches what is live (backend, website). App UI here is the older green design. |
| `feat/ui-lively` (PR #22, open) | New app UI + friendliness pass, merged with Pro tiers. Android 1,234 tests pass. iOS not compiled. Not merged because iOS is unverified. |
| `feat/global-country` | **Work in progress**, based on `feat/ui-lively`. Removes Hindi/Hinglish and India-first wording; adds migration `20261202000041_english_only.sql`. Backend part built and reviewed (Deno 364 pass, SQL pass). **Android and iOS parts are built but not reviewed and not test-verified.** |
| `fix/site-global` | **Work in progress**, based on `main`. Website with global wording, no Hindi. Not reviewed, no screenshots checked. |
| `feat/air-time` | Based on `feat/ui-lively` + `main`. Contains only `docs/AIR_TIME_SPEC.md` (draft spec, not reviewed, still lists Hindi strings: ignore those). No code yet. |
| Portfolio repo: `feat/airbourne-global` | **Work in progress**: Airbourne card with global wording. Not reviewed. |

Stale PRs #14 and #3 can be closed (superseded).

## Tasks, in order

### 1. Finish "global, English only" (in progress)
a. On `feat/global-country`: review and fix the Android and iOS changes. Nothing user-visible may say
   Hindi, Hinglish, "India-first" or "for India"; no Devanagari text anywhere that ships; the
   alert-language setting is gone; alerts are English. Run Deno, SQL and Android suites; compile iOS if
   you can. Migration 41 must coerce an old app build's `alert_language = 'hi'` to `'en'` without error.
b. On `fix/site-global`: review the website (`web/index.html`, privacy, terms, support, share pages).
   Title and hero must be worldwide ("Flight tracker" not "for India"); remove the "Hindi & Hinglish"
   card; pricing note "Rs 499 / month in India; local pricing in your App Store / Google Play
   elsewhere". Check at 390 px and 1440 px, light and dark.
c. Portfolio `feat/airbourne-global`: review, run `npm run lint`, `npm run test:unit`, `npm run build`.
d. Show the owner screenshots, then with the owner's OK: merge the website and portfolio, apply
   migration 41, deploy the Edge Functions, and merge the app branch.

### 2. Get the new app UI verified and merged (PR #22)
Build `feat/ui-lively` (or `feat/global-country`, which contains it) in Xcode, fix compile errors, run
`swift test`, test on a device. Then merge into `main` with the owner's OK. To run the app the owner
needs `ios/Config/Secrets.xcconfig` with `SUPABASE_URL`, `SUPABASE_ANON_KEY` (the project's publishable
key from the Supabase dashboard) and `FLYTRACK_BUNDLE_ID = com.voylark.airbourne`.

### 3. Build Air Time (Sprint 2)
Follow `docs/AIR_TIME_PLAN.md` (what to build and exit checks) and `docs/AIR_TIME_SPEC.md` on
`feat/air-time` (detailed draft: review it first; English only). Order:
1. Rename every user-facing "Passport" to "Air Time" (apps, share cards, paywall, website, portfolio),
   with a guard test.
2. Backend migration `20261202000042_air_time.sql`: extend `passport_core` (long-haul count, "x around
   the world", most-flown plane, percent delayed, average delay, airline delay ranking, routes, years,
   member since) and add `my_past_flights` (search, sort, paging; free users limited to 12 months).
3. Apps: bottom tabs (My flights, Friends, Air Time) + round Search button + profile menu; Air Time tab
   with year chips; Flight log with search/sort; Route map with flags; Delay report; globe on iOS
   (Android's MapLibre version has no globe: use the flat map); Edit profile; share images.
Two points still need the owner's yes: Android gets a flat map instead of a globe; friends' flights
move from the My flights list to the Friends tab.

### 4. Sprint 1 leftovers (`docs/SPRINT_PLAN.md`)
Global AeroDataBox budget guard with alerts, Sign in with Apple and account merge when the owner moves
to the paid Apple team, account deletion (required by both stores), CI (Linux tests on GitHub Actions,
an iOS build on macOS runners: the repo is public so minutes are free), Firebase push once the owner has
the Apple account.

## Known issues and traps

- Never edit applied migrations (01 to 40); add new ones. Register each new migration in
  `scripts/test-sql.sh`. Numbers 41 and 42 are reserved as above.
- Apply migrations to live inside one transaction and record them in
  `supabase_migrations.schema_migrations`.
- `supabase functions deploy --use-api` works without Docker.
- GitHub Pages custom domain is set in the repo settings; a push to `main` redeploys the site.
- On-demand terminal maps for airports outside the prebuilt 39 can time out (Overpass is slow from
  Supabase's IPs); re-run the `terminal-maps` workflow with more airports instead.
- AeroDataBox free quota is tiny: do not add polling or tests that call the real provider.
- The owner's iPhone build has no push (no Firebase config) and uses an anonymous account: reinstalling
  or changing the signing team creates a new account. Re-grant lifetime Pro to the new user id if that
  happens (ask the owner first).
