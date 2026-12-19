# FlightNudge Pro tiers: free vs Pro (owner-approved split)

## Launch limits from migration 51

This section supersedes the historical free tracking and search limits below.

* Free accounts can start tracking up to five distinct live legs per calendar month. Tracking starts when the user adds the flight. Existing tracks continue at rollout. Archiving, removing, landing or cancelling a flight does not refund the month. Re-adding the same leg within that month is allowed. Pro keeps the 300 active flight safety cap. First-flight trial benefits still apply.
* Flight links for family and friends and on-device cab reminders with delay adjustments are free. Sharing a Pro subscription remains separate.
* Free accounts share five daily provider-backed searches across flight number, route and imports. Fresh cache hits remain available. Both user counters reset at midnight in Asia/Kolkata. Provider budget days use UTC.
* Run `select public.launch_usage();` as a database administrator or service role to see monthly free trackers, distinct flights, today's search usage for current free accounts, provider reservations and refused calls. Counts include shared flights and trial users. Provider units are estimates. Reconcile them with RapidAPI usage before relying on them for billing.
* Legacy test defaults drop to 360 units monthly and 24 daily. After confirming the paid subscription, balance, endpoint weights and UTC billing anchor, apply `scripts/rapidapi-pro-budget.sql` to set a 4,500 monthly and 300 daily ceiling. The final 900 monthly and 60 daily units are reserved for priority polling (including trials). A mid-cycle plan change may require a lower ceiling until renewal. Existing usage and breaker state carry over.

## Migration 52

All plans include Live Activity and Dynamic Island on compatible iPhones, Android live notifications, forwarding booking emails to the private import address, and complete personal Air Time history. Email imports use the same search and tracking quotas as manual adds. Forwarding must be configured by the user. TripIt is separate.

Monthly and annual Pro subscribers and lifetime owners may invite up to five family members at no extra charge. Joining does not allow re-sharing. Free accounts may join with an invite. The subscription entitlement remains with the owner.

## Historical plan

> **English only since 2026-12-01: Hindi/Hinglish removed (the Hindi columns of the string tables in section 4 were deleted on 2026-12-02).** FlightNudge is a worldwide flight tracker and ships in English for now. Alerts are always English (`profiles.alert_language` is kept for old builds and is always `en`, migration `20261202000041_english_only.sql`). `values-hi`, the iOS `hi` localizations, the alert-language setting and `scripts/check-android-translations.py` no longer exist.

Status: plan for builders (branch `feat/pro-tiers`). Supersedes P3 A1 ("unlimited free tracking",
`docs/P3_CONTRACTS.md`, migration 21). Nothing here is live yet.

Rules that bind every builder:

* **The server decides.** Triggers, RPCs and Edge Functions enforce every limit. The apps only show it.
* **Machine-readable limit error stays the same.** The message stays `tracking_limit_reached` (SQLSTATE `P0001`),
  raised by `enforce_tracking_limit()`. Apps already match on this message (Android `BackendException.kt:32-36`,
  iOS `Backend.swift:187,343`, `P3Services.swift:195`, Edge `email.ts`/`tripit` `'limit'`). New: `hint` is now
  machine-readable (`free_limit` | `abuse_cap`) and `detail` is JSON `{"limit":5,"active":5,"plan":"free"}`.
* **Owner's manual lifetime Pro** (`profiles.plan='pro'`, `pro_until is null`) is unaffected. `is_pro()` is true,
  so the owner gets the 300 cap, full cadence and every Pro feature. A SQL test asserts this (section 6.2).
* **Apps: smallest diffs.** Another branch (`feat/ui-lively`) is restyling the UI. Change only gating logic,
  limit and upsell messages, and paywall feature lists. No new screens, no layout rewrites, no visual restyling.
  Reuse existing surfaces: `NoticeSurface` and `ProUpsell` on Android, and the existing notice, row and section views on iOS.
* **English only for every new or changed string** (since 2026-12-01; this line used to ask for Hindi too).
  Android: `values/`. iOS: `FlyTrack/Localizable.xcstrings` (the English text is the key).

Definitions used below:

* **Pro (account)** = `public.is_pro(user)`: own plan (subscription, trip pass, lifetime or manual grant) or family member.
* **Pro (flight)** = `public.is_pro_for_flight(user, flight)` = Pro (account) **or** the free first-flight trial
  flight. The trial is unchanged.
* **Active tracked flight** = a `user_flights` row with `archived_at is null` whose flight is upcoming or in
  progress: `act_arr is null`, `status not in ('landed','arrived','cancelled')`, and the latest known time
  (`est_arr, sched_arr, est_dep, sched_dep`, else `flight_date + 1 day`) is later than `now() - 6h`.
  Landing, cancellation or archiving frees a slot right away.

---

## 1. Feature → tier → current gate → change

Legend: **OK** = already gated as the split wants, no change. Line numbers are on `feat/pro-tiers` at `4cbee75`.

### 1.1 FREE features

| Feature | Target | Backend today | Android today | iOS today | Change needed |
|---|---|---|---|---|---|
| **Active tracked flights** | Free **5** (Pro 300 anti-abuse) | `tracking_cap()` = 100 free / 300 Pro (`migrations/20261126000021_limits_sources.sql:7-10`). Trigger `enforce_tracking_limit()` (`…021:13-34`) counts non-archived rows with arrival > now-1d. Fires on insert and on update of `archived_at` (`init.sql:300-301`) | `UserProfile.FREE_TRACKING_LIMIT=100` (`core/model/UserProfile.kt:34-43`). Copy says "the most one account can follow" (`AddFlightResults.kt:423-433`, `AddFlightUiState.kt:138-142`, `AddFlightViewModel.kt:460-469`). Comment at `PaywallScreen.kt:186` says no count benefit | `UserProfile.freeTrackingLimit=100` (`FlyTrackCore/Model.swift:427-430,457-459`). `limitReached()` (`AddFlightModel.swift:508-515`). Texts at `Screens.swift:1208,1644` and `RouteSearchViews.swift:166` | **Migration 40** (section 3): cap 5 for free, new active definition, grandfathering, past or landed flights never blocked, machine-readable hint and detail, `tracking_quota()` RPC. Apps: constants 5/300, the limit notice becomes an upsell for free users (section 4) |
| Core alerts: delay, gate, belt, cancel, divert, reinstated, check-in open/closing, fog | Free | `proOnly:false` for all of them (`_shared/diff.ts`; `checkin.ts:93`; fog `health.ts:108`). `fanOut` drops only `proOnly` events for non-Pro users (`engine.ts:242`) | `AlertType` proOnly only on INBOUND_LATE, AIRCRAFT_SWAP, CONNECTION_AT_RISK (`core/model/AlertType.kt:25,47,50`) | Same enum in FlyTrackCore | **OK.** Free flights get them at lite cadence (section 2) |
| Check-in reminders | Free | `_shared/checkin.ts` (not Pro) | `feature/checkin` | FlyTrackCore | **OK** |
| Imports: PDF/screenshot, boarding-pass scan, share sheet, Gmail | Free | `parse-ticket` (rate limit only); inserts go through the trigger | Free UI | Free UI | **OK.** The 5-limit applies to the resulting **active** flights only (trigger) |
| Calendar import | Free; past flights → logbook, not counted | Past flights: `add_logbook_legs()` never touches `user_flights` (`…038_calendar_logbook.sql:1-8,47`). Upcoming flights: normal insert → trigger | `CalendarBulk.kt:162` stops the run with `TRACKING_LIMIT` (red error). "Track all" = up to 20 (`CalendarImportViewModel.kt:181-215`) | `CalendarBulk.swift:174` `.stopAll(.trackingLimit)`. Error copy at `CalendarImportScreens.swift:485`, `CalendarImportServices.swift:177-178` | Backend: none beyond migration 40 (`tracking_quota()`). Apps: "Track all" and single "Track" pre-check `tracking_quota()` and stop at the free limit with an **upsell, not an error** (section 4.3). Rows past the limit get a new status `NEEDS_PRO` / `.needsPro` and use no search |
| Flight card, timeline, belt after landing | Free | `flight_timeline()` base data free, `detail` Pro (`…022_timeline.sql:74,191-209`) | Free | Free | **OK** |
| Share links, friends | Free | `shared-flight`, friends migrations 17/28 (friends never get Pro events: `friend-alerts.ts:45`) | Free | Free | **OK** |
| Passport, last 12 months | Free (Pro: all time) | `passport_core()` latest at `…038_calendar_logbook.sql:269-300`: free + null year → last 12 months, other years cut to the last 12 months, `pro_limited` flag; `friend_passport` uses the caller's rules (`…038:422-433`) | `PassportRoute.kt:87-94,146-147,212-213` (`ProUpsell`, copy `strings_passport.xml:51-53`) | `PassportScreen.swift:96,152-157` | **OK.** Free Year in Review is the current year, which always falls inside the last 12 months. Full past-year reviews are Pro through the same `pro_limited` cut |
| Widgets | Free | — | `LiveCoordinator.kt:46` (Next flight widget free) | FlyTrackWidget free | **OK** |
| ~~Hindi / Hinglish~~ | Removed 2026-12-01 (English only) | `alert_language` always `en` (migration 41) | removed | removed | **Removed** |

### 1.2 PRO features

| Feature | Backend today | Android today | iOS today | Change needed |
|---|---|---|---|---|
| **Unlimited active flights (cap 300)** | `tracking_cap` 300 for `is_pro` (`…021:7-10`) | `PRO_TRACKING_LIMIT=300` | `proTrackingLimit=300` | Keep 300 in migration 40 (`hint='abuse_cap'`). Copy for Pro users keeps the existing "archive some" text |
| **Faster polling** (free = lite) | One schedule for every flight. `hasPro` only chooses `{pro, free}` minutes in 4 windows (`_shared/schedule.ts:26-43,51,111-112,94,92`). Free today ≈ **103–120 calls per flight**, Pro ≈ 170–199 (includes inbound and aircraft lookups; measured, section 2.4). `hasProInterest` = `pro_tracker_count>0` or inbound watch (`engine.ts:120-121`). `pro_tracker_count` counts `is_pro_for_flight`, so the trial counts (`…008_billing.sql:57-80`). Insert uses `hasPro:false` (`engine.ts:156`). Webhook subscribe for any tracker (`engine.ts:464`) | — | — | **`schedule.ts`: new `LITE` cadence when `!hasPro`** (section 2). Pro and trial keep today's `pro` values exactly. `engine.ts:464`: subscribe webhooks only when `row.pro_tracker_count > 0`. Migration 40: `refresh_flight_trackers` re-plans a flight right away when its first Pro tracker appears, so it does not sleep through a lite gap |
| **Live Activity / Dynamic Island** | `register_live_activity()` checks only device + tracked (`…006_live_activities.sql:26-45`). `fanOut` updates every registered activity (`engine.ts:224`) | n/a | Client gate: button needs `proAccess.unlocked`, else "Show on Lock Screen with Pro" (`Screens.swift:985-998`). `register` swallows errors (`LiveActivity.swift:89-93`) | Migration 40: `register_live_activity` also requires `is_pro_for_flight` → `raise 'pro_required'` (42501). Activities already running keep updating until their flight ends (no forced freeze, e.g. a trip pass that expires mid-flight). iOS `LiveActivity.swift:92`: on `pro_required`, end that local activity (small change) |
| **Android live notification** | n/a (local, from synced data) | `LiveCoordinator.kt:144` eligibility = `accessFor(flightId) != LOCKED` (Pro or trial) | n/a | **OK.** The server cannot gate a local notification; flight data is free anyway |
| **Email-forwarding auto-import** | `inbound-email`: `!user.isPro → not_pro` (`_shared/email.ts:791`). `inbound_user()` uses `is_pro`, no trial (`…018_email_import.sql:107-111`) | `EmailForwardingRoute.kt:100` | `Wave2Screens.swift:398` | **OK** |
| TripIt sync (not in the split) | Pro (`_shared/tripit.ts:378,543`; `…032_tripit.sql:88`) | `TripItSettingsSection.kt:77-153` | `P4Screens.swift:518,607` | **Unchanged (Pro)**, as an automatic import like email forwarding. Owner to confirm (section 8) |
| **Where's my plane / INBOUND_LATE** | Inbound linking only for `pro_tracker_count>0` (`engine.ts:381,439`). `INBOUND_LATE proOnly` (`diff.ts:380`). `flight_view` masks `inbound_flight_id`/`prediction` (`…023_aircraft.sql:52-53`). `has_pro_insight` teaser. `search-flight/view.ts:54-93`, `respond.ts:20-24` | `FlightDetailUiModel.kt:100-170`, `FlightDetailViewModel.kt:139`, teaser `billing_teaser_*` | `IntelScreens.swift` teaser | **OK** |
| **Delay predictions + arrival forecast + gate prediction** | `delay_prediction`/`gate_prediction`: `pro_required` unless `is_pro_for_flight` (`…024_predictions.sql:298-310,331-342`). `flight_forecast` → `detail_locked` (`…020_forecast.sql:69-70`). Timeline `detail` Pro (`…022:74`) | `IntelRepository.kt:174-177` → Locked. `ProFeatureTeaser` | `IntelScreens.swift:31-36,505,592` | **OK** |
| **Passport full history + full Year in Review** | `passport_core` (`…038:269-300`) | see 1.1 | see 1.1 | **OK** |
| **When to leave** | Computed on the device (`…028_social.sql:9`, `crew.ts:2-3`). Nothing on the server to gate | `WhenToLeaveViewModel.kt:131-134` (Locked → `ProFeatureTeaser`, `WhenToLeaveCard.kt:60,77`) | `FlyTrackCore/LeaveBy.swift:185` | **OK** (client-only by design: device data) |
| **Connection assistant** | `my_connections()` `pro_required` (Pro, or a trial user for their trial flight) (`…025_connections.sql:169-183`). Alerts: `connection_alert_candidates` for Pro flights only (`…025:211`). `CONNECTION_AT_RISK proOnly` (`connections.ts:50`) | `AlertType.kt:50` | `IntelScreens.swift:567` | **OK** |
| **Airport health detail / trends** | `get_airport_health` → `airport_health_core(…, 'pro'|'free')` with detail numbers only for Pro (`…027_trends_public.sql:102,133`). `airport_trends` and `taxi_stats` `pro_required` (`…027:193`, `…022:226`) | `AirportHealthBlock.kt`, `IntelRepository.kt:174` | `AirportHealthCard.swift`, `IntelScreens.swift:698` | **OK** (headline level stays free; detail is Pro) |
| **Terminal maps** | `terminal-map/handler.ts:341` → 402 `pro_required` unless `is_pro`. `meta` is free. **Trial is not accepted.** | `AirportMapButtons.kt:49`, `TerminalMapRoute.kt:65` allow trial flights (`accessFor != LOCKED`). Prefetch only for Pro (`TerminalMapPrefetch.kt:62-63`) | `P4Screens.swift:232`, prefetch `FlyTrackApp.swift:376` | Gate is correct. **Already mismatched:** the apps offer the map on a trial flight, the server answers 402, and the app shows its pro-required state. Out of scope for this branch (section 8) |
| **Aircraft swap alerts** | `AIRCRAFT_SWAP proOnly` (`diff.ts:158`). Aircraft age lookup only for Pro flights (`engine.ts:366`). `aircraft_age_years` masked (`…023:58`) | `AlertType.kt:47`. Alert toggles locked (`DefaultAlertPreferences.kt:67-69`) | Locked toggles `Screens.swift:973-979` | **OK** |
| **Family plan** | `family_owner_eligible` (yearly or lifetime) (`…039_rebrand_airbourne.sql:43-58`). `is_pro` includes members (`…029_family.sql:57-70`) | `FamilyRoute.kt:260` | `PaywallScreen.swift:59-60` | **OK.** Members get the 300 cap and full cadence through `is_pro` |
| **Radar** | `radar/handler.ts:279` `pro_required` | `RadarRoute.kt:94`, `RadarEntryPoints.kt:81` | `FlyTrackCore/Radar.swift` | **OK** |
| Seat maps | — (future) | — | — | Listed on the paywall only once it ships |
| **Paywall feature list** | — | `PaywallScreen.kt:181-187`: 3 benefits (inbound, late, live) | `PaywallScreen.swift:53-60`: 4 (inbound, late, Live Activity, family) | Add "Track every trip", "Faster updates", "Delay predictions" and "And more" (section 4.5). Android also gets family. Copy only, same `Benefit(...)` / `benefit(...)` rows |
| **"Unlimited for free" copy** | — | `billing_settings_free_unlimited` (`strings_billing.xml:72-73`, hi `:68-69`), used at `ProSettingsSection.kt:103` | `Screens.swift:1225-1226` | Replace with the free-plan text (section 4.4) |

---

## 2. Lite polling cadence (`supabase/functions/_shared/schedule.ts`)

### 2.1 Rule

`ScheduleContext.hasPro` keeps its meaning: at least one **Pro-for-this-flight** tracker (plan, family or trial),
or an inbound watch. `hasPro === true` → **full cadence: today's `pro` numbers, unchanged.**
`hasPro === false` → **lite cadence.** Today's `free` numbers (`h3to90m.free=10`, `gateWindow.free=3`, `approach.free=4`,
`beltWindow.free=2`) are no longer used. Drop the `{pro, free}` pairs, keep the `pro` value as the single
`CADENCE` value, and add `LITE`. The inbound-only path (`schedule.ts:65-75`) and the hard stops
(`schedule.ts:57-63`) are unchanged. The error backoff is unchanged (it is already capped by the normal cadence).

### 2.2 The lite table (validated prototype)

```ts
/** Free flights (no Pro / trial tracker): ~20-25 provider calls per flight in total. Minutes. */
export const LITE = {
  firstPollBeforeDepH: 48, // first scheduled poll at T-48h (full: T-72h)
  h72to24: 1440,           // effectively "at T-48h, then at T-24h" (band boundaries still clamp)
  h24to6: 360,             // T-24, T-18, T-12
  h6to3: 180,              // T-6
  h3to90m: 90,             // T-3
  gateWindow: 15,          // T-90m → off-block: T-90,-75,-60,-45,-30,-15,0 (gate, boarding, departure)
  overdueAfterDepMin: 60,  // review fix: >1h past (est.) departure and still not departed …
  overdue: 30,             // … every 30 min (a provider that never reports off-block: ~39 calls, not ~60)
  airborne: 120,           // still clamped to wake exactly at the approach window
  approach: 20,            // last 40 min before ETA: ETA-40, ETA-20, ETA
  beltWindow: 8,           // landed → belt known
  afterBelt: 20,           // one more look for a belt change / at-gate
  beltStopAfterLandMin: 30,// stop 30 min after landing (full: 45)
  cancelledRecheck: 60,    // full: 30 (a "reinstated" is still caught)
  unknown: 180,            // full: 60
  // no burst: a change does NOT shorten the next lite poll (full: re-check in 2 min)
} as const;
```

The edits in `nextPollAt` (prototype diff, about 15 lines):

* `const lite = !ctx.hasPro;`
* `until > first` with `first = (lite ? LITE.firstPollBeforeDepH : 72) * H` → `return new Date(dep - first)`.
* Every band picks `lite ? LITE.x : CADENCE.x`.
* Landed branch: `if (now > landed + (lite ? LITE.beltStopAfterLandMin : 45) * MIN) return null;`.
* `if (ctx.changedThisPoll && !lite) minutes = Math.min(minutes, CADENCE.burst);`.
* The webhook doubling stays (free flights no longer get webhooks, see 2.3).

### 2.3 Engine and SQL changes that go with it

* `engine.ts:464`: `row.tracker_count > 0` → `row.pro_tracker_count > 0` (webhooks are paid; lite flights poll only).
  *As built:* the unsubscribe check also uses `pro_tracker_count` (`<= 0` instead of `tracker_count === 0`), so a flight
  whose last Pro tracker leaves drops its webhook on the next poll; otherwise the webhook doubling would slow lite further.
* `engine.ts:156` (`ingest` insert, `hasPro:false`): keep it. The row has no trackers yet. Migration 40's
  `refresh_flight_trackers` sets `next_poll_at = now()` when a flight gets its **first** Pro-for-flight tracker
  (`pro_tracker_count` 0 → >0) while `next_poll_at` is in the future, but never sooner than 2 min after the last poll
  (`least(next_poll_at, greatest(now(), last_polled_at + 2 min))`, the toggle-abuse guard). The next poll then re-plans
  at full cadence. *As built:* the draft skipped the re-plan entirely when the last poll was < 2 min ago, which left the
  common "search, then track as Pro" flow (the search has just polled and planned a lite gap) on the lite gap for up to
  hours; the built version pulls it to 2 min after that poll instead. This also covers buying Pro: `profile_plan_changed` recounts every
  flight of the user. The cost is at most one extra call per flight upgrade. Going Pro → lite needs nothing: the next poll
  computes the lite gap.
* `hasProInterest` (`engine.ts:120-121`) is unchanged.

### 2.4 Call-count estimate (measured with the real engine + mock provider)

Method: `searchFlight` + one tracker, `runPollCycle` every 30 s from T-4 days to the end, counting
`h.provider.calls` (same harness as `tests/engine.test.ts:11-27`). Columns are 6E mock scenarios 2340–2349.

| Scenario | Today free | Today Pro (= unchanged full) | **Lite (prototype)** | Alerts lite vs today |
|---|---|---|---|---|
| 2340 on time | 106 | 175 | **21** | same set |
| 2341 / 2342 on time | — | 178 / 169 | **21 / 21** | same |
| 2343 delay | 109 | 178 | **23** | same (DELAY ×2) |
| 2344 delay reduced | — | 181 | **20** | same |
| 2345 gate change | 107 | 176 | **21** | same (GATE_CHANGE) |
| 2346 cancelled | — | 89 | **12** | same |
| 2347 inbound late | 120 | 199 | **24** | same, minus INBOUND_LATE (Pro-only anyway) |
| 2348 belt change | 103 | 170 | **21** | same (BELT_CHANGE caught) |
| 2349 diverted | — | 173 | **21** | same |

Budget by hand for a 2 h domestic flight: T-48, T-24, T-18, T-12, T-6, T-3 (6) + gate window, 7 polls at 15 min
+ departure check (1) + approach wake-up (1) + ETA-20 and ETA (2) + belt 1–3 + after-belt (1) + the poll on track
(1) ≈ **20–22**. Long-haul (10 h airborne): the 120-min airborne cap adds about 4 → about 25. An *unannounced* departure delay
adds one poll per 15 min for the first hour past STD, then one per 30 min (review fix) (an announced delay moves the bands with `estDep`, so it adds nothing).

Alert latency on lite, worst case: gate/boarding/departure ≤ 15 min; delay detected at the next band (≤ 6 h when the flight is
more than 24 h away, ≤ 90 min inside T-3h, ≤ 15 min in the gate window); landing ≤ 20 min; belt ≤ 8 min. That is "reasonable", and
it is the honest selling point for "Faster updates" on the paywall.

---

## 3. Free-limit enforcement: `supabase/migrations/20261202000040_pro_tiers.sql`

Register it in `scripts/test-sql.sh` after `…039_rebrand_airbourne.sql` (the single `for f in …` line, before
`supabase/seed.sql`). The draft below passed the **whole** SQL suite with the fixture edits listed in 6.2, plus a new
test file (`99x1_pro_tiers.sql`, outlined in 6.2), on local Postgres 16.

```sql
-- Pro tiers (docs/PRO_TIERS.md): free = 5 ACTIVE tracked flights, Pro = 300 (anti-abuse).
-- Error stays 'tracking_limit_reached' (P0001); hint is 'free_limit' | 'abuse_cap'; detail is JSON.
-- Grandfathering: only INSERT / un-archive is checked, so users already above 5 keep their rows.

-- Is this flight upcoming or in progress? (landing / cancel / 6h past the last known time frees the slot)
create or replace function public.flight_is_active(p_flight uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.flights f
     where f.id = p_flight
       and f.act_arr is null
       and f.status not in ('landed', 'arrived', 'cancelled')
       and coalesce(f.est_arr, f.sched_arr, f.est_dep, f.sched_dep, (f.flight_date + 1)::timestamptz)
           > now() - interval '6 hours');
$$;

create or replace function public.active_tracked_count(p_user uuid, p_except uuid default null) returns integer
language sql stable security definer set search_path = '' as $$
  select count(*)::int
    from public.user_flights uf
    join public.flights f on f.id = uf.flight_id
   where uf.user_id = p_user and uf.archived_at is null
     and (p_except is null or uf.id <> p_except)
     and f.act_arr is null
     and f.status not in ('landed', 'arrived', 'cancelled')
     and coalesce(f.est_arr, f.sched_arr, f.est_dep, f.sched_dep, (f.flight_date + 1)::timestamptz)
         > now() - interval '6 hours';
$$;

create or replace function public.tracking_cap(p_user uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select case when public.is_pro(p_user) then 300 else 5 end;
$$;

create or replace function public.enforce_tracking_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_active int;
  v_limit  int;
  v_pro    boolean;
begin
  if new.archived_at is not null then return new; end if;                  -- archived insert / archiving
  if tg_op = 'UPDATE' and old.archived_at is null then return new; end if; -- was already active
  if tg_op = 'INSERT' and exists (select 1 from public.user_flights uf               -- re-track: 23505 answers
                                   where uf.user_id = new.user_id and uf.flight_id = new.flight_id) then
    return new;                                                             -- (review fix, see Notes)
  end if;
  if not public.flight_is_active(new.flight_id) then return new; end if;   -- past / landed / cancelled: no slot
  perform pg_advisory_xact_lock(hashtextextended('tracking_limit:' || new.user_id::text, 0));
  v_pro := public.is_pro(new.user_id);
  v_limit := case when v_pro then 300 else 5 end;
  v_active := public.active_tracked_count(new.user_id, new.id);
  if v_active >= v_limit then
    raise exception 'tracking_limit_reached' using errcode = 'P0001',
      detail = jsonb_build_object('limit', v_limit, 'active', v_active,
                                  'plan', case when v_pro then 'pro' else 'free' end)::text,
      hint = case when v_pro then 'abuse_cap' else 'free_limit' end;
  end if;
  return new;
end $$;
-- (trigger user_flights_limit from init.sql stays: before insert or update of archived_at)

-- For the apps: how many slots are left (calendar "Track all", limit notice). Caller only.
create or replace function public.tracking_quota() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_pro boolean; v_limit int; v_active int;
begin
  if v_user is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  v_pro := public.is_pro(v_user);
  v_limit := case when v_pro then 300 else 5 end;
  v_active := public.active_tracked_count(v_user);
  return jsonb_build_object('plan', case when v_pro then 'pro' else 'free' end, 'limit', v_limit,
    'active', v_active, 'remaining', greatest(v_limit - v_active, 0), 'over_limit', v_active > v_limit);
end $$;

-- Live Activity: Pro for this flight (plan, family or trial). Body as in …006 plus the last check.
create or replace function public.register_live_activity(p_fcm_token text, p_flight_id uuid, p_activity_token text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_device uuid;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_activity_token is null or p_activity_token !~ '^[0-9a-f]{16,}$' or char_length(p_activity_token) > 512 then
    raise exception 'invalid_token' using errcode = '22023';
  end if;
  select id into v_device from public.devices where fcm_token = p_fcm_token and user_id = auth.uid();
  if v_device is null then raise exception 'device_not_registered' using errcode = '22023'; end if;
  if not exists (select 1 from public.user_flights
                  where user_id = auth.uid() and flight_id = p_flight_id and archived_at is null) then
    raise exception 'not_tracked' using errcode = '22023';
  end if;
  if not public.is_pro_for_flight(auth.uid(), p_flight_id) then
    raise exception 'pro_required' using errcode = '42501';
  end if;
  insert into public.live_activities (user_id, device_id, flight_id, activity_token)
  values (auth.uid(), v_device, p_flight_id, p_activity_token)
  on conflict (device_id, flight_id) do update
     set user_id = excluded.user_id, activity_token = excluded.activity_token, updated_at = now();
end $$;

-- Lite → full cadence at once when a flight gets its first Pro-for-flight tracker (section 2.3).
-- Body = …008_billing.sql:57-80 plus the second WHEN.
create or replace function public.refresh_flight_trackers(p_flight uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_total int; v_pro int;
begin
  perform 1 from public.flights where id = p_flight for no key update;
  select count(*), count(*) filter (where public.is_pro_for_flight(uf.user_id, p_flight))
    into v_total, v_pro
    from public.user_flights uf where uf.flight_id = p_flight and uf.archived_at is null;
  update public.flights f
     set tracker_count = v_total,
         pro_tracker_count = v_pro,
         next_poll_at = case
           when v_total > 0 and f.next_poll_at is null
                and coalesce(f.act_arr, f.est_arr, f.sched_arr, now()) > now() - interval '45 minutes'
                and (f.last_polled_at is null or f.last_polled_at < now() - interval '15 minutes')
             then now()
           when v_pro > 0 and f.pro_tracker_count = 0 and f.next_poll_at > now()
                and (f.last_polled_at is null or f.last_polled_at < now() - interval '2 minutes')
             then now()
           else f.next_poll_at end
   where f.id = p_flight;
end $$;

revoke execute on function public.flight_is_active(uuid) from public, anon, authenticated;
revoke execute on function public.active_tracked_count(uuid, uuid) from public, anon, authenticated;
grant execute on function public.flight_is_active(uuid) to service_role;
grant execute on function public.active_tracked_count(uuid, uuid) to service_role;
revoke execute on function public.tracking_cap(uuid) from public, anon, authenticated;
grant execute on function public.tracking_cap(uuid) to service_role;
revoke execute on function public.enforce_tracking_limit() from public, anon, authenticated;
revoke execute on function public.tracking_quota() from public, anon;
grant execute on function public.tracking_quota() to authenticated;
revoke execute on function public.refresh_flight_trackers(uuid) from public, anon, authenticated;
grant execute on function public.refresh_flight_trackers(uuid) to service_role;
```

Notes:

* **Grandfathering.** No data is touched. Users above 5 keep every row and are refused new active rows
  (insert or un-archive) until landing or archiving brings them below 5. Their flights switch to the lite cadence
  on the next poll, because cadence follows Pro, not the count.
* **Trial.** The trial flight is one of the 5 (the user is not `is_pro`) and is polled at full cadence.
* **Trip pass** (`is_pro_own` while `pro_until` is in the future): cap 300 during the pass. Grandfathered afterwards.
* **Bulk paths.** `import_track_flight` (email, Pro-only) and TripIt (Pro-only) already map the error to `'limit'`
  (`…018:150`, `…032:76`). Unchanged.
* **Re-tracking (review fix).** An INSERT for a flight the user already has skips the count, so the unique
  constraint answers `23505` and the apps take their "un-archive / already tracked" path. Without this, a free
  user at 5/5 re-tapping Track (or calendar "Track all" over already-tracked rows) got `tracking_limit_reached`,
  because the existing active row counted itself. Un-archiving is still checked (UPDATE of `archived_at`).
* **Race safety.** The advisory lock from migration 21 is kept, so parallel inserts cannot both take the 5th slot.
* **Comms query (read-only, run before launch):**
  `select count(*) from public.profiles p where not public.is_pro(p.id) and public.active_tracked_count(p.id) > 5;`

---

## 4. Upsell and limit UX (copy en + hi)

General rules: the free limit is **not an error**. Use the accent / tertiary colours already used by
`NoticeSurface` (`AddFlightResults.kt:425-433`), not `errorContainer`. iOS: the existing notice line with
`FlyColor.accent`, not `FlyColor.cancelled`. Crew mode (`LocalUpsellsHidden` / `shell.p3.crewMode`) hides every
Pro mention: there, show the existing archive wording with the limit number (`search_limit_message` /
the current iOS text).

Which variant to show:
* Track result `TrackingLimitReached(hint)`: `hint == "abuse_cap"` → today's archive message (limit 300).
  Anything else (`"free_limit"`, null, or an old server) → free upsell when the profile is not Pro, else archive message.
* `ActionResult.TrackingLimitReached` (un-archive, no hint): decide from the profile (`ProState.isPro`).
* Limit number: `UserProfile.FREE_TRACKING_LIMIT = 5` / `freeTrackingLimit = 5`, `PRO_… = 300`.

### 4.1 Add flight / search / route search (track button)

Android: `TrackProblem.LimitReached(limit, canUpgrade: Boolean)` (`AddFlightUiState.kt:142`). Free → `NoticeSurface`
with title + body below, `actionLabel = billing_action_see_plans` opening the paywall (`LocalPaywallLauncher`),
and the existing "Go to my flights" as the second action if `NoticeSurface` supports one. Otherwise put
"Go to my flights" in the body text, with no layout change.
iOS: `TrackProblem.limitReached(limit:, proLimit:)` already has `proLimit` (non-nil = can upgrade,
`AddFlightModel.swift:76,508-515`; `RouteSearch.swift:301-302` passes `proLimit: nil`; fix it to use the same helper). Text in
`trackText` (`Screens.swift:1644`) and `RouteSearchViews.swift:166`.

| Android key (new unless noted) | English |
|---|---|
| `addflight_limit_free_title` (plurals, %1$d) | one: "You're tracking %1$d flight" · other: "You're tracking %1$d flights" |
| `addflight_limit_free_message` (plurals, %1$d) | other: "The free plan follows up to %1$d upcoming flights at a time. A slot opens when a flight lands or you archive it. Go Pro to track all your trips." (one: same with "flight") |
| `billing_action_see_plans` (existing) | "See Pro plans" |
| `addflight_limit_action` (existing) | "Go to my flights" |

iOS keys (English = key): `"You're tracking %lld flights"`, `"The free plan follows up to %lld upcoming flights at a time. A slot opens when a flight lands or you archive it. Go Pro to track all your trips."`,
plus the existing `"See Pro plans"`. One plural-variant entry in the xcstrings for `%lld`, as the file already does
for other counts.

### 4.2 Flights list and flight detail (un-archive, track from a share link)

| Key | English |
|---|---|
| Android `flights_message_tracking_limit_free` (plurals, %1$d) | "Free tracks %1$d flights at a time. Archive one or go Pro." |
| Android snackbar action: `billing_settings_go_pro` (existing, "Go Pro") | — |
| iOS `detailMessage(.trackingLimitReached)` (`Screens.swift:1208`): new key `"Free tracks %lld flights at a time. Archive one or go Pro."` | same |

Android: `FlightsRoute.kt:241` and `FlightDetailScreen.kt:224` pick the free text when not Pro. `FlightsSnackbar`
(`FlightsRoute.kt:244-253`) gets `actionLabel = Go Pro` for that message (it already supports an action) and opens the paywall.
The detail snackbar stays text-only, which is the smallest diff.

### 4.3 Calendar import ("Track all", banner "Track")

Logic (both apps, FlyTrackCore / `CalendarBulk.kt`):
1. Before the upcoming phase, call `tracking_quota()` once (new repo method). If `plan == "free"`, run only the first
   `min(MAX_TRACK_PER_RUN, remaining)` rows. Mark the rest **`NEEDS_PRO`** (`RowStatus.NEEDS_PRO` /
   `CalendarRowStatus.needsPro`) with **no search** (no provider cost). If `tracking_quota` fails (offline or old server),
   keep today's flow.
2. A `TrackingLimitReached` during the run (race) → `StopAll(NEEDS_PRO)` instead of `TRACKING_LIMIT` for free
   users. `TRACKING_LIMIT` stays for `abuse_cap`.
3. `needsPro` is retryable (iOS `CalendarBulk.swift:35`) and is not a failure (does not count toward
   `MAX_FAILURES_IN_A_ROW`). `FinishCounts` gets `needsPro`. When > 0, the finish state shows the existing upsell
   surface (Android `ProUpsell`-style `Surface`, iOS existing notice) with the copy below.
4. Past flights → logbook, unchanged and never counted.

| Key | English |
|---|---|
| Android `calendarimport_status_needs_pro` / iOS `"Free plan is full. Go Pro to track this one."` | "Free plan is full. Go Pro to track this one." |
| Android `calendarimport_free_limit_title` (plurals %1$d = waiting rows) / iOS `"%lld flights not tracked yet"` | one: "%1$d flight not tracked yet" · other: "%1$d flights not tracked yet" |
| Android `calendarimport_free_limit_body` (plurals %1$d = limit) / iOS `"The free plan tracks %lld upcoming flights at a time, so we stopped there. Go Pro to track the rest now, or come back when a flight lands."` | as key |
| action: `billing_action_see_plans` / `"See Pro plans"` | existing |

Wiring: `CalendarImportBanner.kt:237`, `CalendarImportRoute.kt:375`, `CalendarImportViewModel.kt:181-215`,
`CalendarBulk.kt:130-175`. iOS: `CalendarBulk.swift:24,35,120-180,215-226`, `CalendarImportScreens.swift:333,485`,
`CalendarImportServices.swift:177-178`. The existing red `calendarimport_status_tracking_limit` / iOS
"You're tracking the most flights allowed…" stays only for the 300 cap.

### 4.4 Settings: free-plan line (replaces "track as many flights as you like")

| Key | English |
|---|---|
| Android `billing_settings_free_plan` (new, %1$d; **delete** `billing_settings_free_unlimited` in `values` and `values-hi`) / iOS replace the `Screens.swift:1226` key | "Free plan: up to %1$d upcoming flights at a time, with all core alerts. Pro tracks all your trips, updates faster and adds the live notification, Where's my plane and delay predictions." (iOS: "…the Live Activity, Where's my plane…") |

Also update the stale code comments that say "unlimited" (`UserProfile.kt:34-37`, `AddFlightUiState.kt:138-141`,
`AddFlightResults.kt:424`, `PaywallScreen.kt:186`, `strings_billing.xml:72`, `Model.swift:427-428`,
`Screens.swift:1225`, `AddFlightViewModel.kt:460-463`).

### 4.5 Paywall benefits (copy only; same row components)

Order: Track every trip · Faster updates · Where's my plane (existing) · Late-aircraft alerts (existing) ·
Live notification / Live Activity (existing) · Delay predictions · Family sharing (iOS existing, Android new) · And more.

| Android key | English title / body |
|---|---|
| `billing_benefit_trips_title` / `_body` (%1$d) | "Track every trip" / "Free follows %1$d flights at a time. Pro follows all of them." |
| `billing_benefit_fast_title` / `_body` | "Faster updates" / "Pro checks your flight every few minutes around departure and landing, so gate and belt alerts reach you sooner." |
| `billing_benefit_predict_title` / `_body` | "Delay predictions" / "How late your flight is likely to be, and when you will really land." |
| `billing_benefit_family_title` / `_body` | "Family sharing" / "On a yearly plan, share Pro with up to five family members." (iOS existing key) |
| `billing_benefit_more_title` / `_body` | "And more" / "When to leave, connection help, airport trends, terminal maps, radar, aircraft swap alerts, your full Passport and email import." |

iOS: the same English strings as keys in `PaywallScreen.swift:53-60` (icons: `list.bullet`, `bolt`, `chart.line.uptrend.xyaxis`,
`ellipsis.circle`). The "Track every trip" body uses `%lld`. Prices still come from the stores (₹499/mo, ₹4,999/yr and the ₹99
trip pass are store configuration, not code).

---

## 5. Builder work list (file:line)

### Backend (supabase/**, scripts/**, docs/**)
1. `supabase/migrations/20261202000040_pro_tiers.sql`: section 3, verbatim.
2. `scripts/test-sql.sh:9`: add the migration after `…039_rebrand_airbourne.sql`.
3. `supabase/functions/_shared/schedule.ts:26-43,49-131`: `LITE` + `lite` branches (section 2.2). Update the header
   comment (`:7-9`) and `ScheduleContext.hasPro` doc (`:13`).
4. `supabase/functions/_shared/engine.ts:464`: webhook subscribe only when `pro_tracker_count > 0`.
5. Tests: section 6.1 and 6.2.
6. No change: `diff.ts`, `connections.ts`, `email.ts`, `tripit.ts`, `radar`, `terminal-map`, `search-flight`.

### Android (android/**)
1. `core/model/UserProfile.kt:34-43`: `FREE_TRACKING_LIMIT = 5`, fix the doc comment.
2. `feature/addflight/AddFlightUiState.kt:138-142`: `LimitReached(limit, canUpgrade)`. `AddFlightViewModel.kt:362,460-469`:
   free unless `hint == "abuse_cap"` or Pro. `AddFlightResults.kt:423-433`: free copy + paywall action, crew mode → old copy.
3. `data/remote/BackendException.kt`: helper `isFreeLimit` (`hint == "free_limit"`). `core/result/Results.kt:70`: fix the stale comment.
4. `feature/flights/FlightsViewModel.kt:54,210,224` + `FlightsRoute.kt:241-253`, `FlightDetailViewModel.kt:250,342` +
   `FlightDetailScreen.kt:224`: free text (and the Flights snackbar "Go Pro" action).
5. Calendar: `CalendarBulk.kt:130-175` (quota pre-check, `NEEDS_PRO`), `CalendarImportViewModel.kt:181-215`,
   `CalendarImportBanner.kt:237`, `CalendarImportRoute.kt:375` (+ finish upsell), `RowStatus` enum. New API call
   `tracking_quota` in `data/remote/TravelApi.kt` (next to `RPC_MY_PASSPORT`, `:112`) and the repository.
6. `feature/billing/ui/PaywallScreen.kt:181-187`: benefits. `ProSettingsSection.kt:103`: new free-plan key.
7. Strings: `values{,-hi}/strings_addflight.xml`, `strings_flights.xml`, `strings_calendarimport.xml`,
   `strings_billing.xml` (section 4). Delete `billing_settings_free_unlimited` in both locales.
8. No change: `LiveCoordinator.kt`, `WhenToLeave*`, `Passport*`, `Radar*`, `TerminalMap*`, `EmailForwardingRoute.kt`.

### iOS (ios/**)
1. `FlyTrackCore/Sources/FlyTrackCore/Model.swift:427-430`: `freeTrackingLimit = 5`, comment.
2. `AddFlightModel.swift:365,508-515`: free → `proLimit: 300`; `abuse_cap` hint or Pro → `proLimit: nil`. Pass the hint through
   `Results.swift:39` (`trackingLimitReached(String?)` already carries it). `RouteSearch.swift:301-302`: same helper.
3. `CalendarBulk.swift:24,35,120-180,215-226`: `needsPro` + quota pre-check (new `tracking_quota` call in the
   `FlightRepository` protocol and its `Backend.swift` implementation).
4. `FlyTrack/Screens.swift:1208,1225-1226,1644`, `RouteSearchViews.swift:166`, `CalendarImportScreens.swift:485`,
   `CalendarImportServices.swift:177-178`: copy + paywall route (`shell.path.append(Route.paywall)`), crew mode → no Pro.
5. `PaywallScreen.swift:53-60`: benefits. `LiveActivity.swift:89-93`: on `pro_required`, end the local activity.
6. `Localizable.xcstrings`: every new key with `hi`.

---

## 6. Test cases

### 6.1 Deno (`cd supabase/functions && deno test -A`)

**Existing tests that will fail and must be rewritten** (prototype run: 9 failures):
* `tests/schedule.test.ts`: every test that uses `hasPro:false` and asserts today's free minutes (lines 11-79: T-72h
  first poll, `h3to90m` 10, gate 3, delay window 20, airborne/approach 4, belt 2/5/45, burst 2, cancelled 30). Run them
  with `hasPro:true` to keep covering the full cadence, and add lite twins.
* `tests/engine.test.ts:191-203` (stale webhook): the free tracker has no gate by T-100 min under lite. Run it to `S - 85 min`
  or track as Pro.

**New:**
* Lite: first poll at T-48h; T-24/18/12/6/3h; 15 min in the gate window (also past STD); airborne wake-up exactly at ETA-40;
  approach 20; belt 8 → 20 → stop at landing+30; cancelled 60; **no burst** after a change; webhook doubling still applies.
* Full (Pro/trial) numbers are identical to today: snapshot the old table with `hasPro:true`.
* Budget: `simulateFlight`-style runs with **only a free tracker** for 2340–2349: each ≤ 25 calls (measured 12–24);
  with a Pro tracker each matches today's numbers ±0 (measured 169–199). The alert set for free equals today's free set.
* `engine.ts:464`: a free-only flight inside 30 h does not subscribe; with a Pro tracker it does (provider with
  `supportsWebhooks:true` stub).
* fanOut: free recipients still get core alerts; `INBOUND_LATE`/`AIRCRAFT_SWAP` stay Pro-only (existing tests stay green).

### 6.2 SQL (`service postgresql start; su postgres -c "bash scripts/test-sql.sh"`)

**Existing fixtures that break with migration 40** (prototype fixes in parentheses; after them the suite passed):
* `10_rls_triggers.sql:92-93,129-135`: B's re-upgrade bumps flight 1 to `now()` (by design). (After the
  `plan='pro'` line at `:93`, set flight 1 `next_poll_at = now() + 1h`.) `:136-152`: 99 → 4 flights, message "6th".
* `98_email_import.sql:150-160`: free user with 100 active → 5 (`generate_series(0, 4)`).
* `99s1_limits_route_search.sql:1,17,34-48`: `tracking_cap` free = 5; the free user tracks 5, the 6th fails.
* `99s4_family.sql:255`: "free cap again" = 5.
* `99t2_predictions.sql:65-67`: the free user `a3b02` tracks 6 active flights; leave flight `…0006` out for that user.

**New file `supabase/tests/sql/99x1_pro_tiers.sql`** (drafted and passing):
* Free user tracks 5; the 6th → `tracking_limit_reached`, `pg_exception_hint = 'free_limit'`, detail JSON `limit=5`.
* Inserting a landed or past flight while at 5 succeeds (no slot used). An archived insert succeeds.
* Archive one → can add one. Un-archive while at 5 → `tracking_limit_reached`.
* Landing (`act_arr` set or status `landed`) frees a slot. Cancelled frees a slot.
* Grandfathered: 7 active rows inserted with the trigger disabled → `active_tracked_count = 7`, insert refused,
  rows untouched. `tracking_quota()` → `over_limit true, remaining 0`.
* Lifetime Pro (`plan pro`, `pro_until null`) tracks 10 (cap 300, `hint 'abuse_cap'` only at 300). Family member → 300.
  Trip pass active → 300.
* `tracking_quota()`: `not_authenticated` for anon. Correct for free, Pro and over-limit users.
* `register_live_activity`: free non-trial flight → `42501 pro_required`; trial flight and Pro → OK (40_live_activities stays green).
* `refresh_flight_trackers`: first Pro tracker on a flight with `next_poll_at` in 3 h → `next_poll_at = now()`; a second Pro
  tracker → unchanged; `last_polled_at` within 2 min → `last_polled_at + 2 min` (as built, see 2.3).
* `calendar` source insert counts like any other; `add_logbook_legs` never counts.

### 6.3 Android (`./gradlew … :app:testDebugUnitTest :app:assembleDebug`)
Update: `AddFlightViewModelTest.kt:728-757` (100 → 5, `canUpgrade`), `CalendarBulkTest.kt:176-179`
(free → `NEEDS_PRO`), and check `FlightRepositoryImplTest.kt:184-191`, `FlightRepositoryP3Test.kt:140`.
New: hint `abuse_cap` → archive copy, `free_limit`/null + free profile → upsell; crew mode → no upsell;
calendar quota pre-check (remaining 2 of 4 selected → 2 tracked, 2 `NEEDS_PRO`, 2 searches only); quota failure →
old flow; `NEEDS_PRO` is not a failure in a row. Translation check passes (plurals in both locales).

### 6.4 iOS (FlyTrackCore XCTests; no toolchain here, review carefully)
Update: `P3SearchSocialTests.swift:403-404` (5/300), `BehaviorTests.swift:181-185` (hint → `proLimit`),
`CalendarImportV2Tests.swift:423-429` (`needsPro`). New: the same cases as Android in FlyTrackCore
(`AddFlightModel`, `RouteSearch`, `CalendarBulk`).

---

## 7. File ownership

| Builder | Owns | Must not touch |
|---|---|---|
| **backend** | `supabase/**` (migration 40, `_shared/schedule.ts`, `_shared/engine.ts`, Deno + SQL tests), `scripts/**` (`test-sql.sh`), `docs/**` (this file; mark P3 A1 superseded in `docs/P3_CONTRACTS.md`) | `android/**`, `ios/**` |
| **android** | `android/**` (logic, strings `values` + `values-hi`, unit tests) | layout and visual styling (owned by `feat/ui-lively`), `supabase/**` |
| **ios** | `ios/**` (FlyTrackCore logic and tests, `FlyTrack/*` copy and gating, `Localizable.xcstrings`) | layout and visual styling, `supabase/**` |

Contract between them: error message `tracking_limit_reached` + hint `free_limit|abuse_cap` + detail JSON; RPC
`tracking_quota()` → `{plan, limit, active, remaining, over_limit}`; `register_live_activity` → `pro_required` (42501);
free limit 5, Pro cap 300.

## 8. Open questions / out of scope

1. **TripIt sync**: kept Pro (automatic import like email forwarding). The split lists it under neither tier.
2. **Terminal map on a trial flight**: the apps offer it (`AirportMapButtons.kt:49`, `TerminalMapRoute.kt:65`) and the server
   refuses with 402 (`terminal-map/handler.ts:341`, `is_pro` only). This mismatch existed before this branch. Either the server
   accepts `is_pro_for_flight` with a flight id, or the apps use `isPro`. Not part of this branch.
3. **Crew mode** users on the free plan are limited to 5 too (no upsell is shown). Confirm that this is wanted.
4. **Web** (`web/`) and store listings: check marketing copy for "unlimited free tracking" (no builder owns `web/`).
5. Running Live Activities of a user who loses Pro keep updating until the flight ends (graceful). New ones are refused.
