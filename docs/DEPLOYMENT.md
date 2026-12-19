> December 11 security follow-up: backend and email Worker production jobs now require an approved manual workflow dispatch; pushes run checks only. Before any release, follow the Android-first / dedicated-key / Worker-before-backend order in [the security completion status](architecture/security-completion-status.md). Historical deployment notes below are not approval to deploy.

# Live backend (Supabase)

Set up on 23 Nov 2026.

| | |
|---|---|
| Project | `Flytrack`, ref `ovilmvrxgqdaapafqqix` |
| Region | `ap-southeast-1` (Singapore). This replaced the first project in Seoul; Singapore is closer to India. Mumbai (`ap-south-1`) would be closer still. |
| URL | `https://ovilmvrxgqdaapafqqix.supabase.co` |
| Dashboard | https://supabase.com/dashboard/project/ovilmvrxgqdaapafqqix |

## What is deployed (updated 26 Nov 2026: P1 + P2)

**Database:** migrations `20261122000001` to `20261126000020`, all recorded in `supabase_migrations.schema_migrations`.
* Migration `20261124000006` (live_activities) had been applied by hand with a token check Postgres can't evaluate (`{16,512}`), so every Live Activity registration failed. On 26 Nov it was reconciled in place: the check and `register_live_activity` were replaced with the fixed versions and the migration was recorded.
* 07–20 were applied in one transaction, after a full dry run on the live database that was rolled back.
* 7,917 airports and 5 `checkin_rules` are loaded.

**Scheduler (pg_cron)**

| Job | Schedule | What it does |
|---|---|---|
| `flytrack-poll` | every 30 s | `poll-flights`, only when work is due (flight poll, check-in reminder or fog alert) |
| `flytrack-airport-weather` | at :05, :20, :35 and :50 | `refresh-airport-weather`; METAR from aviationweather.gov, verified working from live |
| `flytrack-housekeeping` | nightly | housekeeping |

**Vault:** `project_url` and `cron_secret`.

**Edge Functions (12)**

| JWT required | No JWT (each checks its own secret or is public) |
|---|---|
| `search-flight`, `parse-ticket`, `send-test-push`, `sync-entitlement`, `ack-push` | `poll-flights`, `provider-webhook`, `refresh-airport-weather` (cron secret); `payment-webhook` (signed raw payload), `create-checkout` (verified account); `inbound-email` (worker HMAC plus receiving-MX sender attestation, refuses until configured); `shared-flight` and `calendar-feed` (public, token in URL) |

**Auth:** anonymous sign-ins are on. The Google provider is not configured yet.

**Function secrets set:** `FLIGHT_PROVIDER=mock`, `CRON_SECRET`, `WEBHOOK_SECRET`, `PUSH_DRY_RUN=true`, `ADB_WEBHOOKS=false`.

## Verified on the live project (26 Nov 2026, 20/20 smoke checks)

All of these passed in one run as a fresh anonymous user:
* anonymous sign-up → `search-flight` (6E 2345, mock) → track (RLS)
* the first tracked flight became the free Pro trial
* `flight_view` read
* `create_flight_share` → public `shared-flight` JSON with no PII; a bad token gets 404
* `checkin_rules` (5 rows)
* `get_airport_health('DEL')`
* `my_passport`
* `my_calendar_url` → `calendar-feed` ICS
* `create_friend_invite`
* `my_forwarding_address`
* `flight_forecast`
* `sync-entitlement` (free, trial flight id returned)
* `payment-webhook` rejects an invalid provider signature
* users are refused direct access to `flights` and to `claim_due_flights`

Also checked:
* `poll-flights` returned 200 from cron and sent a check-in reminder (dry run).
* The weather refresh stored 13 metro airports.

Test data left on live: one anonymous test user tracking mock flight 6E 2345 (tomorrow), with a share link, a friend invite and a calendar token.

## To go live (in this order)

First apply the migrations not yet on live, up to `20261202000039_rebrand_airbourne` (the Airbourne rename: forwarding domain `in.airbourne.voylark.com`, `airbourne_*` product ids). Migrations in the repo now run from 01 to 41 (40 = Pro tiers, `docs/PRO_TIERS.md`; 41 = `20261202000041_english_only`: alerts are English only, `profiles.alert_language` is always `en` and old builds that still send `hi` / `hinglish` get no error). Deploy the Edge Functions together with 41, so the English-only alert texts and the column change go live at the same time.

1. **Flight data:** set `ADB_API_KEY` (RapidAPI, AeroDataBox) and change `FLIGHT_PROVIDER` to `aerodatabox`.
2. **Push:**
   * Create a Firebase project.
   * Put `google-services.json` in `android/app/` (gitignored).
   * Set the `FCM_SERVICE_ACCOUNT_JSON` secret, then **remove** `PUSH_DRY_RUN`.
3. **Payments:**
   * Verify India prices for `flightnudge_pro_yearly` (₹2,999), `flightnudge_pro_monthly` (₹399) and `flightnudge_single_flight` (₹99 consumable). Leave the legacy seven-day SKU off sale.
   * See [direct payments](DIRECT_PAYMENTS.md) for the sandbox configuration, store verification, and rollout gates.
4. **Share page:** deploy `web/share/` (`config.js` → `SUPABASE_URL`) to the `SHARE_BASE_URL` host (default `https://flightnudge.com/f/`). Set `SHARE_BASE_URL` in both apps.
5. **Email forwarding:** through the Cloudflare Email Worker; see "Launch core" below (section C). Legacy Postmark/shared-secret automatic imports now return `403 sender_unverified`; the Cloudflare receiving-MX worker must provide HMAC-covered sender attestation. Deploy the new worker before the enforcing backend after staging verification and owner approval.
6. **Cloud ticket parsing:** `ANTHROPIC_API_KEY` is optional. Without it only the rule parsers run (`_shared/ticket-rules`); `parse-ticket` then answers with an empty ticket instead of `not_configured`.
7. **Google sign-in:**
   * Enable the Google provider in Supabase Auth with a Web client ID and secret.
   * Put the Web client ID in `GOOGLE_WEB_CLIENT_ID` in `android/local.properties`.
8. **Accounts (Save your account, Sign in with Apple, merge):** see "Accounts" below and `docs/RELEASE_RUNBOOK.md`.

Secrets are set under Dashboard → Edge Functions → Secrets, or with:

```bash
supabase secrets set --project-ref ovilmvrxgqdaapafqqix NAME=value
```

## FlightNudge rename (migration 50)

Apply `20261210000050_rebrand_flightnudge` with `supabase db push` **before** `supabase functions deploy`. It moves the
forwarding domain from `in.airbourne.voylark.com` to `in.flightnudge.com`, the product ids from `airbourne_*` to
`flightnudge_*`, and `gift_codes_product_id_check` to the `flightnudge_gift_*` ids. The new billing code creates
`flightnudge_gift_*` codes, which migration 39's CHECK rejects. Older `airbourne_*` and `heygate_*` purchases still count.
See `docs/REBRAND_FLIGHTNUDGE.md`.

## Launch core: provider budget, account deletion, email forwarding (migrations 43 to 45)

Contract: `docs/LAUNCH_CORE_SPEC.md`. **Apply the migrations before deploying the functions.** The new function code
calls the RPCs of migration 43 before every provider request and fails closed: without the migration every poll is
deferred and every search answers `provider_budget` (503).

```bash
supabase db push --project-ref ovilmvrxgqdaapafqqix     # 20261203000043_provider_budget, …044_account_deletion, …045_email_forwarding
supabase functions deploy --remote=ovilmvrxgqdaapafqqix --use-api   # includes the new function delete-account
```

New or changed secrets (names only; all optional except where noted):

| Secret | Used by | Meaning |
|---|---|---|
| `OPS_ALERT_WEBHOOK_URL` | `poll-flights` | HTTPS endpoint that gets a JSON `POST` with a `text` field for budget and breaker alerts, e.g. `https://api.telegram.org/bot<token>/sendMessage`. Not set: alerts wait in `public.ops_alerts`. Never logged. |
| `OPS_ALERT_CHAT_ID` | `poll-flights` | Sent as `chat_id` in the alert body (Telegram needs it). |
| `BUDGET_ENFORCE_MOCK` | every function that calls the provider | `true` makes the mock provider go through the budget too (staging tests). Default: the mock is not capped. |
| `ADB_REMAINING_HEADER`, `ADB_LIMIT_HEADER` | the AeroDataBox adapter | Response headers that carry the plan's remaining quota and limit. Defaults `x-ratelimit-requests-remaining` / `x-ratelimit-requests-limit`. |
| `INBOUND_EMAIL_WORKER_SIGNING_SECRET` | `inbound-email` **and** the Cloudflare worker | Fresh dedicated `openssl rand -hex 32` value. Never reuse `INBOUND_EMAIL_SECRET`; weak/missing/reused keys fail closed. Covers original-sender proof and canonical mailbox in the HMAC payload. |
| `INBOUND_EMAIL_SECRET` | legacy inbound HTTP adapters only | Adapter authentication only; cannot authorize original-sender proof or automatic import. |
| `ANTHROPIC_API_KEY` | `inbound-email`, `parse-ticket` | Optional model fallback, asked only when the rule parsers find nothing. |

### A. Provider budget

The cap lives in `public.app_config` and takes effect on the next reservation, no deploy:

```sql
select public.budget_status();                                                             -- what is used, per class, breaker, pending alerts
update public.app_config set value = '900' where key = 'provider_budget_month_units';      -- about 90 % of the plan
update public.app_config set value = '60'  where key = 'provider_budget_day_units';
update public.app_config set value = '15'  where key = 'provider_budget_anchor_day';       -- day of month the provider's quota resets (1 to 28, UTC)
update public.app_config set value = '{"default":1,"airport_departures":2}' where key = 'provider_unit_weights';  -- if an endpoint costs more than 1
update public.app_config set value = '{"poll_pro":0,"poll_free":40,"search":80,"route_search":160,"lookup":240}'
 where key = 'provider_class_floors_month';                                               -- a class runs only while this much of the month is left
update public.app_config set value = 'on'  where key = 'provider_kill_switch';             -- EMERGENCY STOP: no provider call at all
update public.app_config set value = 'off' where key = 'provider_kill_switch';
```

Other keys: `provider_class_floors_day`, `provider_breaker_fail_threshold`, `provider_breaker_cooldown_s`,
`provider_breaker_429_cooldown_s`, `provider_breaker_max_cooldown_s`, `provider_alert_thresholds` (`50,80,100`),
`provider_budget_safety_units`. A bad value is refused by a check constraint; a deleted row falls back to the default.

1. On the RapidAPI dashboard, check the plan's real monthly figure, whether it counts requests or units per endpoint, and
   the reset day. Then set the month and day budgets, the anchor day and, if needed, the weights (SQL above).
2. Optional alerts: create a Telegram bot, then
   `supabase secrets set OPS_ALERT_WEBHOOK_URL="https://api.telegram.org/bot<token>/sendMessage" OPS_ALERT_CHAT_ID="<chat id>"`.
3. Deploy `poll-flights`, `search-flight`, `search-route`, `inbound-email` and the TripIt functions. Run
   `select public.budget_status();` and confirm the numbers move.
4. There is no refund: a reserved unit stays spent whatever the call returned. When the provider is failing, the breaker
   pauses calls by itself (`budget_status() -> 'breaker'`); it closes after one successful probe.

### B. Account deletion

1. Deploy `delete-account` (`verify_jwt = true`; it also verifies the JWT itself, like `search-flight`).
2. Delete a test account on each platform, then `select * from public.account_deletions order by id desc limit 1;`
   (the row holds a hash of the account id, never the id).
3. Play Console → Data safety → account deletion URL: `https://flightnudge.com/delete-account/`.
   App Store Connect review notes: "Settings → Account & plan → Delete account".
4. Deletion requests by email to hello@flightnudge.com (no admin tool yet): in the SQL editor run
   `select public.delete_user_data('<account id>'::uuid, 'support');` then delete the user in Supabase → Authentication → Users.
5. A feature that later stores user files in Supabase Storage must add its bucket prefix to `USER_STORAGE_PREFIXES` in
   `supabase/functions/_shared/delete-account.ts`.

### C. Email forwarding through Cloudflare

1. Keep the dedicated `INBOUND_EMAIL_WORKER_SIGNING_SECRET` in the GitHub production environment and FlyTrack Supabase. Provisioning a key on an undeployed Cloudflare version leaves live traffic unchanged. Never promote a secret-only version as the application release.
2. With rollout approval, dispatch the email Worker release from main before the backend release. The workflow supplies `INBOUND_URL` and the key with the Worker code. Both release jobs require matching signing credentials. The old receiver may defer signed mail until the backend upgrade. Keep the previous Worker and backend versions available for coordinated rollback.
3. Cloudflare dashboard → flightnudge.com → Email → Email Routing: add the **subdomain** `in.flightnudge.com` and let
   Cloudflare add its records for that name only (three `MX` to `route1/2/3.mx.cloudflare.net`, one `TXT`
   `v=spf1 include:_spf.mx.cloudflare.net ~all`). **Do not change the MX records of flightnudge.com itself**
   (hello@flightnudge.com must keep working; send it a test mail afterwards).
4. Routing rules → Catch-all address → "Send to a Worker" → `flightnudge-email` → enable.
5. Deploy `inbound-email` and `parse-ticket`. Check
   `select key, value from public.app_config where key in ('inbound_email_domain', 'inbound_email_template');`
   gives `in.flightnudge.com` and no template (or one for this domain).
6. Test: forward a booking email from a Pro test account, then add the address in Gmail → Forwarding and check that the
   confirmation card appears in the app (`select public.my_forwarding_status()` as that user).
7. Limits: 30 emails per user and UTC day, 8 flights per email, a repeated Message-ID within 7 days is ignored.

## Accounts: save, merge, Sign in with Apple tokens (migrations 46 to 49)

Contract: `docs/ACCOUNTS_RELEASE_SPEC.md` A. Owner steps with where-to-click: `docs/RELEASE_RUNBOOK.md` (a), (b), (g).
Migrations 43 and 45 must be applied first (they are merged but were not live when this was written).

```bash
supabase db push --project-ref ovilmvrxgqdaapafqqix     # …046 to …049 (after 43 to 45)
supabase functions deploy --remote=ovilmvrxgqdaapafqqix --use-api   # new merge-guest, apple-token, apple-revoke-retry; delete-account changed
```

| What | Detail |
|---|---|
| Migration 46 `account_merge` | Tables `guest_merge_tickets`, `account_merges` (service role only). `begin_guest_merge()` (authenticated: the GUEST mints a single-use ticket with its own session, 7 days), `merge_guest_into_account(ticket, target)`, `finish_guest_merge(ticket, target)`, `admin_merge_accounts(from, into)` (service role only), `merge_user_data` (internal). |
| Migration 47 `apple_tokens` | Table `apple_credentials` (service role only, cascades with the user). |
| Migration 48 `account_merge_fixes` | Replaces `merge_user_data`, `merge_guest_into_account`, `admin_merge_accounts` (store events of other users are no longer rewritten; a working TripIt connection beats a pending one; both users' locks are taken). New internal `merge_lock_accounts`, and BEFORE INSERT trigger `merge_guard_guest_write` on `user_flights` and `logbook_legs`: waits for a running merge and refuses (`account_merged`) a guest's insert after its data moved. |
| Migration 49 `apple_revocation_retry` | Table `apple_revocations` (service role only, no foreign key: survives the user). A trigger on `apple_credentials` queues every token deleted without having been revoked (any auth delete). `apple_credential_revoked(user, token)`, `claim_apple_revocations(limit)` (service role). pg_cron job `flytrack-apple-revoke-retry`, hourly at :23, calls the function below through Vault `project_url` / `cron_secret` (only when a row is due). |
| Function `merge-guest` | `verify_jwt = true`. Called by the app as the signed-in account with the ticket; moves the guest's data, deletes the guest, never logs ids. |
| Function `apple-token` | `verify_jwt = true`. Stores the caller's Apple refresh token (always encrypted with `APPLE_TOKEN_KEY`). Answers `stored: false` while the Sign in with Apple key is missing, 503 `token_key_missing` while `APPLE_TOKEN_KEY` is missing (nothing stored: the key is required), 409 `apple_unverified` when the account's Apple ID is unknown or Apple returns none, and 400 `apple_mismatch` (token revoked at once, nothing stored) when the code belongs to a different Apple ID than the account's Apple identity. |
| Function `delete-account` | Now revokes the Apple refresh token before deleting an Apple-linked account. When it cannot (secrets missing, Apple down), the auth delete's cascade queues the token in `apple_revocations` and the deletion carries on. |
| Function `apple-revoke-retry` | `verify_jwt = false`, protected by `x-cron-secret` (= `CRON_SECRET`). Retries the queued revocations with a backoff; gives up (logged) after 8 failed attempts or 30 days. A missing Sign in with Apple key or `APPLE_TOKEN_KEY` is not counted as an attempt. |
| `config.toml` | `[auth] enable_manual_linking = true`; `[auth.external.apple]` with client ids `com.flightnudge.ios,app.heygate.flytrack` (the old id only while the pre-rename build is installed); `[functions.merge-guest]`, `[functions.apple-token]`, `[functions.apple-revoke-retry]`. Auth settings are **not** pushed by a deploy: set them in Dashboard → Authentication (runbook (b)). |

New function secrets (names only): `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_SIGNIN_PRIVATE_KEY` (the `.p8`
contents), `APPLE_BUNDLE_ID` (optional, default `com.flightnudge.ios`), `APPLE_SERVICES_ID` (optional, web only),
`APPLE_TOKEN_KEY` (required; `openssl rand -hex 32`, set once, never changed; also read by `apple-revoke-retry`).

Support: to merge two accounts by hand (for example the owner's signing-team switch), run
`scripts/admin-merge-accounts.sql` with psql (`-v from=<guest id> -v into=<account id>`); it asks before it commits (type `yes`; anything else rolls back).

Check after deploy: `select count(*) from public.guest_merge_tickets;`, `select count(*) from public.apple_credentials;`
and `select count(*) from public.apple_revocations;` answer 0, and
`select jobname from cron.job where jobname = 'flytrack-apple-revoke-retry';` answers one row; then the final checks
at the end of the runbook.

### Tests

```bash
su postgres -c "DB=flytrack_test bash scripts/test-sql.sh"                 # migrations 01 to 47 + supabase/tests/sql
su postgres -c "DB=flytrack_test bash scripts/test-budget-concurrency.sh"  # the cap under 20 parallel sessions
(cd supabase/functions && deno test -A)
```

CI runs the same on every pull request (`.github/workflows/backend-tests.yml`, no secrets needed).

## App configuration (never committed)

Android, `android/local.properties`:

```properties
SUPABASE_URL=https://ovilmvrxgqdaapafqqix.supabase.co
SUPABASE_ANON_KEY=<anon key from Dashboard → Settings → API Keys>
GOOGLE_WEB_CLIENT_ID=
```

iOS: the same two values in `ios/Config/Secrets.xcconfig`.

## Redeploy

```bash
supabase db push --project-ref ovilmvrxgqdaapafqqix          # migrations recorded in schema_migrations
supabase functions deploy --remote=ovilmvrxgqdaapafqqix --use-api   # no Docker needed
```
