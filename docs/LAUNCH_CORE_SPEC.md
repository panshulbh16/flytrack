# Launch core: binding contract

Status: plan for four builders (branch `feat/launch-core`). Written 2 Dec 2026 after reading the code named in
each section. Four workstreams, built in parallel without talking:

| | Workstream | Why |
|---|---|---|
| A | Provider quota protection | The AeroDataBox plan has about 600 calls a month. It must never run out by surprise. |
| B | Account deletion | Required by App Store 5.1.1(v) and Google Play. |
| C | Email forwarding through Cloudflare | Booking emails become tracked flights without a paid mail provider or an LLM key. |
| D | Air Time leftovers | The steps after the MVP line of `docs/AIR_TIME_SPEC.md`. |

Rules that bind every builder:

1. **English only.** One key per platform, one English text. No Hindi anywhere. The product is global: no copy
   may assume India (no "IndiGo, MakeMyTrip" lists in new strings).
2. **Design:** Midnight & Pearl tokens, system fonts, plain wording (`docs/UI_LIVELY_SPEC.md`,
   `docs/UI_FRIENDLY_PASS.md`). No new third-party dependency in either app. The Cloudflare worker may use
   `postal-mime` (and `wrangler` as a dev tool), nothing else.
3. **Migrations 01 to 42 are live and are never edited.** New ones are 43, 44, 45 (names in section 0.2), each
   registered in `scripts/test-sql.sh` after 42, in order.
4. **Nobody commits, pushes, deploys or calls live services or real providers.** Tests use fakes and fixtures.
5. **Every provider call matters.** No builder adds a provider call. Nothing in the apps may trigger more
   searches than today.
6. **The server decides.** Apps show what the server says; they never count quota or guess plan state.
7. **MVP first.** Each workstream has an explicit MVP list. Finish every MVP item of your part, with tests
   green, before any "after the MVP line" item. A control that belongs to a later item is not drawn at all
   until it works (no dead buttons).
8. iOS cannot be compiled locally: write conservative Swift 6 and re-read it as the compiler would. New iOS
   strings follow the existing pattern `String(localized: "English text")` (the English text is the key in
   `Localizable.xcstrings`). Android strings go in the named `strings_*.xml` file.
9. On a contradiction, take the more conservative reading and list it in your summary.

---

## 0. Ownership and shared facts

### 0.1 Exact file ownership

| Builder | Owns | Must not edit |
|---|---|---|
| Backend | `supabase/**`, `scripts/**`, `.github/workflows/backend-tests.yml` (new), `docs/**` | everything else, including migrations 01 to 42 and the other workflow files |
| Android | `android/**` | everything else |
| iOS | `ios/**` | everything else |
| Web | `web/**`, `cloudflare/**` (new) | everything else |

### 0.2 New backend files (Backend builder)

| File | Workstream |
|---|---|
| `supabase/migrations/20261203000043_provider_budget.sql` | A |
| `supabase/migrations/20261203000044_account_deletion.sql` | B |
| `supabase/migrations/20261203000045_email_forwarding.sql` | C |
| `supabase/tests/sql/99z2_provider_budget.sql`, `99z3_account_deletion.sql`, `99z4_email_forwarding.sql` | A, B, C (picked up by the `[1-9]*.sql` glob) |
| `scripts/test-budget-concurrency.sh` | A |
| `supabase/functions/_shared/budget.ts`, `ops-alerts.ts` | A |
| `supabase/functions/delete-account/index.ts`, `_shared/delete-account.ts` | B |
| `supabase/functions/_shared/ticket-rules/**`, `_shared/email-cloudflare.ts`, `_shared/gmail-confirmation.ts` | C |
| `supabase/functions/tests/budget.test.ts`, `delete-account.test.ts`, `ticket-rules.test.ts`, `email-cloudflare.test.ts`, `tests/fixtures/email/booking/*.ts` | A, B, C |
| `.github/workflows/backend-tests.yml` | CI (section 5) |

`scripts/test-sql.sh`: append the three migrations to the file list directly after
`…042_air_time.sql` and before `supabase/seed.sql`.

### 0.3 What the code looks like today (verified)

- **Every provider HTTP request goes through one method:** `AeroDataBoxProvider.request()` in
  `supabase/functions/_shared/providers/aerodatabox.ts`. Call sites of the provider interface:
  `engine.ts` `pollFlight` → `getFlight` (poller), `maybeFetchAircraft` → `getAircraft`, `maybeLinkInbound` →
  `getFlightsByRegistration` (once or twice), `maybeManageWebhook` → `subscribe` / `unsubscribe`,
  `searchFlight` → `getFlight`; `past-search.ts` → `getFlight`; `route-search.ts` → `getAirportDepartures`
  (two 12-hour windows, each retried once on 429). `searchFlight` is also reached from `inbound-email` and
  TripIt sync (`tripit-deps.ts`). `radar`, `terminal-map` and `refresh-airport-weather` use other sources and
  are **not** part of the budget.
- Metering today: `provider.onCall` → `repo.logProviderCall` → table `provider_calls` (no FK on `user_id`).
  Per-user limits: `reserve_search_quota` / `reserve_search_units` (`search_quota_usage`), unchanged.
- `app_config(key, value)` is service-role only (migration 18).
- Users: anonymous Supabase accounts; Google linking exists; Sign in with Apple comes later. Sign-out already
  wipes local data on both platforms (iOS `Backend.signOut()` → `wipeUserData()`; Android `AuthRepository`).
- There are **no Supabase Storage buckets with user files** (checked: no bucket is created in any migration
  and no function writes user objects).
- `parse-ticket` today needs `ANTHROPIC_API_KEY`; there is no rule-based parser. `inbound-email` accepts a
  provider-neutral JSON body or Postmark's, authenticated by `INBOUND_EMAIL_SECRET`.
- Forwarding is Pro (`docs/PRO_TIERS.md` line 62). It stays Pro.
- Air Time: Android already draws all three share images (`ShareCardKind.SUMMARY, ROUTE_MAP, DELAY_REPORT`);
  iOS draws only the summary card; neither platform has the density toggle; iOS has no globe.

---

## A. Provider quota protection

### A.1 MVP

Backend (all MVP): migration 43, `budget.ts`, the hook in the adapter, class per call site, degraded mode in
the poller and the searches, kill switch, circuit breaker, `budget_status()`, alerts with de-duplication, the
tests of A.10. Apps (MVP): understand `provider_budget` on search and show the message of A.9.
After the MVP line: provider-reported remaining quota (A.6), the status banner in the apps (A.9).

### A.2 Migration `20261203000043_provider_budget.sql`

**`app_config` keys** (inserted with `on conflict (key) do nothing`):

| Key | Default | Meaning |
|---|---|---|
| `provider_kill_switch` | `off` | `on` refuses every reservation |
| `provider_budget_month_units` | `540` | units per budget month (600 minus 10 % held back for calls we cannot see) |
| `provider_budget_day_units` | `36` | units per UTC day (twice the daily average, so one bad day cannot take more than 1/15 of the month) |
| `provider_budget_anchor_day` | `1` | day of month (1 to 28, UTC) on which the provider's quota resets |
| `provider_unit_weights` | `{"default":1,"flight_by_number":1,"flight_by_registration":1,"airport_departures":1,"aircraft_by_registration":1,"webhook_subscribe":1,"webhook_unsubscribe":1}` | units per HTTP request, by the adapter's endpoint name |
| `provider_class_floors_month` | `{"poll_pro":0,"poll_free":40,"search":80,"route_search":160,"lookup":240}` | a class is granted only while the month's remaining units **after** the reservation are at or above its floor |
| `provider_class_floors_day` | `{"poll_pro":0,"poll_free":4,"search":8,"route_search":14,"lookup":20}` | the same, for the day |
| `provider_breaker_fail_threshold` | `3` | consecutive 5xx / network failures that open the breaker |
| `provider_breaker_cooldown_s` | `300` | first cool-down after failures (doubles each time it re-opens) |
| `provider_breaker_429_cooldown_s` | `900` | first cool-down after a 429 (doubles) |
| `provider_breaker_max_cooldown_s` | `21600` | cap for both |
| `provider_alert_thresholds` | `50,80,100` | percent of the month budget |
| `provider_budget_safety_units` | `30` | margin under the provider-reported remaining quota (A.6) |

A check constraint `app_config_provider_budget_check` refuses bad values: the integer keys must match
`^[0-9]{1,6}$` (`anchor_day` 1 to 28), `provider_kill_switch` is `on` or `off`, the three JSON keys must parse
as JSON objects with non-negative integer values (use an immutable helper, e.g.
`public.is_int_map(text) returns boolean`), `provider_alert_thresholds` matches `^[0-9]{1,3}(,[0-9]{1,3}){0,5}$`.
A missing or unreadable key falls back to the default in code, so a deleted row can never disable the cap.

**How the owner changes a value** (SQL editor; takes effect on the next reservation, no deploy):

```sql
update public.app_config set value = '900' where key = 'provider_budget_month_units';
update public.app_config set value = 'on'  where key = 'provider_kill_switch';   -- stop all provider calls now
select public.budget_status();
```

**Priority classes** (text, checked everywhere): highest first

| Class | Used by | Default month floor | Default day floor |
|---|---|---|---|
| `poll_pro` | poller, a flight with `hasProInterest` (Pro / trial / family tracker, or an inbound watch) | 0 | 0 |
| `poll_free` | poller, every other tracked flight | 40 | 4 |
| `search` | `search-flight` (both modes), email import, TripIt sync | 80 | 8 |
| `route_search` | `search-route` | 160 | 14 |
| `lookup` | aircraft lookup, inbound-aircraft lookups, webhook subscribe / unsubscribe | 240 | 20 |

So with the defaults: lookups stop once 300 units of the month are used, route search at 380, search at 460,
free polls at 500, and Pro polls run to 540. The last 60 real calls are never touched by us.

**Tables** (RLS on, no grants to `anon` / `authenticated`, service role only):

- `provider_budget_usage (period_kind text check in ('month','day'), period_start date, budget_class text,
  units integer not null default 0, calls integer not null default 0, refused integer not null default 0,
  primary key (period_kind, period_start, budget_class))`.
- `provider_budget_state (id smallint primary key default 1 check (id = 1), breaker_open_until timestamptz,
  breaker_reason text, breaker_opens integer not null default 0, consecutive_failures integer not null default 0,
  probe_until timestamptz, last_status integer, last_result_at timestamptz, provider_remaining integer,
  provider_limit integer, provider_seen_at timestamptz, updated_at timestamptz not null default now())`, one
  row inserted by the migration. Every reservation locks this row (`select … for update`); that single lock is
  what makes the cap atomic.
- `ops_alerts (id bigint generated always as identity primary key, kind text not null, dedupe_key text not null
  unique, payload jsonb not null default '{}', created_at timestamptz not null default now(), sent_at timestamptz,
  attempts integer not null default 0, last_error text)`.
- `provider_calls` gets two nullable columns: `budget_class text`, `reserved_units integer`.

Budget month: `period_start` is the latest UTC date whose day of month equals `provider_budget_anchor_day`
and is not in the future. Budget day: the UTC date.

**Functions** (all `security definer`, `set search_path = ''`, execute revoked from `public, anon,
authenticated` and granted to `service_role` unless stated):

1. `reserve_provider_units(p_class text, p_endpoint text, p_calls integer default 1, p_user uuid default null,
   p_flight uuid default null) returns jsonb`: the only way to spend. Steps, inside one transaction with the
   state row locked:
   1. bad class, `p_calls` outside 1 to 10, empty endpoint → `{"granted":false,"reason":"bad_input"}`.
   2. `units = p_calls × weight(p_endpoint)` (weight from `provider_unit_weights`, else its `default`, else 1).
   3. kill switch on → refuse `kill_switch`.
   4. breaker open (`breaker_open_until > now()`) → refuse `breaker_open`. Breaker cooled down but not yet
      closed (`breaker_open_until <= now()` and `consecutive_failures > 0` or `breaker_reason` set): grant
      **one** probe (set `probe_until = now() + 60 s`); while `probe_until > now()` refuse the others with
      `breaker_open`.
   5. `month_left = month_budget − Σ units(month)`; when a provider-reported value from the current budget
      month exists (A.6): `month_left = least(month_left, provider_remaining − safety_units)`.
      `day_left = day_budget − Σ units(day)`.
   6. `month_left − units < 0` → refuse `month_budget`; `day_left − units < 0` → refuse `day_budget`;
      `month_left − units < floor_month[class]` or `day_left − units < floor_day[class]` → refuse
      `class_reserve`.
   7. Grant: upsert both usage rows for the class (`units += units`, `calls += p_calls`); when the month's
      used percent crosses a threshold of `provider_alert_thresholds`, insert into `ops_alerts`
      (`kind = 'budget_month'`, `dedupe_key = 'budget_month:' || period_start || ':' || threshold`,
      `on conflict do nothing`); the same once per day for the day budget at 100 %
      (`kind = 'budget_day'`, key `'budget_day:' || day`).
   8. A refusal increments `refused` on the day row of the class (the only write of a refusal).

   Response, always all keys:

   ```json
   { "granted": true, "reason": null, "class": "poll_free", "units": 1,
     "month_remaining": 411, "day_remaining": 22, "pressure": 0, "retry_after_s": null }
   ```

   ```json
   { "granted": false, "reason": "day_budget", "class": "search", "units": 1,
     "month_remaining": 300, "day_remaining": 7, "pressure": 1, "retry_after_s": 23040 }
   ```

   `reason` ∈ `kill_switch | breaker_open | month_budget | day_budget | class_reserve | bad_input`.
   `retry_after_s`: `kill_switch` 3600; `breaker_open` seconds until `breaker_open_until` (or `probe_until`),
   at least 30; `day_budget` and a `class_reserve` caused by the day floor: seconds to the next UTC midnight;
   `month_budget` and a `class_reserve` caused by the month floor: seconds to the next budget month, capped at
   86400.
   `pressure` (0, 1, 2) tells the poller to stretch: with `elapsed = max(days into the budget month, 2) /
   days in it` and `projected = used / elapsed`: 2 when `projected > 1.5 × budget` or `month_remaining <
   15 %` of the budget; else 1 when `projected > budget`; else 0.

2. `provider_budget_check(p_class text) returns jsonb`: the same answer for one unit of endpoint `default`,
   **read-only** (no lock, no write, never grants a probe: a cooled-down breaker reports `granted: true`).

3. `report_provider_result(p_endpoint text, p_status integer, p_remaining integer default null,
   p_limit integer default null) returns void`: `p_status` is the HTTP status, `null` for a network error or
   timeout. 2xx, 204, 404 → `consecutive_failures = 0`, `breaker_opens = 0`, breaker closed, `probe_until`
   cleared. 429 → open for `429_cooldown × 2^breaker_opens` (capped), reason `rate_limited`. 401 / 403 → open
   for 3600 s, reason `auth`. 5xx or null → `consecutive_failures += 1`; at the threshold (or on any failure
   of a probe) open for `cooldown × 2^breaker_opens` (capped), reason `errors`. Every opening increments
   `breaker_opens` and inserts an alert (`kind = 'breaker_open'`, `dedupe_key = 'breaker:' ||
   to_char(now(), 'YYYYMMDDHH24')`). Other 4xx: no change. `p_remaining` / `p_limit`, when not null, are
   stored with `provider_seen_at = now()` (A.6).

4. `budget_status() returns jsonb` (owner view; `stable`):

   ```json
   { "kill_switch": false,
     "breaker": { "open": false, "open_until": null, "reason": null, "consecutive_failures": 0 },
     "month": { "start": "2026-12-01", "ends": "2027-01-01", "budget": 540, "used": 129, "remaining": 411,
                "percent": 24, "pressure": 0,
                "by_class": { "poll_pro": {"units": 60, "calls": 60, "refused": 0}, "poll_free": {"units": 51, "calls": 51, "refused": 0},
                              "search": {"units": 14, "calls": 14, "refused": 0}, "route_search": {"units": 4, "calls": 4, "refused": 2},
                              "lookup": {"units": 0, "calls": 0, "refused": 9} } },
     "day": { "date": "2026-12-08", "budget": 36, "used": 14, "remaining": 22, "by_class": { "…": {} } },
     "classes": { "poll_pro": {"granted": true, "reason": null}, "poll_free": {"granted": true, "reason": null},
                  "search": {"granted": true, "reason": null}, "route_search": {"granted": true, "reason": null},
                  "lookup": {"granted": false, "reason": "class_reserve"} },
     "provider_reported": { "remaining": null, "limit": null, "seen_at": null },
     "alerts_pending": 0 }
   ```

5. `provider_status() returns jsonb` (`stable`; **granted to `authenticated`**; no numbers leave the server):

   ```json
   { "state": "ok", "search": "ok", "retry_after_s": null }
   ```

   `state`: `paused` when `poll_pro` would be refused; else `limited` when `poll_free` would be refused or
   pressure ≥ 1; else `ok`. `search`: `unavailable` when class `search` would be refused, else `ok`.
   `retry_after_s`: that of the refused check, else null.

6. `claim_ops_alerts(p_limit integer default 5) returns setof public.ops_alerts`: rows with `sent_at is null
   and attempts < 5`, `for update skip locked`, `attempts += 1`; `mark_ops_alert(p_id bigint, p_error text)`
   sets `sent_at = now()` when `p_error` is null, else `last_error`.

**There is no refund function.** A granted reservation stays spent whatever the call returns (a timeout may
have been billed; a 429 may or may not be). The books are corrected only by the provider's own figure (A.6),
never by guesswork.

### A.3 Edge code: one gate, in the adapter

`_shared/budget.ts` (new):

```ts
export type BudgetClass = "poll_pro" | "poll_free" | "search" | "route_search" | "lookup";
export type BudgetReason = "kill_switch" | "breaker_open" | "month_budget" | "day_budget" | "class_reserve"
  | "bad_input" | "budget_unavailable";
export interface BudgetDecision { granted: boolean; reason: BudgetReason | null; class: BudgetClass; units: number;
  monthRemaining: number | null; dayRemaining: number | null; pressure: 0 | 1 | 2; retryAfterS: number | null; }
export interface ProviderCallContext { budgetClass: BudgetClass; userId?: string | null; flightId?: string | null; }
export interface BudgetGate {
  reserve(ctx: ProviderCallContext, endpoint: string, calls?: number): Promise<BudgetDecision>;
  check(cls: BudgetClass): Promise<BudgetDecision>;
  report(endpoint: string, status: number | null, remaining?: number | null, limit?: number | null): Promise<void>;
}
/** Thrown by the adapter when a reservation is refused. `status` is null, `retryable` false. */
export class ProviderBudgetError extends ProviderError { readonly code = "provider_budget"; decision: BudgetDecision }
export function supabaseBudgetGate(db): BudgetGate;   // the three RPCs
export const openGate: BudgetGate;                     // grants everything (mock provider, unit tests)
export function budgetDeferMinutes(d: BudgetDecision, now: Date): number;   // A.4
export function stretchFor(cls: BudgetClass, pressure: 0 | 1 | 2): number;  // A.4
```

`providers/provider.ts` additions (existing members unchanged):

```ts
/** Called before every HTTP request; throws ProviderBudgetError to stop it. */
beforeCall?: (info: { endpoint: string; ctx: ProviderCallContext | null }) => Promise<BudgetDecision | void>;
/** A view of the same provider whose requests carry `ctx` (class, user, flight). */
scoped?(ctx: ProviderCallContext): FlightDataProvider;
/** The decision of the last granted reservation made through this (scoped) view; null before any. */
readonly lastDecision?: BudgetDecision | null;
```

`ProviderCallInfo` gains `ctx: ProviderCallContext | null`, `reservedUnits: number`, and
`remaining?: number | null`, `limit?: number | null` (A.6).

Rules for `AeroDataBoxProvider.request()`:

- `await this.beforeCall?.({ endpoint, ctx })` runs **before** the fetch, once per HTTP request, including each
  12-hour window of `getAirportDepartures` and each retry after a 429. No request is ever sent without it.
- `onCall` is called exactly as today (plus the new fields); `deps.ts` then calls
  `gate.report(endpoint, status, remaining, limit)` and logs `provider_calls` with `budget_class`,
  `reserved_units`, `flight_id`, `user_id`.
- The 429 retry inside `getAirportDepartures` stays, but only when the breaker has not opened: the retry goes
  through `beforeCall` again and is refused once `report(…, 429)` has opened it. (In practice a 429 therefore
  ends the search; that is intended on this plan.)
- `MockProvider` implements `scoped` and calls `beforeCall` the same way, so the engine tests exercise it.

`deps.ts`: `buildDeps(opts: { userId?: string; budgetClass?: BudgetClass })`. The gate is
`supabaseBudgetGate(serviceClient())` for every provider except `unconfigured`, and for `mock` only when the
secret `BUDGET_ENFORCE_MOCK=true` (default: `openGate`, so local development and the simulator are not
capped). `beforeCall` calls `gate.reserve(ctx ?? { budgetClass: opts.budgetClass ?? "lookup" }, endpoint)`
and throws `ProviderBudgetError` when not granted. **Fail closed:** when the RPC itself fails (database
error, timeout), the decision is `{ granted: false, reason: "budget_unavailable", retryAfterS: 300 }`.
`Deps` gains `budget: BudgetGate`.

Class per call site (use `provider.scoped?.(ctx) ?? provider`):

| Call site | Class | `flightId` / `userId` |
|---|---|---|
| `pollFlight` → `getFlight` | `hasProInterest(row, now)` ? `poll_pro` : `poll_free` | row id / none |
| `maybeFetchAircraft` → `getAircraft` | `lookup` | row id |
| `maybeLinkInbound` → `getFlightsByRegistration` (both calls) | `lookup` | row id |
| `maybeManageWebhook` → `subscribe` / `unsubscribe` | `lookup` | row id |
| `searchFlight`, `searchPastFlight` → `getFlight` | `search` | user id |
| `searchRoute` → `getAirportDepartures` | `route_search` | user id |
| email import, TripIt sync (through `searchFlight`) | `search` | user id |

### A.4 Degraded mode

**Poller** (`engine.ts`, `schedule.ts`):

- `runPollCycle` first sends pending ops alerts (A.7), then asks `deps.budget.check("poll_pro")`. When that is
  refused with `kill_switch`, `breaker_open`, `month_budget` or `budget_unavailable`, the cycle **claims
  nothing** and returns with `stats.budget = reason` (the non-provider steps, check-in, fog, connections and
  the event sweep, still run).
- `pollFlight`: a `ProviderBudgetError` from `getFlight` is **not a poll error**. New `deferPoll(deps, row,
  decision)`: `next_poll_at = now + budgetDeferMinutes(decision, now)` minutes, `lease_until = null`,
  `last_error = 'provider_budget:' + reason`, **`poll_error_count` and `last_polled_at` unchanged**, no
  `flight_events`, no push. Returns `{ ok: true, events: 0 }` and counts in `stats.deferred`.
  `budgetDeferMinutes`: `breaker_open` → `ceil(retryAfterS / 60)` clamped to 5 … 360; `kill_switch` → 60;
  `budget_unavailable` → 5; `day_budget` / `class_reserve` / `month_budget` → `min(ceil(retryAfterS / 60),
  120)`; plus 0 to 4 minutes of jitter derived from the flight id (so deferred flights do not all wake in the
  same tick).
- A `ProviderBudgetError` from the lookups (`maybeFetchAircraft`, `maybeLinkInbound`, webhooks) is swallowed
  where their errors are swallowed today. `maybeLinkInbound` must **not** write `inbound_checked_at` when it
  was refused; `maybeFetchAircraft` must not upsert an empty aircraft row.
- **Stretching before refusing.** `ScheduleContext` gains `stretch?: number` (default 1). `nextPollAt`
  multiplies the cadence minutes by it, after the band-boundary clamp and before the 12-hour hard stops (which
  still win); the result is capped at 12 hours from now. `stretchFor`: `poll_free` → 1 / 2 / 3 for pressure
  0 / 1 / 2; `poll_pro` → 1 / 1 / 1.5. `pollFlight` passes the pressure of the reservation it just made
  (`lastDecision`) into `ingest` → `nextPollAt`. Error back-off and inbound-only rows are not stretched.

**Search** (`engine.ts`, `past-search.ts`, `route-search.ts`, the two `index.ts`):

- `SearchError["code"]` gains `"provider_budget"`. A `ProviderBudgetError` during a search: when cached rows
  (or a stale route cache entry) exist they are returned as today; else
  `throw new SearchError("provider_budget", BUDGET_MESSAGE)`.
- `search-flight` and `search-route` call `deps.budget.check(class)` **before** `reserve_search_quota` /
  `reserve_search_units`, and only when the cache is not fresh, so a refused search does not cost the user one
  of their daily searches. The binding reservation still happens in the adapter.
- HTTP answer (both functions), status **503**, header `Retry-After: <retry_after_s>`:

  ```json
  { "error": "provider_budget", "message": "Flight lookups are paused for a little while. Please try again later.", "retry_after_s": 1800 }
  ```

  Old app builds treat an unknown 503 as the generic "couldn't reach flight data" state; nothing crashes.
- Email import: `SearchOutcome.error` gains `"provider_budget"`; `importEmail` treats it like `rate_limited`
  (stop, `error = 'search_provider_budget'`). TripIt sync treats it like `rate_limited` (stop this sync, try
  again at the next one; no segment is marked handled).
- `parse-ticket` is not a flight-data call and is unchanged by workstream A.

### A.5 Kill switch and breaker

Kill switch: `provider_kill_switch = on` → every reservation refused with `kill_switch`; the poller idles, the
searches answer `provider_budget`, the apps keep showing the last known data. Breaker: A.2 function 3.
The breaker state is global (one provider, one key).

### A.6 Provider-reported remaining quota (after the MVP line)

RapidAPI answers carry rate-limit headers. The adapter reads the header named by the secret
`ADB_REMAINING_HEADER` (default `x-ratelimit-requests-remaining`) and `ADB_LIMIT_HEADER` (default
`x-ratelimit-requests-limit`); integers only, anything else is ignored. They travel through `onCall` to
`report_provider_result`. `reserve_provider_units` uses a value seen in the current budget month as an upper
bound (step 5). It can only lower what we may spend, never raise it. `budget_status()` shows both figures so
the owner can see drift and correct `provider_unit_weights`.

### A.7 Alerts

`_shared/ops-alerts.ts`: `sendPendingOpsAlerts(db, env, fetch)` → `claim_ops_alerts(5)`, for each one
`POST OPS_ALERT_WEBHOOK_URL` with `content-type: application/json`, 5 s timeout:

```json
{ "text": "FlightNudge: flight-data budget at 80% (432 of 540 units, month from 1 Dec). Remaining 108.",
  "kind": "budget_month", "threshold": 80, "used": 432, "budget": 540, "remaining": 108,
  "period_start": "2026-12-01", "chat_id": "<OPS_ALERT_CHAT_ID when set>" }
```

A 2xx marks it sent; anything else stores `last_error` (retried by later cycles, at most 5 attempts). No
`OPS_ALERT_WEBHOOK_URL` → nothing is claimed (alerts wait). The URL and its token are never logged. Called at
the start of `runPollCycle` through a new optional `deps.sendOpsAlerts?: () => Promise<number>`; a failure
never fails the cycle. Texts: `budget_month` as above (50, 80, 100; at 100: "…budget used up. Free polls and
searches are paused until <date>."); `budget_day`: "FlightNudge: today's flight-data budget is used up (36
units)."; `breaker_open`: "FlightNudge: flight-data provider is failing (<reason>, HTTP <status>). Calls paused
until <time> UTC.". De-duplication is the unique `dedupe_key`: each threshold fires once per budget month.

### A.8 Honest numbers (for the owner; no builder action)

One free flight on the lite cadence costs about 20 to 25 calls and a Pro flight far more, so 540 units carry
roughly 20 free flights a month. The budget makes the plan **safe**, not sufficient. The pressure stretch
lengthens free polling automatically; a bigger plan only needs `provider_budget_month_units`,
`provider_budget_day_units` and the floors changed.

### A.9 Apps

MVP (both platforms):

- Search result type gains a case: Android `SearchResult.ProviderBudget` / `SearchUiState.ProviderBudget`
  (`FlightRepositoryImpl.kt`: `code == "provider_budget"`, checked before the generic 5xx branch); iOS
  `.providerBudget` in `AddFlightModel.swift` and where `Backend.swift` maps `rate_limited`. Route search maps
  the same code.
- Add flight (both search modes) shows the standard error block (same component as "provider error"), no
  retry spinner loop: title `addflight_budget_title`, message `addflight_budget_message`, one button
  "Try again" (existing string). It never offers the paywall and never says "limit".
- Bulk paths (calendar import, Gmail import): treat `ProviderBudget` like `RateLimited` (stop the run, the
  remaining rows keep their "not checked" state and the existing limit wording is **replaced** by
  `import_budget_notice`).

After the MVP line (both platforms): on My flights refresh and on flight detail open, call the RPC
`provider_status` (at most once per 10 minutes per app session, failures ignored). `state = limited` → a
quiet one-line notice under the top bar of My flights and flight detail: `state_budget_limited`; `paused` →
`state_budget_paused`. `ok` → nothing. Same component as the existing "not configured" banner.

Strings:

| Android key (`strings_search.xml` unless noted) | iOS key = English text |
|---|---|
| `addflight_budget_title` | Flight lookups are paused |
| `addflight_budget_message` | We can't look up flights right now. Please try again in a little while. |
| `import_budget_notice` (`strings_import.xml`) | We couldn't check the rest right now. Try again later. |
| `state_budget_limited` (`strings.xml`) | Live updates are slower than usual right now. |
| `state_budget_paused` (`strings.xml`) | Live updates are paused for now. Times may be out of date. |

### A.10 Tests required

SQL `99z2_provider_budget.sql`: defaults present; bad config values refused by the constraint; grants up to
each class floor and refusal with the right `reason` for every class (month and day); `p_calls = 2` counts
double; weights honoured; kill switch; breaker opens after 3 failures, after one 429, after 401; cool-down
doubles and is capped; exactly one probe after cool-down, success closes, failure re-opens; the alert rows
appear once per threshold however many reservations cross it; anchor day 15 puts 14 Dec and 15 Dec in
different months; `provider_status()` states; `provider_budget_check` writes nothing; `authenticated` cannot
execute `reserve_provider_units`, `budget_status`, nor read the three tables.

`scripts/test-budget-concurrency.sh` (run by CI and by hand, `DB=… bash scripts/test-budget-concurrency.sh`
after `test-sql.sh` left the database in place, or it creates its own): sets month budget 100, day budget
100, floors 0; starts 20 parallel `psql` sessions that each call `reserve_provider_units('poll_pro',
'flight_by_number')` 20 times (400 attempts); asserts exactly 100 grants, usage rows sum to 100, 300
refusals. Second round with mixed classes and default-shaped floors asserts no class ends above its ceiling.
Exits non-zero on any mismatch.

Deno `budget.test.ts` (+ additions to `engine.test.ts`, `schedule.test.ts`, `aerodatabox.test.ts`): the
adapter calls `beforeCall` before every fetch (2 windows = 2 reservations) and sends nothing when it throws;
a refused poll defers without touching `poll_error_count` and writes no event; lookups refused → poll still
succeeds, `inbound_checked_at` untouched; the cycle claims nothing when `check("poll_pro")` is refused;
stretch 2 turns the lite gate window from 15 to 30 minutes and never passes a hard stop; search with cache →
cached rows, without → `provider_budget` 503 with `Retry-After`; the user's daily search unit is not spent on
a refused search; gate RPC failure → fail closed; alert sender: 2xx marks sent, 500 keeps it, no URL → no
claim, URL never in logs.

---

## B. Account deletion

### B.1 MVP

Backend: migration 44, Edge Function `delete-account`, the tests of B.6. Apps: the flow of B.5 on both
platforms. Web: `web/delete-account/index.html`, linked from privacy and support.
After the MVP line: RevenueCat subscriber deletion (B.4), Apple token revocation hook (B.4).

### B.2 Table-by-table checklist (verified against migrations 01 to 42)

Deleting the `auth.users` row removes, by `on delete cascade`:

| Table | Column | Rule today | Extra action in `delete_user_data` |
|---|---|---|---|
| `profiles` (display name, plan, `inbox_token` = forwarding address, `calendar_token`, alert prefs, `trial_flight_id`) | `id` | cascade | none |
| `devices` (FCM tokens) | `user_id` | cascade | delete explicitly first (stops pushes at once) |
| `live_activities` | `user_id`, `device_id` | cascade | delete explicitly |
| `user_flights` | `user_id` | cascade | delete explicitly (the tracker-count triggers and `user_flights_revoke_shares` must fire; test it) |
| `flight_shares` (share tokens) | `user_id` | cascade | delete explicitly |
| `friend_invites` | `user_id` cascade; `used_by` set null | ok | none |
| `friendships` | `user_low`, `user_high` | cascade | none |
| `families` | `owner_id` | cascade (→ `family_members`, `family_invites`) | delete explicitly, then call the existing tracker refresh for the former members' flights if no trigger does it (members lose family Pro; test `pro_tracker_count`) |
| `family_members` | `user_id` | cascade | none |
| `family_invites` | `used_by` set null | ok | none |
| `email_imports` | `user_id` | cascade | none |
| `forwarding_confirmations` (new, migration 45) | `user_id` | cascade | none |
| `radar_quota` | `user_id` | cascade | none |
| `tripit_connections` (encrypted tokens) → `tripit_segments` | `user_id` | cascade | delete explicitly |
| `gift_attempts` | `user_id` | cascade | none |
| `gift_codes` | `purchaser_id`, `redeemed_by` set null | the code row stays without the user | none |
| `logbook_legs` | `user_id` | cascade | none |

**Not cascaded today (no foreign key) and therefore cleaned by `delete_user_data`:**

| Table | Column | Action |
|---|---|---|
| `push_log` | `user_id uuid` | delete the rows |
| `provider_calls` | `user_id uuid` | `set user_id = null` (the metering rows stay, anonymous) |
| `ticket_parse_usage` | `user_id uuid` | delete the rows |
| `search_quota_usage` | `user_id uuid` | delete the rows |
| `billing_events` | `app_user_id text` (= the user id) | `set app_user_id = null, payload = '{}'::jsonb` (the event id stays so a replayed webhook is still recognised) |

Kept on purpose: `flights` and everything keyed only by flight (`flight_status_history`, `flight_events`,
`flight_leg_history`, `delay_predictions`, `connection_alert_state`), `route_search_cache`, `aircraft`,
airport tables. They hold no user reference. A flight nobody tracks any more simply stops being polled.
Storage: no user objects exist today. If a later feature stores user files, its bucket prefix must be added to
`_shared/delete-account.ts` (`USER_STORAGE_PREFIXES`, an empty list today that the function iterates).
On the device: push token, Live Activities, widgets, watch data, Gmail and calendar import state, caches,
`flightLogDensity` (B.5).

### B.3 Migration `20261203000044_account_deletion.sql`

- `account_deletions (id bigint generated always as identity primary key, user_ref text not null unique check
  (user_ref ~ '^[0-9a-f]{64}$'), requested_at timestamptz not null default now(), data_deleted_at timestamptz,
  auth_deleted_at timestamptz, was_anonymous boolean, had_pro boolean, platform text check (platform in
  ('ios','android','web','support')), counts jsonb not null default '{}', attempts integer not null default 1)`.
  RLS on, service role only. `user_ref = encode(sha256(convert_to(user_id::text, 'UTF8')), 'hex')`: the owner
  can prove a deletion when someone sends their old account ID, but the row holds no id, email, name or token.
- `delete_user_data(p_user uuid, p_platform text default null, p_was_anonymous boolean default null)
  returns jsonb` (service role only): upserts the audit row (`attempts += 1` on conflict), performs every
  "explicit" and "not cascaded" action of B.2 in the order devices → live_activities → user_flights →
  flight_shares → families → tripit → the five no-FK tables, records `had_pro` (from `is_pro`) before
  deleting, sets `data_deleted_at`, stores and returns `counts` (`{"user_flights": 7, "devices": 2, …}`, table
  name → rows affected, zeros included). Safe to run twice (second run: all zeros). It does **not** delete
  `profiles` or `auth.users`; the Auth admin API does, and the cascade takes the rest.
- `mark_account_deleted(p_user uuid) returns void` (service role only): sets `auth_deleted_at = now()`.
- `user_rows_remaining(p_user uuid) returns jsonb` (service role only): scans **every** table of schema
  `public` for `uuid` columns equal to `p_user` and `text` columns equal to `p_user::text` (dynamic SQL over
  `information_schema.columns`), returns `{ "table.column": count }` for non-zero counts. Used by the tests
  and by the function's final check, so a table added later without a rule fails the test.

### B.4 Edge Function `delete-account`

`POST /functions/v1/delete-account`, `Authorization: Bearer <user JWT>` (anonymous users included). The
function verifies the JWT itself with `auth.getUser` like `search-flight`. CORS as the other functions.

Request: `{ "confirm": "DELETE", "platform": "ios" | "android" }` (`platform` optional).

| Status | Body | When |
|---|---|---|
| 200 | `{ "ok": true, "deleted": true }` | data cleaned and the auth user removed (also when a retry finds the auth user already gone) |
| 400 | `{ "error": "confirm_required" }` | `confirm` is not exactly `DELETE` |
| 400 | `{ "error": "bad_input" }` | body is not JSON |
| 401 | `{ "error": "unauthorized" }` | missing / invalid JWT, **or the user no longer exists** |
| 405 | `{ "error": "method" }` | not POST |
| 500 | `{ "error": "delete_failed", "stage": "data" \| "auth" \| "verify" }` | safe to retry |
| 503 | `{ "error": "not_configured" }` | service key missing |

Steps (logic in `_shared/delete-account.ts` with injected deps so it is unit-tested):

1. `delete_user_data(user.id, platform, user.is_anonymous)`.
2. Storage prefixes (none today).
3. `auth.admin.deleteUser(user.id)` (hard delete). "User not found" counts as success.
4. `user_rows_remaining(user.id)` must be `{}`; otherwise 500 `stage: "verify"` and a log line with the table
   names only.
5. `mark_account_deleted(user.id)`; 200.

Logs carry the `user_ref` hash, never the id, email or tokens. Idempotent: any failure can be retried with
the same JWT until the auth user is gone; after that the JWT answers 401, which the apps treat as "deleted"
(B.5). Works unchanged for signed-in (Google, later Apple) users, because nothing depends on the identity
type. After the MVP line: when `REVENUECAT_SECRET_API_KEY` is set, `DELETE
https://api.revenuecat.com/v1/subscribers/<user id>` after step 3 (failure logged, not fatal); a placeholder
`revokeIdentityTokens(user)` that does nothing today and is where Sign in with Apple token revocation goes.

### B.5 App flow (both platforms)

Entry: Settings → Account & plan (iOS `SettingsPage.account`, Android `SettingsPageKind.ACCOUNT`), a
destructive text row **Delete account** as the last row of the Account section, below Sign out. Shown for
anonymous and signed-in accounts; hidden when the backend is not configured.

Screen "Delete account" (pushed; scrollable; standard top bar with back):

1. Title and `delete_account_intro`.
2. Card "What is deleted": the four `delete_account_item_*` lines as a plain list, then
   `delete_account_kept` in secondary text.
3. When the user has Pro from a store subscription (or the app cannot tell): a notice card with
   `delete_account_subscription_ios` / `_android` and a button **Manage subscription** (iOS:
   `https://apps.apple.com/account/subscriptions`; Android:
   `https://play.google.com/store/account/subscriptions`). When the user owns a family group:
   `delete_account_family`.
4. A text field labelled `delete_account_confirm_label`; no autocorrect, no autocapitalisation change needed:
   the destructive button **Delete my account** is enabled only when the trimmed field equals `DELETE`
   (case-insensitive compare, the app always sends `"DELETE"`).
5. Tapping the button opens one last confirm dialog (`delete_account_dialog_title`,
   `delete_account_dialog_message`, **Delete** destructive / **Cancel**). This is the two-step confirm.
6. While running: the button shows progress with `delete_account_working`; back is disabled.
7. Result:
   - 200, or 401 `unauthorized` → **local reset**: unregister the push token locally, end Live Activities /
     ongoing notifications, clear widgets and watch data, disconnect Gmail and clear import state, wipe the
     caches and user preferences exactly as sign-out does today (iOS `wipeUserData()` path, Android
     `AuthRepository` sign-out path; add what those miss), sign out locally without calling the server if the
     session is already invalid, then start a fresh guest session as sign-out does today, pop to My flights
     and show `delete_account_done` once (toast / snackbar).
   - offline → `delete_account_offline`, nothing changed.
   - anything else → `delete_account_failed` with the button enabled again.
8. VoiceOver / TalkBack: the list reads as one element per line; the disabled button's hint is
   `delete_account_confirm_label`. Dynamic Type: the screen scrolls; nothing truncates.

Pure, tested on both platforms: `deleteConfirmMatches(input) -> Bool` and the result mapping
`(status, errorCode) → DeleteAccountOutcome { deleted, offline, failed }`.

Strings (Android file `strings_settings.xml`; iOS key = the English text):

| Android key | English |
|---|---|
| `settings_delete_account` | Delete account |
| `delete_account_title` | Delete account |
| `delete_account_intro` | This deletes your FlightNudge account and everything in it. It can't be undone. |
| `delete_account_list_title` | What is deleted |
| `delete_account_item_flights` | Your flights, your flight log and your Air Time numbers |
| `delete_account_item_people` | Your friends, family sharing and share links |
| `delete_account_item_imports` | Your forwarding address, calendar link and TripIt connection |
| `delete_account_item_alerts` | Your alert settings and notifications on all your phones |
| `delete_account_kept` | Flight times that other people also track stay. Nothing in them points to you. |
| `delete_account_subscription_ios` | Deleting your account does not cancel a subscription. Cancel it in the App Store first. |
| `delete_account_subscription_android` | Deleting your account does not cancel a subscription. Cancel it in Google Play first. |
| `delete_account_manage_subscription` | Manage subscription |
| `delete_account_family` | Your family group is removed and its members lose Pro from your plan. |
| `delete_account_confirm_label` | Type DELETE to confirm |
| `delete_account_action` | Delete my account |
| `delete_account_dialog_title` | Delete your account? |
| `delete_account_dialog_message` | Your flights and settings will be gone for good. |
| `delete_account_dialog_confirm` | Delete |
| `delete_account_working` | Deleting your account… |
| `delete_account_done` | Your account was deleted |
| `delete_account_offline` | You're offline. Connect and try again. |
| `delete_account_failed` | Couldn't delete your account. Please try again. |

Each platform ships only its own subscription line.

### B.6 Web page `web/delete-account/index.html` (Web builder)

URL `https://flightnudge.com/delete-account/` (this is the URL for the Play Data safety form). Same
header, footer, `assets/site.css` and meta pattern as `web/support/index.html`; `<title>Delete your FlightNudge
account</title>`; canonical link; no script. Content, in this order:

1. `h1` "Delete your FlightNudge account" and a lede: "You can delete your account and your data at any time.
   It takes a minute in the app."
2. `h2` "In the app": ordered list: Open FlightNudge → tap your profile, then Settings → Account & plan →
   Delete account → type DELETE and confirm.
3. `h2` "If you can't open the app": "Email hello@flightnudge.com from any address with the subject 'Delete my
   account' and the account ID shown in Settings → Account & plan. We delete the account within 30 days and
   reply when it is done." (mailto link with that subject).
4. `h2` "What is deleted": the four items of B.5 in web wording, plus "Your forwarded emails are never stored,
   so there is nothing to delete there."
5. `h2` "What is kept": "Flight times that other people also track (they hold nothing about you); a record
   that an account was deleted, without your ID; purchase records that Apple or Google keep under their own
   rules."
6. `h2` "Subscriptions": "Deleting your account does not cancel a subscription. Cancel it in the App Store or
   Google Play."

Links to add: `web/privacy/index.html` section `#rights` (first paragraph: "…or delete your account yourself:
see <a href="../delete-account/">how to delete your account</a>"); `web/support/index.html` card "Delete my
data" (replace its text with "Delete your account in the app under Settings → Account & plan, or see <a
href="../delete-account/">how to delete your account</a>."); the footer nav of every page that has the
Privacy / Terms / Support links gets "Delete account". Check the page at 360 px and 1280 px width.

### B.7 Tests required

SQL `99z3_account_deletion.sql`: build one user with a row in **every** table of B.2 (including a family they
own with one member, a friend, a share, TripIt connection + segment, logbook leg, gift code bought and
redeemed, push_log, provider_calls, both usage tables, a billing event) plus a second user tracking the same
flight; run `delete_user_data`, then `delete from auth.users`; assert `user_rows_remaining` is `{}`, the
shared `flights` row still exists with `tracker_count = 1`, the second user's rows are untouched, the family
member's `pro_tracker_count` fell, `gift_codes` row remains with nulls, `provider_calls` rows remain with
null user, the audit row has the hash and no id, a second run returns zeros and bumps `attempts`;
`authenticated` cannot execute any of the three functions nor read `account_deletions`.

Deno `delete-account.test.ts` (fake deps): happy path order (data → auth → verify → mark); `confirm` missing
→ 400 and nothing called; auth delete "not found" → 200; data step failure → 500 `stage: "data"` and auth not
called; verify non-empty → 500; no JWT → 401; logs contain no user id.

Apps: the two pure functions; Android a ViewModel test for the three outcomes; iOS the same in
`FlyTrackCore` tests.

---

## C. Email forwarding through Cloudflare

### C.1 MVP

Web builder: the worker (C.3) with README. Backend: migration 45, the `cloudflare` adapter with signature
check, Gmail confirmation detection, the rule parsers with fixtures for all 15 senders, rules before the LLM
in both `inbound-email` and `parse-ticket`, `my_forwarding_status()`. Apps: the forwarding screen of C.9
(address with copy and share, Gmail steps, pending confirmation, recent imports).
After the MVP line: `reset_forwarding_address()` and its button; a push for a waiting Gmail confirmation.

### C.2 Address and routing

Address: `trips+<token>@in.flightnudge.com`, token `^[a-hjkmnp-z2-9]{10}$` (unchanged;
`my_forwarding_address()` already renders it since migration 39). Cloudflare Email Routing catch-all for the
subdomain → the worker. The token is the capability; it is read from the **envelope recipient's** +tag.

### C.3 The worker (`cloudflare/email-worker/`, Web builder)

Files: `wrangler.toml`, `package.json` (`postal-mime` dependency, `wrangler` dev dependency, script
`"test": "node --test test/"`), `src/index.js` (the `email()` handler only), `src/lib.js` (pure functions:
recipient parsing, caps, payload building, signing), `test/lib.test.js` (Node's built-in test runner, no
network), `README.md`. Plain ES modules with JSDoc types; no build step besides wrangler's bundling.

`wrangler.toml`: `name = "flightnudge-email"`, `main = "src/index.js"`, `compatibility_date = "2026-11-01"`,
`[vars] INBOUND_DOMAIN = "in.flightnudge.com"`, `INBOUND_URL = "https://<project-ref>.supabase.co/functions/v1/inbound-email"`
(placeholder the owner fills), `MAX_RAW_BYTES = "5242880"`. Secret (never in the file): `INBOUND_EMAIL_SECRET`.

Behaviour of `email(message, env, ctx)`:

1. Recipient: `message.to` lower-cased must be `trips+<token>@<INBOUND_DOMAIN>` with a valid token; anything
   else → `message.setReject("Unknown address")` and return (no backend call; this is what keeps spam off the
   Edge Function).
2. `message.rawSize > MAX_RAW_BYTES` → `message.setReject("Message too large. Please forward the booking email without large attachments.")`.
3. Envelope sender empty, or local part `mailer-daemon` / `postmaster` → drop silently (no reject, no call).
4. Parse the raw stream with `postal-mime`. Build the payload of C.4 with these caps: `subject` 500
   characters, `text` 200,000, `html` 400,000 (cut, set `truncated: true`); attachments: only PDFs
   (`application/pdf` or a `.pdf` name), at most 3, each at most 2,000,000 bytes, others counted in
   `attachments_dropped`; if the JSON still exceeds 6,000,000 bytes drop attachments (largest first), then
   `html`.
5. Sign and `POST` to `INBOUND_URL` (10 s timeout). 2xx → done. 401 / 400 → log the status only and drop
   (a retry cannot help). 5xx, 429 or a network error → retry after 1 s and 4 s; if all three fail →
   `message.setReject("Temporary problem. Please forward the email again in a few minutes.")`.
6. Never log addresses, subjects or bodies: only the status, sizes and a 6-character prefix of the SHA-256 of
   the token.

### C.4 Wire format worker → `inbound-email`

`POST`, `content-type: application/json`, headers:

| Header | Value |
|---|---|
| `x-inbound-source` | `cloudflare` |
| `x-inbound-timestamp` | Unix seconds, decimal |
| `x-inbound-signature` | `v1=` + lower-case hex of `HMAC-SHA256(key = INBOUND_EMAIL_WORKER_SIGNING_SECRET (UTF-8), message = timestamp + "." + rawBody)` where `rawBody` is the exact bytes sent |

Test vector both sides must reproduce: secret `test-secret-do-not-use`, timestamp `1796212800`, body
`{"v":1,"to":"trips+abcdefghjk@in.flightnudge.com"}` → signature
`v1=0cfb196027b6f6912d91eef8519b1887344d9002d0210fc6cd3d4cdc23795f14`.

Body:

```json
{ "v": 1,
  "to": "trips+abcdefghjk@in.flightnudge.com",
  "token": "abcdefghjk",
  "envelope_from": "someone@gmail.com",
  "from": "Asha Example <someone@gmail.com>",
  "subject": "Fwd: Your IndiGo itinerary",
  "message_id": "<CAF…@mail.gmail.com>",
  "date": "2026-12-05T08:14:00Z",
  "text": "…", "html": "…",
  "truncated": false,
  "attachments": [ { "filename": "ticket.pdf", "content_type": "application/pdf", "content_base64": "…" } ],
  "attachments_dropped": 0 }
```

`to`, `token`, `from`, `subject`, `text`, `html`, `attachments` are exactly the existing provider-neutral
fields (`parseInboundEmail`), so the body parser needs only the additions `envelope_from`, `message_id`,
`date`, `truncated`, `attachments_dropped`, `v` (all optional, ignored when absent).

`inbound-email` authentication (`_shared/email-cloudflare.ts`, used by `handleInboundEmail`):

- When `x-inbound-signature` is present: require `x-inbound-timestamp` within ±300 s of now and a
  constant-time match of the HMAC over the raw body bytes (read the body once, verify, then parse). Failure →
  401 `{ "error": "unauthorized" }`. A valid signature is sufficient (no `x-inbound-secret` needed).
- Security amendment (11 December 2026): shared-secret / Basic auth still authenticates the HTTP adapter, but automatic import/confirmation additionally requires the receiving-MX worker's signed sender attestation. Raw legacy Postmark/provider-neutral requests without it fail closed with `403 sender_unverified`. See `cloudflare/email-worker/README.md` for worker-first migration.
- A request with `x-inbound-source: cloudflare` but no signature is refused with 401.

Responses stay as today (200 with `{ ok, status, … }` for every well-formed, authenticated request, so nothing
is retried); new values: `status: "confirmation"` (C.6), `status: "duplicate"`, and `reason: "bounce" |
"sender_rate"` under `status: "ignored"`.

### C.5 Sender check and abuse limits (backend)

Users are anonymous, and a Gmail auto-forward keeps the airline's `From`, so there is no address to match
against. The check is therefore:

1. Bounces and auto-replies are ignored (`reason: "bounce"`): empty envelope sender, `mailer-daemon@`,
   `postmaster@`, or a subject starting with "Undeliverable", "Delivery Status Notification", "Automatic
   reply", "Out of office".
2. Per user: at most **30 emails per UTC day**, and at most **10 flight searches per email** (existing
   `MAX_LEGS` 8 stays). Over the limit → recorded as `status: "error", error: "sender_rate"`; nothing parsed.
   Counted from `email_imports`.
3. De-duplication: `message_hash = sha256(message_id)` (or of `from + subject + date` when there is no
   Message-ID); the same hash for the same user within 7 days → `status: "duplicate"`, nothing recorded twice. Rows that
   ended in `status: "error"` do not count, so a failed import (e.g. `provider_budget`) can be forwarded again.
4. Pro gate unchanged (`not_pro` is recorded; **the Gmail confirmation of C.6 is handled before the Pro gate**
   so a user can finish Gmail's setup at any time).
5. The email is never stored or logged; `email_imports` keeps only the sender's domain, hashes and the outcome.

### C.6 Gmail forwarding confirmation

Detection (`_shared/gmail-confirmation.ts`, pure): the `From` address is exactly
`forwarding-noreply@google.com` **and** the body contains a link matching
`https://(mail|mail-settings)\.google\.com/mail/[^\s"'<>]{10,600}`. From the email take: `link` (the first
such URL whose path starts with `/mail/vf-` or `/mail/uf-`; if none, the first match), `code` (the 6 to 12
digit number after "confirmation code" in the body, else the number inside `(#…)` in the subject, else null),
`account` (the address after "from" / "Receive Mail from" in the subject or body), stored **masked**: first
two characters of the local part + `•••@` + domain. The check never depends on the subject's language.

Then: upsert into `forwarding_confirmations`, record `email_imports` with `status = 'no_flights'`,
`error = 'gmail_confirmation'`, answer `{ ok: true, status: "confirmation" }`. No push is needed (a visible
push "Gmail is waiting for you to confirm" may be sent through the existing import push path with
`kind: "import"`, after the MVP line).

### C.7 Migration `20261203000045_email_forwarding.sql`

- `forwarding_confirmations (id bigint generated always as identity primary key, user_id uuid not null
  references auth.users (id) on delete cascade, provider text not null default 'gmail' check (provider =
  'gmail'), code text check (code ~ '^[0-9]{6,12}$'), link text not null check (link ~
  '^https://(mail|mail-settings)\.google\.com/mail/' and char_length(link) <= 700), account text check
  (char_length(account) <= 120), received_at timestamptz not null default now(), expires_at timestamptz not
  null default now() + interval '7 days', dismissed_at timestamptz, unique (user_id, provider, link))`.
  RLS on; `authenticated` has no direct grant (read through the RPC); service role full.
- `email_imports`: add `message_hash text check (message_hash ~ '^[0-9a-f]{64}$')`, `parser text check
  (char_length(parser) <= 40)`, `source text not null default 'postmark' check (source in
  ('postmark','cloudflare','other'))`; index `(user_id, message_hash)`. The status check stays
  (`added | no_flights | not_pro | error`).
- `my_forwarding_status() returns jsonb` (`authenticated`; raises `not_authenticated` like
  `my_forwarding_address`):

  ```json
  { "address": "trips+abcdefghjk@in.flightnudge.com",
    "is_pro": true,
    "confirmation": { "id": 12, "provider": "gmail", "code": "123456789",
                      "link": "https://mail-settings.google.com/mail/vf-…", "account": "as•••@gmail.com",
                      "received_at": "2026-12-05T08:14:02Z", "expires_at": "2026-12-12T08:14:02Z" },
    "imports": [ { "id": 88, "received_at": "2026-12-05T09:00:11Z", "from_domain": "goindigo.in",
                   "status": "added", "flights_added": 2, "reason": null } ] }
  ```

  `address` = `my_forwarding_address()` (creates the token on first call). `confirmation`: the newest row that
  is not dismissed and not expired, else `null`. `imports`: the newest 10 rows, excluding
  `error = 'gmail_confirmation'`; `reason` is `email_imports.error` passed through (C.9 maps it).
- `dismiss_forwarding_confirmation(p_id bigint) returns void` (`authenticated`, own rows only).
- After the MVP line: `reset_forwarding_address() returns text` (`authenticated`): draws a new `inbox_token`
  (the old address stops working at once) and returns the new address.
- `forwarding_recent_count(p_user uuid) returns integer` (service role): emails of the current UTC day, for
  C.5 rule 2.

### C.8 Rule-based parsers (backend)

Layout `supabase/functions/_shared/ticket-rules/`:

| File | Content |
|---|---|
| `mod.ts` | `parseTicketRules(email: RuleInput): RuleResult \| null`; the registry and the order |
| `types.ts` | `RuleInput { from: string; subject: string; text: string }`, `RuleResult { parser: string; confidence: "high" \| "low"; ticket: ParsedTicket }`, `RuleParser { id: string; matches(e: RuleInput): boolean; parse(e: RuleInput): ParsedTicket \| null }` |
| `common.ts` | `unwrapForward(text)` (Gmail "---------- Forwarded message ---------", Apple Mail "Begin forwarded message:", Outlook "From: / Sent: / To: / Subject:" blocks → original from, subject, body), `parseDate(text, hintYear)` (`12 Dec 2026`, `Sat, 12 Dec 26`, `12-Dec-2026`, `12/12/2026` read as day/month, `2026-12-12`, `December 12, 2026`, `12Dec`), `findFlights(text, carriers?)` built on the existing `parseFlightNumber`, `findPnr(text)`, `findIata(text)` (codes in brackets or after a city), `senderDomain(from)` |
| `carriers.ts` | the IATA carrier codes the generic parser accepts (a `Set`; at least every carrier with a row in `checkin_rules` plus the ones named below) |
| `airlines/indigo.ts`, `air-india.ts`, `air-india-express.ts`, `akasa.ts`, `spicejet.ts`, `vistara.ts`, `emirates.ts`, `singapore-airlines.ts` | one parser each (carriers 6E, AI, IX, QP, SG, UK, EK, SQ) |
| `otas/makemytrip.ts`, `cleartrip.ts`, `flipkart.ts`, `goibibo.ts`, `ixigo.ts`, `easemytrip.ts`, `yatra.ts` | one parser each |
| `generic.ts` | last resort: a flight number of a known carrier with a date within 3 lines; `confidence: "low"` |

Rules for every parser: `matches` looks at the sender domain (direct, or the original sender found by
`unwrapForward`) and one or two fixed markers in the subject or body; `parse` returns `ParsedTicket`
(`{ pnr, flights: [{ flight, date, from, to }] }`, the existing type) with flights in travel order, `date` as
`YYYY-MM-DD` (local departure date), `from` / `to` as IATA codes or null (never guessed from a city name
unless the email prints the code), `flight` normalised by `parseFlightNumber`. A parser that matches but
finds no flight returns null and the next one runs. No parser throws; no network; no logging of the text.
Itinerary changes and cancellations: a subject or heading with "cancel" → return a ticket with **no flights**
(we never add a cancelled booking).

Order in `importEmail` and in `parse-ticket`: specific parser (`high`) → `generic` (`low`) → the LLM
(`parseTicket`, **only when `ANTHROPIC_API_KEY` is set**, and only when the rules found nothing). When the
rules find nothing and there is no key, `importEmail` records `no_flights`; `parse-ticket` answers 200 with
the empty ticket `{ "pnr": null, "flights": [] }` (its success body is the ticket itself, as today), so
`not_configured` (503) is no longer returned for a missing key and the apps show their existing "nothing
found" state. Rule parsing does not consume the
user's daily parse quota (`reserve_ticket_parse`); only the LLM step does. `email_imports.parser` records
the parser id, `generic` or `llm`.

Each found flight then goes through the unchanged path: `searchFlight` as the user (class `search` of
workstream A, the user's daily search quota) → `import_track_flight` (source `email`; the tracking limit of
`docs/PRO_TIERS.md` applies and answers `limit`).

Fixtures: `supabase/functions/tests/fixtures/email/booking/<name>.ts`, each exporting
`{ name, from, subject, text, html?, expect: { parser, pnr, flights } }`. **Synthetic only**: invented names
("Asha Example", "Sam Sample"), invented PNRs, example.com addresses for people, real airline sender
domains, plausible flight numbers and airports. Required (25):

| Fixture | Shape |
|---|---|
| `indigo-oneway`, `indigo-roundtrip`, `indigo-gmail-forward` | text itinerary; two legs; inside a Gmail forward wrapper |
| `air-india-oneway`, `air-india-connection-intl` | DEL→BOM; BLR→DEL→LHR with two flight numbers |
| `air-india-express-oneway` | IX, DD-Mon-YYYY dates |
| `akasa-oneway` | QP |
| `spicejet-oneway`, `spicejet-html-only` | SG; body only as HTML table |
| `vistara-oneway` | UK, old sender domain |
| `emirates-return-intl` | EK, month-name dates, DXB |
| `singapore-airlines-multi` | SQ, three legs |
| `makemytrip-oneway`, `makemytrip-roundtrip-two-airlines` | two PNRs → `pnr: null` (existing `singlePnr` rule) |
| `cleartrip-oneway`, `flipkart-oneway`, `goibibo-roundtrip`, `ixigo-oneway`, `easemytrip-oneway`, `yatra-connection` | one each |
| `apple-mail-forward`, `outlook-forward` | wrappers around an airline email |
| `indigo-cancellation` | expect no flights |
| `newsletter-no-flight` | a marketing email with a price list and dates → no flights |
| `gmail-forwarding-confirmation` | C.6: expect code, link, masked account |

The three existing fixtures in `tests/fixtures/email/` stay and must pass through the rules as well.

### C.9 Forwarding screen (both platforms)

Android `feature/forwarding/EmailForwardingRoute.kt` + `ForwardingRepository.kt`; iOS `ForwardingScreen` in
`Wave2Screens.swift` + `LiveForwarding` in `Wave2Services.swift` (+ models in `FlyTrackCore`). Data: one call
to the RPC `my_forwarding_status` on open and on pull-to-refresh / the refresh button (if the RPC is missing,
HTTP 404 / `PGRST202`, fall back to `my_forwarding_address` and show only the address parts). Free users keep
today's teaser (no address shown).

Layout for Pro, top to bottom, one scroll view:

1. Intro text (`forwarding_intro`, existing).
2. **Address card**: label, the address in a monospaced-digits body style that wraps, two buttons side by
   side: **Copy address** (existing) and **Share address** (system share sheet with the plain address).
3. **Pending Gmail confirmation card** (only when `confirmation` is not null), accent hairline:
   `forwarding_confirm_title`; `forwarding_confirm_body` with the masked account (or
   `forwarding_confirm_body_no_account`); the code in large tabular digits with **Copy code**; primary button
   **Confirm in Gmail** opens `link` in the browser **only if** it starts with `https://mail.google.com/` or
   `https://mail-settings.google.com/`; text button **I've confirmed** calls
   `dismiss_forwarding_confirmation` and removes the card.
4. **Forward automatically from Gmail**: a collapsed disclosure with the five numbered steps
   `forwarding_gmail_step_1 … 5`.
5. **How it works** (existing three steps; step 1 text changes, see below).
6. **Recent imports**: up to 10 rows, each: status icon, line 1 = the outcome text, line 2 =
   `from_domain` · relative time (existing relative-time formatter). Empty: `forwarding_recent_empty`.
7. Privacy note (existing).

Outcome text from `(status, reason, flights_added)`, a pure function `forwardingOutcome` tested on both
platforms:

| Condition | Text key |
|---|---|
| `added`, `flights_added ≥ 1` | `forwarding_outcome_added` (plural) |
| `added`, `reason = already_tracked` | `forwarding_outcome_already` |
| `no_flights` | `forwarding_outcome_none` |
| `not_pro` | `forwarding_outcome_not_pro` |
| `error`, reason `tracking_limit` | `forwarding_outcome_limit` |
| `error`, reason `too_large` | `forwarding_outcome_too_large` |
| `error`, anything else (`search_provider_budget`, `search_rate_limited`, `search_provider_error`, `sender_rate`, `parse_*`, `internal`, unknown) | `forwarding_outcome_retry` |

States: loading skeleton for the address card; error → existing `forwarding_failed` with Try again. Every
button has a 48 dp / 44 pt target; the code is announced digit by digit.

Strings (Android `strings_forwarding.xml`; iOS key = the English text):

| Android key | English |
|---|---|
| `forwarding_step_1` (changed) | Open a booking confirmation from your airline or travel site in your email app. |
| `forwarding_action_share` | Share address |
| `forwarding_gmail_title` | Forward automatically from Gmail |
| `forwarding_gmail_step_1` | On a computer, open Gmail settings and choose "Forwarding and POP/IMAP". |
| `forwarding_gmail_step_2` | Choose "Add a forwarding address" and paste your FlightNudge address. |
| `forwarding_gmail_step_3` | Gmail sends a confirmation to FlightNudge. Come back to this screen and tap Confirm in Gmail. |
| `forwarding_gmail_step_4` | In Gmail, create a filter for your booking emails, for example mail with "itinerary" or "e-ticket" in the subject. |
| `forwarding_gmail_step_5` | In the filter, choose "Forward it to" and pick your FlightNudge address. |
| `forwarding_confirm_title` | Gmail is waiting for you to confirm |
| `forwarding_confirm_body` | Gmail wants to forward mail from %1$s. Open the link to confirm, or enter this code in Gmail settings. |
| `forwarding_confirm_body_no_account` | Gmail wants to forward mail to FlightNudge. Open the link to confirm, or enter this code in Gmail settings. |
| `forwarding_confirm_code_label` | Confirmation code |
| `forwarding_confirm_open` | Confirm in Gmail |
| `forwarding_confirm_copy_code` | Copy code |
| `forwarding_code_copied` | Code copied |
| `forwarding_confirm_done` | I've confirmed |
| `forwarding_recent_title` | Recent imports |
| `forwarding_recent_empty` | Nothing forwarded yet. |
| `forwarding_outcome_added` (plurals: one / other) | 1 flight added / %d flights added |
| `forwarding_outcome_already` | Already in your flights |
| `forwarding_outcome_none` | No flights found in this email |
| `forwarding_outcome_not_pro` | Arrived while you weren't on Pro |
| `forwarding_outcome_limit` | Flight limit reached |
| `forwarding_outcome_too_large` | The email was too large |
| `forwarding_outcome_retry` | Couldn't check this one. Forward it again later. |
| `forwarding_refresh` | Refresh |
| `forwarding_reset_action` (after the MVP line) | Get a new address |
| `forwarding_reset_message` (after the MVP line) | Your old address stops working. Update any Gmail filter that uses it. |

iOS: also replace the existing tip "Tip: in Gmail or Mail, add this address as a contact…" by the Gmail
disclosure. Android: `forwarding_intro` and the other existing strings stay.

### C.10 Tests required

Worker (`node --test`): recipient parsing (valid, wrong domain, no tag, bad token, upper case), the caps
(text cut, PDF count and size, non-PDF dropped, total size), the signature test vector of C.4, payload shape,
retry decision table (2xx / 400 / 401 / 429 / 500 / network).

Deno: `email-cloudflare.test.ts`: the test vector; stale timestamp (301 s) refused; body altered refused;
missing signature with `x-inbound-source: cloudflare` refused; legacy Postmark/shared-secret requests without sender attestation refused; duplicate
`message_id`; bounce ignored; 31st email of the day → `sender_rate`; Gmail confirmation stored before the Pro
gate and for a free user; link on another host is not stored. `ticket-rules.test.ts`: every fixture of C.8
yields exactly its `expect` (parser id, PNR, flights); no fixture needs a key; with a fake key the LLM is
called only when the rules return nothing; rule parsing does not call `reserve`; `parse-ticket` without a key
succeeds on `indigo-oneway`. Import path: `provider_budget` from search → `error = 'search_provider_budget'`.

SQL `99z4_email_forwarding.sql`: `my_forwarding_status()` shape for a new user (address created, null
confirmation, empty imports); newest non-expired, non-dismissed confirmation wins; dismiss only own rows;
confirmation rows excluded from `imports`; link check constraint; grants (`anon` cannot execute; `authenticated`
cannot read `forwarding_confirmations` directly); cascade on user delete.

Apps: `forwardingOutcome` table; parsing of the `my_forwarding_status` JSON (with and without confirmation;
unknown fields ignored); link-host guard; fallback when the RPC is missing.

---

## D. Air Time leftovers

The contract is already written: `docs/AIR_TIME_SPEC.md` steps 9, 10 and 11 of its section 0.2. This section
only fixes scope, order and ownership. Its strings are in `AIR_TIME_SPEC.md` 9.1 (the rows marked step 9, 10,
11); no new string is invented here.

| # | Item | Platform | Contract | MVP of D |
|---|---|---|---|---|
| D1 | Compact / comfortable toggle in the Flight log, persisted | iOS + Android | `AIR_TIME_SPEC` 3.4 (and the compact row of 3.5) | yes |
| D2 | Share image + share button for the Route map | iOS | 4.5 | yes |
| D3 | Share image + share button for the Delay report | iOS | 5.4 | yes |
| D4 | Globe behind the Air Time sheet with route arcs | iOS | 6, 6.1, 6.2 | after D1 to D3 |

Notes that bind:

- **D1.** iOS: `@AppStorage("flightLogDensity")`, values `comfortable` | `compact`; Android: `SettingsStore`
  key `flight_log_density` (same values) with a `Flow`; default comfortable; the toggle is hidden and
  comfortable is used at accessibility text sizes (iOS `dynamicTypeSize.isAccessibilitySize`, Android
  `isLargeText()`); labels "Show compact rows" / "Show larger rows"; Android adds the two vector drawables
  `ic_density_comfortable`, `ic_density_compact`. Pure function on both platforms:
  `effectiveDensity(stored, largeText) -> Density`, with tests (unknown stored value → comfortable).
  The local reset of account deletion (B.5) clears the key.
- **D2, D3.** iOS matches Android pixel-for-layout: same 1080 × 1350 canvas, same `SharePalette` (already in
  `AirTimeShareCards.swift`), same content order as Android's `ShareCardKind.ROUTE_MAP` and `DELAY_REPORT`
  drawing in `AirTimeShareCards.kt`, same share texts. The map is drawn on a canvas from the bundled land
  GeoJSON with `projectEquirect` (no map snapshot). Add `renderRouteMapCard` and `renderDelayReportCard` next
  to `renderAirTimeCard`, and the share buttons in `RouteMapScreen` / `DelayReportScreen` top bars (drawn only
  when the data is loaded and not empty). Projection and antimeridian splitting are pure, in `FlyTrackCore`,
  with the test cases of `AIR_TIME_SPEC` 11.2 that Android already has. If the land GeoJSON is not yet in the
  iOS bundle, add it under `ios/FlyTrack/Resources` (copy of Android's asset; it is data, not a dependency).
- **D4.** Exactly `AIR_TIME_SPEC` 6: `fullScreenCover`, MapKit `Map` with imagery, geodesic `MapPolyline`s,
  the sheet with three detents, **no auto-spin**, Reduce Motion sets the camera directly (no opening move, no
  re-centre animation), the Apple Maps legal label stays visible. The globe is now the first thing on the Air
  Time tab, inline, with an "Open globe" expand button for the full-screen view (`AIR_TIME_SPEC` 2.2).
- Android has nothing to build for D2 to D4.

Tests: D1 pure function on both platforms; D2 / D3 pure projection + content-model tests in `FlyTrackCore`
(the same numbers as Android's `shareCardContent` tests for the fixture of `AIR_TIME_SPEC` 8.6); D4 a pure
`globeCentre(airTime)` test (most visited airport, else 20° / 0°).

---

## 5. CI: `.github/workflows/backend-tests.yml` (Backend builder)

`on: pull_request`, `permissions: contents: read`, concurrency group `backend-${{ github.event.pull_request.number }}`
with `cancel-in-progress: true`. Jobs:

1. `deno`: `ubuntu-latest`, `actions/checkout@v4`, `denoland/setup-deno@v2` (Deno 2.x), then in
   `supabase/functions`: `deno test -A`.
2. `sql`: service container `postgres:16` (password `postgres`, health check `pg_isready`); install
   `postgresql-client`; `PSQL="psql -h localhost -U postgres" PGPASSWORD=postgres DB=flytrack_ci bash
   scripts/test-sql.sh`, then `… bash scripts/test-budget-concurrency.sh`. If a migration needs an extension
   the plain image lacks, the shim `supabase/tests/sql/00_supabase_shim.sql` is where it is handled (as today).
3. `email-worker`: runs only when `cloudflare/email-worker/package.json` exists
   (`if: hashFiles('cloudflare/email-worker/package.json') != ''`): `actions/setup-node@v4` (Node 22),
   `npm ci` (or `npm install` when there is no lock file), `npm test` in that folder.

`mobile-builds.yml` is not touched.

---

## 6. Small open items (do them after your MVP items; each is a few lines)

| # | Owner | Item |
|---|---|---|
| S1 | Backend | `docs/PRO_TIERS.md` still prints Hindi text in its string table (around line 425). Remove the Hindi column; the product is English only. |
| S2 | Backend | `docs/DEPLOYMENT.md`: add the new secrets and steps of section 7, and the SQL of A.2 for changing the budget. |
| S3 | Backend | `docs/SPRINT_PLAN.md`: tick the items this work completes (global budget and alert, account deletion, deletion web page, Gmail confirmation, sender check). |
| S4 | Android + iOS | Existing forwarding copy names Indian brands only (`forwarding_step_1`, iOS tip). Replaced in C.9; check no other new or touched string assumes one country. |
| S5 | Web | `web/support/index.html` "An import didn't find my flight": add one sentence that forwarded emails can be re-sent later if a check could not be done. |
| S6 | Android + iOS | `TripIt` and calendar bulk import: confirm `provider_budget` never shows the paywall or the word "limit" (A.9). |

Not in scope (do not start): Sign in with Apple, RevenueCat set-up, on-demand refresh for free users, a
retention job for `provider_calls`, an allow-list of senders per user, pushes for Gmail confirmations.

---

## 7. Owner-only steps (nobody else does these)

**A. Budget**

1. On the RapidAPI dashboard, check the plan's real monthly figure, whether it counts requests or units per
   endpoint, and the reset day. Then set `provider_budget_month_units` (about 90 % of the plan),
   `provider_budget_day_units`, `provider_budget_anchor_day` and, if endpoints cost more than 1,
   `provider_unit_weights` (SQL in A.2).
2. Optional alerts: create a Telegram bot, then
   `supabase secrets set OPS_ALERT_WEBHOOK_URL="https://api.telegram.org/bot<token>/sendMessage" OPS_ALERT_CHAT_ID="<chat id>"`.
   Any HTTPS endpoint that accepts a JSON `POST` with a `text` field works.
3. Apply migration 43, deploy `poll-flights`, `search-flight`, `search-route`, `inbound-email`, the TripIt
   functions. Run `select public.budget_status();` and confirm the numbers move.
4. Emergency stop: `update public.app_config set value = 'on' where key = 'provider_kill_switch';`.

**B. Deletion**

1. Apply migration 44; deploy `delete-account` (it verifies the JWT itself; deploy it like `search-flight`).
2. Delete a test account on each platform and check `select * from public.account_deletions order by id desc limit 1;`.
3. Play Console → Data safety → account deletion URL: `https://flightnudge.com/delete-account/`.
   App Store Connect review notes: "Settings → Account & plan → Delete account".
4. Deletion requests by email to hello@flightnudge.com: there is no admin tool yet. Until one exists, run in the
   SQL editor `select public.delete_user_data('<account id>'::uuid, 'support');` then delete the user in
   Supabase → Authentication → Users.

**C. Email**

1. Secrets: choose one long random value and set it in both places:
   `supabase secrets set INBOUND_EMAIL_SECRET=…` and, in `cloudflare/email-worker`,
   `npx wrangler secret put INBOUND_EMAIL_SECRET`.
2. Fill `INBOUND_URL` in `wrangler.toml` with the project's function URL, then `npx wrangler deploy`
   (Workers Paid plan is already active).
3. Cloudflare dashboard → flightnudge.com → Email → Email Routing: add the **subdomain**
   `in.flightnudge.com` (Settings → Subdomains) and let Cloudflare add **its** records for that name
   only: three `MX` records for `in` (in.flightnudge.com) pointing to `route1/2/3.mx.cloudflare.net` and a `TXT`
   `v=spf1 include:_spf.mx.cloudflare.net ~all` on `in`. **Do not change the MX records of
   flightnudge.com itself** (hello@flightnudge.com must keep working; send it a test mail afterwards).
4. Routing rules → Catch-all address → action "Send to a Worker" → `flightnudge-email` → enable. If the
   dashboard only offers one catch-all for the whole zone, that is fine: the worker rejects everything that is
   not `trips+<token>@in.flightnudge.com`.
5. Apply migration 45; deploy `inbound-email` and `parse-ticket`. Check
   `select value from public.app_config where key in ('inbound_email_domain','inbound_email_template');`
   gives `in.flightnudge.com` and no template (or one for this domain).
6. Test: forward a booking email from a Pro test account; then add the address in Gmail → Forwarding and check
   the confirmation card appears in the app.
7. `ANTHROPIC_API_KEY` stays optional. Without it only the rule parsers run.

**D.** Nothing for the owner beyond a look at the globe and the two iOS share images on a real iPhone.

**CI:** nothing to configure; `backend-tests.yml` needs no secrets.
