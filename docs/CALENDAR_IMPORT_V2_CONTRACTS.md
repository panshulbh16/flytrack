# Calendar import v2: contracts

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker (no "India-first" positioning); alerts and app text are English. See `supabase/migrations/20261202000041_english_only.sql`.

Renamed to FlightNudge on 2026-12-01; old names below are historical.

This upgrades P3 A3 (device calendar import) into "Find my flights". Three builders work from this file at the same time and do not talk to each other: **backend**, **Android** and **iOS**. If something here looks wrong, follow it anyway and write the doubt in your summary. Do not change this file.

All earlier contracts (P1, P2, P3, P4) still apply unless this file says otherwise. Where this file and `docs/P3_CONTRACTS.md` A3 disagree, this file wins.

## 0. Owner decisions (final)

1. **Calendar import is free for everyone.** Scanning, reviewing and adding have no Pro gate any more. What a tracked flight gets (alerts, Pro extras) follows the normal free/Pro rules. The trial-flight rules do not change: the first non-archived `user_flights` insert of a never-trialled free user still becomes the trial flight (bulk tracking goes soonest first, so the trial lands on the soonest flight).
2. **Past flights from the calendar go into a logbook with no provider call.** Flight number, route and date come from the calendar. The distance is the great-circle distance between the airports. They count in Passport and show a "From calendar" label. **Zero AeroDataBox calls** for them. Upcoming flights still use the normal search-and-track path (one `search-flight` call each), deduplicated and capped (section 5).

Also fixed by this contract:

* **Privacy.** Event text (title, notes, location, attendees, ids) never leaves the phone and is never logged. Only parsed fields are sent: flight number, airports, date and departure time. The calendar event id (`sourceId`) is never sent either.
* **No new permissions.** Android keeps `READ_CALENDAR` only. iOS keeps EventKit full access only. The permission is asked **only** when the user taps "Find my flights" (or "Allow calendar access").
* **No notifications and no background job in v2.** Auto-pickup runs at app start and on foreground only, and shows an in-app banner. Android adds no WorkManager job and iOS adds no BGTask. A later version may add a notification.

## 1. Words used in this file

| Word | Meaning |
|---|---|
| candidate | One `CalendarCandidate` from the existing parser, after `splitLegs` (one per leg). |
| find | One row the results screen shows, built from a candidate (section 3). |
| `sourceId` | The parser's stable id: `device:<event>:<start>`, plus `:legN` for split legs. It is per device and per platform and is never sent to the server. |
| today | The local date in the user's **home time zone** (Android `HomeTimeZone`, iOS `TimeZone.current.identifier`, as the v1 code does). |
| n-key | `n:{CARRIER}{NUMBER}:{YYYY-MM-DD}`, e.g. `n:6E2341:2026-03-12`. Built from `parseFlightNumber(..).carrier + .number` (leading zeros already removed: `SQ 0509` → `n:SQ509:…`). |
| r-key | `r:{DEP}-{ARR}:{YYYY-MM-DD}`, e.g. `r:DEL-BOM:2026-03-12`. IATA in capitals. |
| numbered | The leg has a flight number. "Unnumbered" means it has none. |

### 1.1 The "same flight" rule (shared by both apps and the backend)

Two legs A and B on the **same date** are the same flight when:

* both are numbered and their n-keys are equal, **or**
* at least one is unnumbered and both have the same departure and arrival airport (equal r-keys).

Two numbered legs with different numbers on the same route and date are **different** flights.

## 2. Scan window

* The scan reads event instances that **start** in `[now − 366 days, now + 366 days)`. Recurring events are expanded, as in v1.
* Finds are kept when `today − 365 ≤ date ≤ today + 365`.
* **Past** means `date < today`. **Upcoming** means `date ≥ today`. A flight later today is upcoming.
* The reader cap goes from 5,000 to **10,000** events (Android `MAX_EVENTS`, iOS `DeviceCalendar.maxEvents`). Past the cap, `truncated = true` and the screen shows `calendarimport_truncated`.
* Auto-pickup (section 6) reads only `[now − 1 day, now + 366 days)`.

## 3. From candidates to finds (pure logic, identical on both platforms)

### 3.1 Fields of a find

```
CalendarFind {
  id: String                 // candidate.sourceId
  kind: UPCOMING | PAST
  flight: String?            // "6E 2341" (parseFlightNumber(c.number)?.display), null when none
  carrier: String?           // "6E"
  number: String?            // "2341"
  from: CatalogAirport?
  to: CatalogAirport?
  date: LocalDate            // never null: finds without a date are dropped (3.2 step 2)
  dateInherited: Boolean     // true for a split leg that took the first leg's date (3.2 step 2)
  departTime: String?        // "06:00" from departLocal, as in v1
  issues: List<ReviewIssue>  // from the parser
  leg: Int?, legCount: Int?
  confidence: CONFIDENT | UNSURE | NEEDS_DETAILS
  state: NEW | TRACKED | IN_PASSPORT
  selected: Boolean          // initial value: state == NEW && confidence == CONFIDENT
  action: FindAction         // what tapping a NEEDS_DETAILS row does (3.5)
}
```

Android: `app.flytrack.feature.calendarimport.CalendarFind` in `CalendarFinds.kt`. iOS: `public struct CalendarFind` in `FlyTrackCore/CalendarFinds.swift`. Names of the enum cases may follow each platform's style (`.upcoming`, `.confident`, …).

### 3.2 Build steps: `buildCalendarFinds(candidates, trackedUpcoming, known, today) -> CalendarFinds(upcoming, past)`

1. Drop a candidate with no flight number **and** no airport at all (v1 rule).
2. **Date.** Use v1's `candidateDate`. When it is null and the candidate is a split leg with `leg > 1`, use the date of leg 1 of the same event (the candidate whose `sourceId` is the same prefix plus `:leg1`) and set `dateInherited = true`. When there is still no date, drop the candidate.
3. Drop it when the date is outside the window (section 2). Set `kind` from the date.
4. **Deduplicate inside the scan.** Use the "same flight" rule (1.1), in two passes, so a numbered row beats an unnumbered one:
   * Pass A: numbered candidates in sort order (3.6). Keep the first of each n-key.
   * Pass B: unnumbered candidates in sort order. Drop one when its r-key equals the r-key of **any** row already kept (numbered or not). An unnumbered candidate with only one airport is never dropped in this step.
5. **Confidence** (3.3) and **state** (3.4).
6. `selected = (state == NEW && confidence == CONFIDENT)`.
7. Sort (3.6).

### 3.3 Confidence

"Route ok" means `from != null && to != null && from.iata != to.iata`. "Clean" means the issues contain neither `CONFLICT` nor `SAME_AIRPORT`, and `dateInherited` is false.

| kind | CONFIDENT | UNSURE (selectable, not preselected) | NEEDS_DETAILS (not selectable) |
|---|---|---|---|
| UPCOMING | numbered and clean | numbered and not clean | unnumbered |
| PAST | route ok and clean (number optional) | route ok and not clean | route not ok |

`UNTIMED`, `MULTI_LEG` and `STATED_TIMES` do not lower confidence by themselves: the date is known and the search or the logbook needs nothing more.

### 3.4 State

* UPCOMING: `TRACKED` when a tracked flight in `trackedUpcoming` (the non-archived tracked flights, as v1) matches with v1's `matches` / `matchesCalendar` rule (same designator and date; or, unnumbered, same departure airport, date and, when known, arrival). Otherwise `NEW`.
* PAST: `IN_PASSPORT` when the find is the same flight (1.1) as anything in `known` from `my_logbook()` (section 4.4):
  * numbered find: its n-key is in `known.n`, **or** its r-key is in `known.r_unnumbered`;
  * unnumbered find (route ok): its r-key is in `known.r_any`.
  Otherwise `NEW`. When `my_logbook()` failed (offline), `known` is empty, every past find is `NEW`, and the server's dedupe protects the logbook.
* `TRACKED` and `IN_PASSPORT` rows are never selectable and show a check mark.

### 3.5 Actions of NEEDS_DETAILS (and PICK_ONE) rows

| Row | Tap opens |
|---|---|
| UPCOMING, unnumbered, `from` known | Add flight, "By route" tab, prefilled `from`, `to` (when different), date, source `calendar` (v1 `ByRoute`). |
| UPCOMING, unnumbered, no `from` | Nothing: the row says `calendarimport_row_no_action`. |
| UPCOMING row that ended as `PICK_ONE` or `NOT_FOUND` after bulk tracking | Add flight, flight-number tab, prefilled number and date, source `calendar` (v1 `ByNumber`). |
| PAST, route not ok, numbered | Add flight in **past mode** (P3 B6) prefilled with number and date. This is the user's own search of one flight, exactly like typing it by hand. It is never done in bulk. |
| PAST, route not ok, unnumbered | Nothing: `calendarimport_row_no_action`. |

Add flight needs a "past" prefill for the fourth row: Android `AddFlight(prefillPast = true)` route argument; iOS `AddFlightPrefill.past = true`. Both switch on the existing past toggle.

### 3.6 Sort order

* Upcoming: date ascending, then `departTime` ascending (missing = "99:99"), then `id`.
* Past: date **descending**, then `departTime` descending (missing = "00:00"), then `id`.
* Passes A and B of 3.2 step 4 read the candidates in the **upcoming** order (date ascending, time ascending, id), for both kinds, so both platforms keep the same row.

### 3.7 Worked examples (today = 2026-12-01, home zone Asia/Kolkata)

| # | Calendar events | Result |
|---|---|---|
| E1 | "6E 2341 DEL → BOM" 12 Dec 06:00 and "IndiGo 6E-2341 Delhi-Mumbai" 12 Dec 06:00 | One upcoming find (`n:6E2341:2026-12-12`). Kept: the one whose `id` sorts first. CONFIDENT, selected. |
| E2 | "Flight SQ 0509 SIN → DEL" 3 Mar 2026 | Past, `flight = "SQ 509"`, n-key `n:SQ509:2026-03-03`. CONFIDENT. |
| E3 | "6E 2341 DEL → BOM" 12 Dec and "Flight DEL → BOM" 12 Dec | One find, the numbered one. The unnumbered one is dropped in pass B (same r-key). |
| E4 | "Flight DEL → BOM" 12 Dec 06:00 and "Flight DEL → BOM" 12 Dec 18:00 | One find (same r-key). Upcoming unnumbered → NEEDS_DETAILS (route tab). |
| E5 | "6E 101 DEL → BOM" and "6E 205 DEL → BOM", both 5 Jun 2026 | Two past finds (different numbers). |
| E6 | "Flight to Kochi" 20 Dec, no number | Kept (it names an airport: `to = COK`). Upcoming, `from = null`, NEEDS_DETAILS, no action. |
| E7 | Event 10 Feb 2026 22:00 "BLR → DXB → LHR" with "EK 565 BLR-DXB" and "EK 1 DXB-LHR" | Two past finds. Leg 1: `EK 565`, own date 2026-02-10, CONFIDENT. Leg 2: `EK 1`, no own date → takes 2026-02-10, `dateInherited`, UNSURE. |
| E8 | "AI 101 DEL → JFK" 20 Nov 2026; the user already added AI 101 on 20 Nov as a past flight (B6) | `known.n` contains `n:AI101:2026-11-20` → IN_PASSPORT. |
| E9 | "Flight DEL → BOM" 2 Oct 2026 (unnumbered); the logbook has `6E 103 DEL→BOM` on 2 Oct | `known.r_any` contains `r:DEL-BOM:2026-10-02` → IN_PASSPORT. |
| E10 | "6E 103 DEL → BOM" 2 Oct 2026; the logbook has an **unnumbered** DEL→BOM leg on 2 Oct | `known.r_unnumbered` contains `r:DEL-BOM:2026-10-02` → IN_PASSPORT. |
| E11 | "6E 2341 DEL → BOM" on 5 Dec 2027 | Outside the window (more than 365 days ahead): dropped. |
| E12 | "Flight 6E 2341" all-day 12 Dec | Upcoming, `from` and `to` null, CONFIDENT (numbered, clean). Auto-pick decides by the search result alone (5.3). |

## 4. Backend: migration `20261202000038_calendar_logbook.sql`

Numbers 36 and 37 are taken on another branch; never use them. Never edit an old migration. Everything is `security definer set search_path = ''`, as in earlier migrations.

### 4.1 Table

```sql
create table public.logbook_legs (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references auth.users (id) on delete cascade,
  carrier_iata  text check (carrier_iata ~ '^[A-Z0-9]{2}$'),
  flight_number text check (flight_number ~ '^[1-9][0-9]{0,3}[A-Z]?$'),
  flight_date   date not null,
  dep_iata      char(3) not null,
  arr_iata      char(3) not null,
  dep_time      time,                                   -- local time at the departure airport, optional
  distance_km   integer not null check (distance_km >= 0),
  source        text not null default 'calendar' check (source in ('calendar')),
  created_at    timestamptz not null default now(),
  constraint logbook_legs_number_pair check ((carrier_iata is null) = (flight_number is null)),
  constraint logbook_legs_route check (dep_iata <> arr_iata)
);
create unique index logbook_legs_number_uq on public.logbook_legs (user_id, carrier_iata, flight_number, flight_date)
  where carrier_iata is not null;
create index logbook_legs_route_idx on public.logbook_legs (user_id, flight_date, dep_iata, arr_iata);
```

* No foreign key to `public.airports` (the airport import may rewrite that table). Airports are checked in the RPC.
* RLS on. One policy: `select` where `user_id = auth.uid()`. No insert, update or delete policies. Revoke `insert, update, delete` from `anon, authenticated`; grant `select` to `authenticated`. All writes go through the RPCs below.
* **No `flights` row is ever created** and no provider is called. Nothing here touches polling, `user_flights`, the tracking cap or the trial.

### 4.2 `add_logbook_legs(p_legs jsonb) returns jsonb`

Input: a JSON array of at most **200** legs.

```json
[
  {"carrier": "6E", "number": "2341", "dep": "DEL", "arr": "BOM", "date": "2026-03-12", "dep_time": "06:00"},
  {"carrier": null, "number": null, "dep": "BLR", "arr": "COK", "date": "2026-02-01", "dep_time": null}
]
```

* `carrier` and `number` are both strings or both null. The apps send them already normalised (`parseFlightNumber`); the server applies `upper(trim(..))` and then checks the regexes of 4.1.
* `dep`, `arr`: IATA codes (the server applies `upper(trim(..))`).
* `date`: `YYYY-MM-DD`, the local departure date.
* `dep_time`: `HH:MM` 24 h or null. A value that does not parse is stored as null; it never rejects a leg.

Whole-call errors (raised, nothing written):

| Condition | Message | SQLSTATE |
|---|---|---|
| no `auth.uid()` | `not_authenticated` | `28000` |
| `p_legs` is not a JSON array | `invalid_input` | `22023` |
| more than 200 elements | `batch_too_large` | `22023` |

An empty array returns `{"inserted":0,"skipped":0,"results":[],"distance_km":0}`.

Per-leg checks, in this order. The first that fails gives the leg's `reason`:

| # | Check | `reason` |
|---|---|---|
| 1 | element is a JSON object | `bad_leg` |
| 2 | `date` parses and `1950-01-01 ≤ date ≤ (now() at time zone 'Asia/Kolkata')::date` | `bad_date` |
| 3 | carrier/number both null, or both match the regexes after `upper(trim())` | `bad_number` |
| 4 | `dep` and `arr` exist in `public.airports` | `unknown_airport` |
| 5 | `dep <> arr` | `same_airport` |
| 6 | not the same flight (1.1) as one of the user's `user_flights` (any archive state; join `flights` on `carrier_iata`, `flight_number`, `flight_date`, `dep_iata`, `arr_iata`) | `tracked` |
| 7 | not the same flight (1.1) as one of the user's `logbook_legs`, and not the same flight as an earlier leg **inserted** by this call | `duplicate` |
| 8 | the user has fewer than **2,000** logbook legs | `logbook_full` |

A leg that passes is inserted with `distance_km = round(public.great_circle_km(dep.lat, dep.lon, arr.lat, arr.lon))`.

* Take `pg_advisory_xact_lock(hashtextextended('logbook:' || auth.uid()::text, 0))` first, so two parallel calls cannot both insert the same leg.
* The call is one transaction: all inserts happen or none (for example on a dropped connection).

Answer (`results` has one entry per input element, in the same order):

```json
{
  "inserted": 1,
  "skipped": 1,
  "results": [
    {"status": "inserted", "id": "8b6f…"},
    {"status": "skipped", "reason": "duplicate"}
  ],
  "distance_km": 1138
}
```

`distance_km` is the sum over the inserted legs.

### 4.3 `delete_logbook_leg(p_id uuid) returns boolean`

* `true` when the caller's leg was deleted.
* `false` when there is no such leg **or** it belongs to someone else (the same answer, so it cannot be used to probe).
* No `auth.uid()` → `not_authenticated` (28000).

### 4.4 `my_logbook() returns jsonb`

```json
{
  "legs": [
    {"id": "8b6f…", "carrier": "6E", "number": "2341", "flight": "6E 2341",
     "dep": "DEL", "arr": "BOM", "date": "2026-03-12", "dep_time": "06:00",
     "distance_km": 1138, "source": "calendar"},
    {"id": "1c2d…", "carrier": null, "number": null, "flight": null,
     "dep": "BLR", "arr": "COK", "date": "2026-02-01", "dep_time": null,
     "distance_km": 351, "source": "calendar"}
  ],
  "known": {
    "n": ["n:6E2341:2026-03-12", "n:AI101:2026-11-20"],
    "r_any": ["r:DEL-BOM:2026-03-12", "r:BLR-COK:2026-02-01", "r:DEL-JFK:2026-11-20"],
    "r_unnumbered": ["r:BLR-COK:2026-02-01"]
  }
}
```

* `legs`: all of the caller's legs, newest `date` first, then `created_at` desc, then `id`. At most 2,000.
* `known` is what the apps need to mark past finds `IN_PASSPORT` (3.4). It covers the caller's logbook legs **and** the caller's `user_flights` (any archive state) whose `flights.flight_date` is between IST today − 400 days and IST today:
  * `n`: the n-key of every numbered leg (all `user_flights` are numbered);
  * `r_any`: the r-key of every leg;
  * `r_unnumbered`: the r-key of every unnumbered logbook leg.
  Each array is distinct and sorted.
* No `auth.uid()` → `not_authenticated` (28000).

### 4.5 Passport counts logbook legs

Redefine `public.passport_core(uuid, int, boolean)` with `create or replace`. `my_passport` (a wrapper) does not change. Redefine `friend_passport` only to strip the new key (below).

* `base` becomes `tracked_rows union all logbook_rows`, with a new column `src` (`'tracked'` or `'calendar'`).
* `tracked_rows`: exactly today's query, unchanged.
* `logbook_rows`: the user's `logbook_legs` inside the same `v_from` / `v_to` bounds on `flight_date`, **minus** any leg that is the same flight (1.1) as a row in `tracked_rows`. Column values:
  * `id` = the leg id; `carrier`, `number` = the leg's (may be null); `flight_date`, `dep`, `arr`;
  * `airline_name` = null; `aircraft_model` = null;
  * `dep_country`, `arr_country` from `public.airports`;
  * `km` = `distance_km`;
  * `air_min` = `30 + km * 60 / 800` (an estimate: 800 km/h plus 30 min for climb and descent; DEL–BOM 1,138 km → 115 min);
  * `block_min` = `air_min + 20`;
  * `dep_delay` = null.
* `airlines` groups only rows with a non-null carrier.
* `longest`: a tracked row gives **exactly** today's object (`92_passport.sql` compares it whole). A logbook row gives:
  `{"flight_id": null, "logbook_id": "<uuid>", "carrier": "<carrier or empty string>", "number": "<number or empty string>", "dep": "DEL", "arr": "BOM", "distance_km": 1138}`.
  The tie-break stays `km desc, flight_date, id`.
* New top-level key `"sources": {"tracked": <rows from user_flights>, "calendar": <rows from logbook_legs>}`. `flights` = the sum.
* Everything else (`airports`, `countries`, `top_route`, `by_month`, `first_flight_date`, `co2_kg`, `delay`, scopes, `pro_limited`) is computed over the combined `base` with no other change. `delay` is unaffected because logbook rows have `dep_delay = null`.
* `friend_passport`: `longest` drops both `flight_id` and `logbook_id`. It does not add `sources`.
* Calendar legs follow the same free/Pro scope rules as tracked flights (free: the last 12 months; Pro: all time).

### 4.6 Grants

`add_logbook_legs(jsonb)`, `delete_logbook_leg(uuid)` and `my_logbook()`: revoke from `public, anon`, grant execute to `authenticated` (anonymous Supabase users are `authenticated`, as in the rest of the app). `passport_core` keeps its grants.

### 4.7 SQL tests: `supabase/tests/sql/99v1_calendar_logbook.sql`

Register the migration in `scripts/test-sql.sh` right after `20261127000035_tripit_csrf.sql`. Cover at least:

* anon cannot call any of the three RPCs; a caller without `sub` gets `not_authenticated`;
* RLS: user A cannot select user B's legs; direct `insert`, `update` and `delete` as `authenticated` fail;
* insert: numbered and unnumbered; `distance_km` equals the hand-worked haversine (DEL–BOM 1138); `dep_time` "06:00" is stored and "6pm" becomes null;
* each `reason`: `bad_leg`, `bad_date` (tomorrow IST, `1949-12-31`, `"12/03/2026"`), `bad_number` (`"6E"`/null, `"0123"`), `unknown_airport` (`"ZZZ"`), `same_airport`, `tracked` (a `user_flights` row for the same number and date; and an unnumbered leg against a tracked flight on the same route and date), `duplicate` (against the table; inside one batch; numbered against an unnumbered leg on the same route and date; unnumbered against a numbered leg), `logbook_full` (insert 2,000 rows directly as superuser, then try one);
* E5: two numbers on the same route and date are both inserted;
* `invalid_input` (an object), `batch_too_large` (201 elements), an empty array;
* `delete_logbook_leg`: own → true; someone else's → false and the row is still there; unknown id → false;
* `my_logbook`: order; the `known` arrays include tracked `user_flights` (archived too) and exclude flights older than 400 days;
* Passport: a user with tracked flights and logbook legs: `flights`, `distance_km`, `airports`, `countries`, `sources`, `airborne_minutes` (with the estimate), `by_month`; a logbook leg duplicated by a later tracked flight is counted once; `longest` from a logbook leg has `flight_id` null, `logbook_id` set and `""` carrier for an unnumbered leg; the free scope cuts logbook legs older than 12 months; `friend_passport` has neither `flight_id` nor `logbook_id` in `longest`;
* `92_passport.sql` and `99s3_social.sql` still pass unchanged (users without logbook legs get identical answers, plus `sources`).

### 4.8 Edge Functions

None change. No Deno test changes are expected. `deno test -A` must still pass.

## 5. Bulk add

### 5.1 The primary button

The results screen has one sticky primary button at the bottom. With U = selected upcoming finds and P = selected past finds:

| U | P | Label | Key |
|---|---|---|---|
| > 0 | 0 | "Track all (U)" | `calendarimport_track_all` |
| 0 | > 0 | "Add P past flights to Passport" | `calendarimport_add_past` (plural) |
| > 0 | > 0 | "Add all (U + P)" | `calendarimport_add_all` |
| 0 | 0 | "Choose flights to add" (disabled) | `calendarimport_nothing_selected` |

Each list header has a "Select all" / "Unselect all" text button (`calendarimport_select_all`, `calendarimport_select_none`) that toggles the selectable rows of that list only.

### 5.2 Order of a run

1. **Past first**, if P > 0: one `add_logbook_legs` call per 200 selected past finds, one after the other. Each find sends `{carrier, number, dep: from.iata, arr: to.iata, date, dep_time: departTime}` and nothing else. Map each `results[i]`:
   * `inserted` → row status `ADDED` ("Added to Passport");
   * `skipped` with `duplicate` or `tracked` → `IN_PASSPORT`;
   * `skipped` with anything else → `FAILED_PAST` ("Couldn't add: check the airports").
   * The call fails as a whole: offline → every row of that chunk `OFFLINE`; any other error → `FAILED_PAST`. Continue with the upcoming part.
2. **Upcoming** next, if U > 0: section 5.3.
3. **Finish** (section 5.5).

### 5.3 Upcoming resolver (sequential, one at a time)

* At most **20 upcoming per run** (`MAX_TRACK_PER_RUN = 20`): the 20 soonest selected rows. When more are selected, the rest stay selected and the screen shows `calendarimport_cap_note`; the button reads again with the new count after the run.
* Before starting, re-read the tracked flights and set rows that are now tracked to `TRACKED` (they are skipped).
* Strictly sequential: start the next search only after the previous search and track finished. No artificial delay. A "Stop" text button (`calendarimport_stop`) ends the run after the current row; rows not reached go back to their earlier state, still selected.
* For each row:
  1. Status `SEARCHING`. Call the existing `search(flight, date)` (`FlightRepository.search` on both platforms: `search-flight`, not past mode). This is the only provider-backed call.
  2. Map the search result:
     * `Found(legs)` → pick a leg (5.4). No leg picked → `PICK_ONE`. Empty list → `NOT_FOUND`.
     * `NotFound` → `NOT_FOUND`.
     * `RateLimited` → this row and every row after it become `LIMIT` ("Daily search limit reached. Try again tomorrow."). Stop.
     * `Offline` → this row and the rest become `OFFLINE`. Stop.
     * `ProviderError` or `BadInput` → `FAILED`. After **3 failures in a row**, the rest become `FAILED` and the run stops.
     * `NotConfigured` → every row not yet done becomes `FAILED`. Stop.
  3. With a picked leg: `track(leg.id, TrackExtras(source = CALENDAR))` (iOS `.calendar`). `Tracked` or `AlreadyTracked` → `TRACKED_NOW`. `TrackingLimitReached` → this row and the rest become `TRACKING_LIMIT`. Stop. `FlightNotFound` → `NOT_FOUND`. `Offline` → this row and the rest become `OFFLINE`. Stop. Anything else → `FAILED`.
* Progress: "Adding your flights…" with "%1$d of %2$d" (the rows done of the rows in this run) and a determinate progress bar. Each row shows its status live.
* After the run, `PICK_ONE` and `NOT_FOUND` rows open Add flight prefilled by number (3.5). `LIMIT`, `OFFLINE` and `FAILED` rows stay selected, so "Track all" retries them.

### 5.4 Auto-pick (`pickCalendarLeg(legs, find): Flight?`, pure)

1. `sameDay` = legs whose `flightDate == find.date`. When none, `sameDay = legs`.
2. One leg in `sameDay` → pick it.
3. `find.from` known: `byFrom` = legs whose `depIata == from.iata`. One → pick it. More than one and `find.to` known: `byRoute` = those whose `arrIata == to.iata`. One → pick it.
4. Otherwise → null (`PICK_ONE`).

Examples: 6E 2341 returns DEL→BOM only → pick. AI 101 returns DEL→FRA and FRA→JFK and the calendar says DEL → pick DEL→FRA. The calendar has no airport (E12) and the search returns two legs → `PICK_ONE`.

### 5.5 Finish state

Shown when the run ends (also after a Stop). Content:

* Title `calendarimport_done_title` ("You're all set!") when anything was tracked or added; otherwise `calendarimport_done_nothing_title` ("Nothing new to add").
* Lines, each only when its count is > 0: `calendarimport_done_tracked` (TRACKED_NOW count), `calendarimport_done_added` (ADDED count), `calendarimport_done_pick` (PICK_ONE + NOT_FOUND count), `calendarimport_done_retry` (LIMIT + OFFLINE + FAILED + TRACKING_LIMIT + FAILED_PAST count).
* Passport teaser: one `my_passport(null)` call after the run. It shows caption `calendarimport_done_passport_caption` and "47 flights · 82,000 km · 19 airports" built from `calendarimport_stat_flights`, `calendarimport_stat_km`, `calendarimport_stat_airports` joined by " · ". Use `flights`, `distance_km` and the length of `airports`. Numbers use the locale's grouping. When the call fails, hide the teaser and nothing else changes.
* Buttons: primary "See my Passport" (opens Passport), secondary "Done" (back to Flights). When the pick or retry line is shown, add a text button "Review the rest" that returns to the results list.
* **Celebration:** a success haptic once (Android `HapticFeedbackConstants.CONFIRM` on API 30+, nothing below; iOS `.sensoryFeedback(.success)`), a check-mark scale-in (300 ms) and the three teaser numbers counting up (600 ms). **No animation** when Android's `Settings.Global.ANIMATOR_DURATION_SCALE` is 0 or iOS Reduce Motion is on: show the final numbers at once. The haptic still plays (it is not motion).

## 6. Auto-pickup

### 6.1 Store (local, per device, never synced)

Android: a new DataStore file `calendar_import` (`CalendarImportStore`, not the shared `SettingsStore`). iOS: protocol `CalendarPickupStoring` in FlyTrackCore, an in-memory version for tests, and a `UserDefaults` version in the app (keys prefixed `calendarImport.`).

| Field | Type | Default |
|---|---|---|
| `autoPickup` | Boolean | `true` |
| `lastAutoScanAt` | epoch seconds? | null |
| `lastScanAt` | epoch seconds? (any scan, full or auto; shown in Settings) | null |
| `promoDone` | Boolean | `false` |
| `seen` | list of `{id, key, date}` | empty |
| `dismissed` | list of `{id, key, date}` | empty |
| `pending` | list of `PendingFind {id, key, flight, carrier, number, fromIata, toIata, date, departTime}` | empty |

`key` is the find's n-key (always present: pending finds are numbered). Prune at every write: drop entries whose `date < today − 2`. Keep at most 2,000 `seen` and 2,000 `dismissed` (drop the oldest by date) and 20 `pending` (keep the soonest 20 by date, dropping the furthest away). The store holds parsed fields only, never event text.

On sign-out or a switch of user: clear the whole store (as Gmail's wipe does). `autoPickup` goes back to `true` and `promoDone` to `false`.

### 6.2 When it runs (`calendarAutoScanDue`, pure)

```
due = autoPickup
   && permissionGranted          // Android READ_CALENDAR granted; iOS authorization == .fullAccess
   && (lastAutoScanAt == null || now < lastAutoScanAt || now - lastAutoScanAt >= 12 h)
```

* Called at app start and each time the app comes to the foreground: Android `MainActivity.onStart` → `CalendarAutoPickup.onForeground()` in the application scope (like `GmailAppOpenCheck`); iOS `scenePhase == .active` in `FlyTrackApp` → `CalendarAutoPickup.appOpened(shell:)`.
* Only one run at a time. Set `lastAutoScanAt = now` **before** reading. Any error is swallowed and logged by class name only.
* It never asks for the permission and never shows UI except the banner.

### 6.3 What counts as new

1. Read `[now − 1 day, now + 366 days)`, parse, `buildCalendarFinds` with the tracked flights and an empty `known`. Keep only **UPCOMING, CONFIDENT, state NEW** finds (numbered by definition).
2. A find is **new** when its `id` is not in `seen` or `dismissed`, **and** its `key` is not in `seen` or `dismissed`. The key check means an event whose time was edited (so its `id` changed) is not new again.
   * **Re-fetch** (a manual scan, Android `scanNow`) ignores `seen`: a flight listed before but never added is offered again.
   * Both kinds of scan also skip what is already in `pending` and every flight the user already added, archived ones included (same flight number and date).
3. Append the new finds to `pending` and add them to `seen` (once per `id` and `key`). Set `lastScanAt`. The Re-fetch line counts every flight now waiting on the banner (6.4), earlier finds included: "Calendar: 1 to review".
4. Also add to `seen` every find the full results screen shows (any kind, any state) when it shows them. A full scan also removes from `pending` every entry whose key it lists.

**iOS since 2026-12-14** (Android keeps the rules above):

* A scan also runs on a cold start, after the flights refresh; the 12-hour rule still applies.
* Re-fetch (a manual scan) ignores `seen`: a flight listed before but never added is offered again. Both kinds of scan skip what is in `dismissed`, already in `pending`, or already added, archived flights included.
* `lastScanAt` does not move when no calendar could be read.
* With Google Calendar connected, both scans read the iPhone's calendars and the Google account through `CombinedCalendar`. See `docs/superpowers/specs/2026-12-14-google-calendar-import-design.md`. The store then also holds `googleEmail` and `googleNeedsReconnect`.

### 6.4 Banner on the Flights screen

* Visible entries = `pending` filtered to `date ≥ today` and not tracked now (the v1 tracked rule). Hidden when there are none.
* Placed where the Gmail card sits (above the list, and above the empty state), under the Gmail card when both show.
* One entry: "New flight found: 6E 2341 on 12 Dec" (`calendarimport_banner_one`, the date in the app's short day-month format) with **Track** and **Dismiss**.
  * Track runs the resolver of 5.3 for that single row inline (a small spinner on the button). `TRACKED_NOW` → remove from `pending`, show snackbar/toast `calendarimport_banner_tracked`. `PICK_ONE` / `NOT_FOUND` → open Add flight prefilled by number (3.5) and remove it from `pending`. `LIMIT` / `OFFLINE` / `FAILED` / `TRACKING_LIMIT` → keep it and show the matching status text as a snackbar.
  * Dismiss → add `{id, key, date}` to `dismissed`, remove from `pending`. A dismissed find never shows again (rule 6.3.2).
* Two or more: "3 new flights found in your calendar" (`calendarimport_banner_many`) with **Review** (opens the results screen, which scans) and **Dismiss** (dismisses all visible entries).

## 7. Screens, step by step

### 7.1 Entry points

1. **Flights empty state.** Under the existing text, add a primary-style button "Find my flights" (`calendarimport_cta_find`, calendar icon) with the hint `calendarimport_empty_hint` above it. The existing Add flight, Import ticket and Scan boarding pass buttons stay.
2. **First-launch card** on the Flights screen (there is no onboarding flow, so this card is the onboarding). Shown when `promoDone == false`, the calendar permission is **not** granted and the list is **not** empty (the empty state already has its button). Title `calendarimport_promo_title`, body `calendarimport_promo_body`, buttons "Find my flights" and "Not now" (`calendarimport_promo_dismiss`). Either button sets `promoDone = true`. The card is placed like the Gmail card.
3. **Add flight.** No calendar button since the Add flight redesign (Dec 2026): calendar import is reached from Re-fetch on My flights, Settings and the My flights cards.
4. **Settings** (7.6).

Every entry opens the calendar import screen. When the permission is already granted, it starts scanning at once. Otherwise it shows the explainer (7.2).

### 7.2 Explainer (state `Intro`)

* Title `calendarimport_explainer_title` ("Find your flights").
* Body `calendarimport_intro` (new text: one year back and one year ahead).
* Privacy line `calendarimport_privacy`, which must start with "Your calendar stays on your phone."
* Primary button "Find my flights". Tapping it shows the OS permission prompt (Android `RequestPermission(READ_CALENDAR)`, iOS `requestFullAccessToEvents`) and scans when granted.
* Denied: the existing denied states (Android: "Allow calendar access" or "Open app settings"; iOS: "Open Settings").
* iOS `NSCalendarsFullAccessUsageDescription` (Info.plist, `en.lproj` and `hi.lproj/InfoPlist.strings`) changes to the text in section 8.7.

### 7.3 Scanning

The existing loading state with `calendarimport_scanning`. Then, in parallel: tracked flights from the local store and `my_logbook()` for `known`. When `my_logbook()` fails, continue with an empty `known`.

### 7.4 Results

* Summary line at the top:
  * both lists non-empty: `calendarimport_summary_both` with `%1$s` = `calendarimport_summary_upcoming` (plural) and `%2$s` = `calendarimport_summary_past` (plural);
  * only upcoming: `calendarimport_summary_only_upcoming` (plural);
  * only past: `calendarimport_summary_only_past` (plural);
  * both empty: the existing empty state, with the new text of `calendarimport_empty_message`.
* `calendarimport_truncated` under the summary when truncated.
* Section "Upcoming" (`calendarimport_section_upcoming`), then "Past · for your Passport" (`calendarimport_section_past`). Each header has Select all / Unselect all.
* A row: checkbox (Android `Checkbox`, iOS a checkmark-circle toggle, both at least 48 dp / 44 pt, labelled for TalkBack/VoiceOver with the row title); title (v1 `calendarimport_title_*` formats, or the flight number); details line (date · departs time · flight number, as v1); "Leg n of m" when split; one issue line (v1 `issueText`).
  * `TRACKED`: no checkbox, check icon + `calendarimport_tracked`.
  * `IN_PASSPORT`: no checkbox, check icon + `calendarimport_row_in_passport`.
  * `UNSURE`: checkbox off, plus `calendarimport_row_unsure`.
  * `NEEDS_DETAILS` with an action: no checkbox, `calendarimport_row_needs_details`, the whole row is tappable (3.5). Without an action: `calendarimport_row_no_action`, not tappable.
* Sticky bottom button (5.1), with `calendarimport_cap_note` above it when more than 20 upcoming are selected.
* "Scan again" stays as a text button at the end of the list.
* Coming back from Add flight re-checks tracked flights (v1 `refreshTracked`).

### 7.5 Bulk run and finish

As in 5.2 to 5.5. The rows stay on screen with their live status; the bottom area shows progress and Stop. At the end the finish state replaces the list. "Review the rest" goes back to the list with the statuses kept.

### 7.6 Settings: "Calendar import" section

* Header `calendarimport_settings_title`.
* Switch `calendarimport_settings_auto` with hint `calendarimport_settings_auto_hint` (bound to `autoPickup`).
* Status line: `calendarimport_settings_last` ("Last checked %1$s", relative day and time) or `calendarimport_settings_never`. When the permission is not granted: `calendarimport_denied_title` plus a button `calendarimport_try_again` (asks for the permission; when Android will not ask again, or on iOS after a refusal, it opens the system settings).
* Button "Scan again" (`calendarimport_scan_again`): opens the calendar import screen and scans.
* Android: a new `CalendarImportSettingsSection()` in `SettingsRoute.kt` right after `CalendarSettingsSection()`. iOS: a new section in `SettingsScreen` after `CalendarSettingsSection`. Remove the old "Find flights in my calendar" button from iOS `P3SettingsSection`.

### 7.7 Passport: "Added from your calendar"

* `my_logbook()` is loaded with `my_passport` on the Passport screen. When `legs` is non-empty, show a section `calendarimport_passport_section` at the end of the screen: the first 20 legs, then "Show all (N)" (`calendarimport_passport_show_all`) that expands the list.
* A row: "6E 2341 · DEL → BOM" (just "DEL → BOM" when unnumbered), the date, `distance_km` km, and a small "From calendar" chip (`calendarimport_from_calendar_label`).
* Long-press / swipe / overflow menu: "Remove from Passport" (`calendarimport_passport_remove`), confirm dialog `calendarimport_passport_remove_confirm` with "Remove" (`calendarimport_passport_remove_action`) and Cancel. On success: `delete_logbook_leg`, snackbar `calendarimport_passport_removed`, reload both `my_passport` and `my_logbook`. A failure shows `calendarimport_passport_remove_failed`.
* Section footer `calendarimport_passport_note`.
* `my_passport` parsing on both apps: read the optional `sources` object (default `tracked = flights`, `calendar = 0`) and accept `longest` with an empty `carrier` / `number` (iOS today drops it because `text()` rejects empty strings; keep the object and show only the route). A longest flight with `flight_id == null` is not tappable.
* Friend compare needs no change.

## 8. Strings

Android keys go in `res/values/strings_calendarimport.xml` and `res/values-hi/strings_calendarimport.xml`. `scripts/check-android-translations.py` must pass. iOS keys are the English source strings in `ios/FlyTrack/Localizable.xcstrings`, each with a `hi` translation (`state: translated`). Plurals use Android `<plurals>` (one/other) and an xcstrings plural variation (`one`/`other`) for both `en` and `hi`. In iOS keys `%lld` is an integer and `%@` a string. Hindi translations with two placeholders use positional forms (`%1$@`, `%2$lld`) where the order changes.

### 8.1 Removed (both apps)

| Android | iOS key |
|---|---|
| `calendarimport_pro_only` | – |
| `calendarimport_teaser_title` | – |
| `calendarimport_teaser_body` | "Calendar import is part of HeyGate Pro. It looks through the next year of your calendar for flights and lists them so you can add each with one tap." |
| `calendarimport_results_hint` | – |
| `calendarimport_found` (plural) | – |
| `calendarimport_action_add` | "Add" (only when nothing else uses it; check with a search) |
| – | "HeyGate reads the next 365 days of your calendar on this iPhone and suggests the flights it finds. Nothing is uploaded and nothing in your calendar is changed." |
| – | "No flights found in your calendar." (replaced by the empty state below) |

Delete the Hindi entries with them. On iOS, delete each xcstrings entry once no code uses it.

### 8.2 Changed text (same Android key)

| Android key | iOS key (new English) | English | Hindi |
|---|---|---|---|
| `calendarimport_intro` | "We look through your phone's calendar, one year back and one year ahead, and list the flights we find. You choose what to add." | same | "हम आपके फ़ोन के कैलेंडर में एक साल पीछे और एक साल आगे तक देखते हैं और जो फ़्लाइट्स मिलती हैं, उनकी लिस्ट दिखाते हैं। क्या जोड़ना है, यह आप चुनते हैं।" |
| `calendarimport_privacy` | "Your calendar stays on your phone. Only the flight number, airports, date and time of the flights you add are sent to HeyGate." | same | "आपका कैलेंडर आपके फ़ोन पर ही रहता है। जो फ़्लाइट्स आप जोड़ते हैं, सिर्फ़ उनका फ़्लाइट नंबर, एयरपोर्ट, तारीख और समय HeyGate को भेजा जाता है।" |
| `calendarimport_truncated` | "Your calendar is very full, so only the first 10,000 events were read." | same | "आपका कैलेंडर बहुत भरा हुआ है, इसलिए सिर्फ़ पहले 10,000 इवेंट पढ़े गए।" |
| `calendarimport_empty_message` (plural, `%1$d` events) | "We read %lld events from the last and next 12 months and none looked like a flight." (plural) | one: "We read %1$d event from the last and next 12 months and it didn't look like a flight." / other: "We read %1$d events from the last and next 12 months and none looked like a flight." | one: "हमने पिछले और अगले 12 महीनों का %1$d इवेंट पढ़ा, लेकिन वह फ़्लाइट जैसा नहीं लगा।" / other: "हमने पिछले और अगले 12 महीनों के %1$d इवेंट पढ़े, लेकिन उनमें से कोई भी फ़्लाइट जैसा नहीं लगा।" |

iOS: the existing "Scan my calendar", "Looking for flights…", "Scan again", "Leg %lld of %lld", "Already tracked", "Find this flight", "Add details", the issue texts and the permission texts stay as they are.

### 8.3 New: entry points and explainer

| Android key | iOS key | English | Hindi |
|---|---|---|---|
| `calendarimport_cta_find` | "Find my flights" | Find my flights | मेरी फ़्लाइट्स ढूँढें |
| `calendarimport_empty_hint` | "Already booked? We can find it in your calendar." | Already booked? We can find it in your calendar. | पहले से बुक है? हम उसे आपके कैलेंडर में ढूँढ सकते हैं। |
| `calendarimport_promo_title` | "Find your flights in your calendar" | Find your flights in your calendar | अपने कैलेंडर में अपनी फ़्लाइट्स ढूँढें |
| `calendarimport_promo_body` | "One tap and we list the flights in your calendar, past and upcoming. Your calendar stays on your phone." | One tap and we list the flights in your calendar, past and upcoming. Your calendar stays on your phone. | एक टैप में हम आपके कैलेंडर की फ़्लाइट्स दिखा देंगे, पुरानी भी और आने वाली भी। आपका कैलेंडर आपके फ़ोन पर ही रहता है। |
| `calendarimport_promo_dismiss` | "Not now" | Not now | अभी नहीं |
| `calendarimport_explainer_title` | "Find your flights" | Find your flights | अपनी फ़्लाइट्स ढूँढें |

### 8.4 New: results

| Android key | iOS key | English | Hindi |
|---|---|---|---|
| `calendarimport_summary_upcoming` (plural, `%1$d`) | "%lld upcoming flights" (plural) | one: %1$d upcoming flight / other: %1$d upcoming flights | one: %1$d आने वाली फ़्लाइट / other: %1$d आने वाली फ़्लाइट्स |
| `calendarimport_summary_past` (plural, `%1$d`) | "%lld past flights" (plural) | one: %1$d past flight / other: %1$d past flights | one: %1$d पुरानी फ़्लाइट / other: %1$d पुरानी फ़्लाइट्स |
| `calendarimport_summary_both` (`%1$s`, `%2$s`) | "We found %@ and %@" | We found %1$s and %2$s | आपके कैलेंडर में %1$s और %2$s मिलीं |
| `calendarimport_summary_only_upcoming` (plural) | "We found %lld upcoming flights" (plural) | one: We found %1$d upcoming flight / other: We found %1$d upcoming flights | one: आपके कैलेंडर में %1$d आने वाली फ़्लाइट मिली / other: आपके कैलेंडर में %1$d आने वाली फ़्लाइट्स मिलीं |
| `calendarimport_summary_only_past` (plural) | "We found %lld past flights" (plural) | one: We found %1$d past flight / other: We found %1$d past flights | one: आपके कैलेंडर में %1$d पुरानी फ़्लाइट मिली / other: आपके कैलेंडर में %1$d पुरानी फ़्लाइट्स मिलीं |
| `calendarimport_section_upcoming` | "Upcoming" (already exists on iOS; reuse) | Upcoming | आने वाली |
| `calendarimport_section_past` | "Past · for your Passport" | Past · for your Passport | पुरानी · आपके पासपोर्ट के लिए |
| `calendarimport_select_all` | "Select all" | Select all | सभी चुनें |
| `calendarimport_select_none` | "Unselect all" | Unselect all | सभी का चयन हटाएँ |
| `calendarimport_row_in_passport` | "In your Passport" | In your Passport | आपके पासपोर्ट में है |
| `calendarimport_row_unsure` | "Check the details before adding" | Check the details before adding | जोड़ने से पहले जानकारी जाँच लें |
| `calendarimport_row_needs_details` | "Needs details · tap to add" | Needs details · tap to add | जानकारी अधूरी है · जोड़ने के लिए टैप करें |
| `calendarimport_row_no_action` | "Not enough details to add" | Not enough details to add | जोड़ने के लिए पूरी जानकारी नहीं है |
| `calendarimport_track_all` (`%1$d`) | "Track all (%lld)" | Track all (%1$d) | सभी ट्रैक करें (%1$d) |
| `calendarimport_add_past` (plural, `%1$d`) | "Add %lld past flights to Passport" (plural) | one: Add %1$d past flight to Passport / other: Add %1$d past flights to Passport | one: %1$d पुरानी फ़्लाइट पासपोर्ट में जोड़ें / other: %1$d पुरानी फ़्लाइट्स पासपोर्ट में जोड़ें |
| `calendarimport_add_all` (`%1$d`) | "Add all (%lld)" | Add all (%1$d) | सभी जोड़ें (%1$d) |
| `calendarimport_nothing_selected` | "Choose flights to add" | Choose flights to add | जोड़ने के लिए फ़्लाइट्स चुनें |
| `calendarimport_cap_note` (`%1$d` = 20) | "We track up to %lld flights at a time. Tap again for the rest." | We track up to %1$d flights at a time. Tap again for the rest. | हम एक बार में %1$d फ़्लाइट्स तक ट्रैक करते हैं। बाकी के लिए फिर से टैप करें। |

### 8.5 New: progress, row status and finish

| Android key | iOS key | English | Hindi |
|---|---|---|---|
| `calendarimport_progress_title` | "Adding your flights…" | Adding your flights… | आपकी फ़्लाइट्स जोड़ी जा रही हैं… |
| `calendarimport_progress_count` (`%1$d`, `%2$d`) | "%lld of %lld" | %1$d of %2$d | %2$d में से %1$d |
| `calendarimport_progress_passport` | "Adding past flights to your Passport…" | Adding past flights to your Passport… | पुरानी फ़्लाइट्स आपके पासपोर्ट में जोड़ी जा रही हैं… |
| `calendarimport_stop` | "Stop" | Stop | रोकें |
| `calendarimport_status_searching` | "Looking it up…" | Looking it up… | खोज रहे हैं… |
| `calendarimport_status_tracked` | "Now tracking" | Now tracking | अब ट्रैक हो रही है |
| `calendarimport_status_added` | "Added to Passport" | Added to Passport | पासपोर्ट में जुड़ गई |
| `calendarimport_status_pick` | "Pick one · tap to choose" | Pick one · tap to choose | एक चुनें · चुनने के लिए टैप करें |
| `calendarimport_status_not_found` | "Not found for this date · tap to check" | Not found for this date · tap to check | इस तारीख पर नहीं मिली · जाँचने के लिए टैप करें |
| `calendarimport_status_limit` | "Daily search limit reached. Try again tomorrow." | Daily search limit reached. Try again tomorrow. | आज की खोज सीमा पूरी हो गई। कल फिर कोशिश करें। |
| `calendarimport_status_offline` | "You're offline. Try again." | You're offline. Try again. | आप ऑफ़लाइन हैं। फिर कोशिश करें। |
| `calendarimport_status_failed` | "Couldn't check this one. Try again." | Couldn't check this one. Try again. | यह फ़्लाइट जाँच नहीं पाए। फिर कोशिश करें। |
| `calendarimport_status_tracking_limit` | "You're tracking the most flights allowed. Archive some first." | You're tracking the most flights allowed. Archive some first. | आप ज़्यादा से ज़्यादा फ़्लाइट्स ट्रैक कर रहे हैं। पहले कुछ आर्काइव करें। |
| `calendarimport_status_failed_past` | "Couldn't add: check the airports" | Couldn't add: check the airports | नहीं जुड़ पाई: एयरपोर्ट जाँचें |
| `calendarimport_done_title` | "You're all set!" | You're all set! | सब तैयार है! |
| `calendarimport_done_nothing_title` | "Nothing new to add" | Nothing new to add | जोड़ने के लिए कुछ नया नहीं है |
| `calendarimport_done_tracked` (plural) | "Tracking %lld new flights" (plural) | one: Tracking %1$d new flight / other: Tracking %1$d new flights | one: %1$d नई फ़्लाइट ट्रैक हो रही है / other: %1$d नई फ़्लाइट्स ट्रैक हो रही हैं |
| `calendarimport_done_added` (plural) | "%lld flights added to your Passport" (plural) | one: %1$d flight added to your Passport / other: %1$d flights added to your Passport | one: %1$d फ़्लाइट आपके पासपोर्ट में जुड़ी / other: %1$d फ़्लाइट्स आपके पासपोर्ट में जुड़ीं |
| `calendarimport_done_pick` (plural) | "%lld flights need a quick pick" (plural) | one: %1$d flight needs a quick pick / other: %1$d flights need a quick pick | one: %1$d फ़्लाइट के लिए सही विकल्प चुनें / other: %1$d फ़्लाइट्स के लिए सही विकल्प चुनें |
| `calendarimport_done_retry` (plural) | "%lld flights couldn't be added yet" (plural) | one: %1$d flight couldn't be added yet / other: %1$d flights couldn't be added yet | one: %1$d फ़्लाइट अभी नहीं जुड़ पाई / other: %1$d फ़्लाइट्स अभी नहीं जुड़ पाईं |
| `calendarimport_done_passport_caption` | "Your Passport" | Your Passport | आपका पासपोर्ट |
| `calendarimport_stat_flights` (plural, `%1$s` formatted number) | "%lld flights" (plural; pass the Int, the system groups digits) | one: %1$s flight / other: %1$s flights | one: %1$s फ़्लाइट / other: %1$s फ़्लाइट्स |
| `calendarimport_stat_km` (`%1$s` formatted number) | "%lld km" | %1$s km | %1$s कि.मी. |
| `calendarimport_stat_airports` (plural, `%1$s`) | "%lld airports" (plural) | one: %1$s airport / other: %1$s airports | one: %1$s एयरपोर्ट / other: %1$s एयरपोर्ट |
| `calendarimport_done_open_passport` | "See my Passport" | See my Passport | मेरा पासपोर्ट देखें |
| `calendarimport_done_close` | "Done" (already exists on iOS; reuse) | Done | हो गया |
| `calendarimport_done_review` | "Review the rest" | Review the rest | बाकी देखें |

Android plurals whose argument is a formatted string (`calendarimport_stat_flights`, `calendarimport_stat_airports`) are called as `pluralStringResource(id, count, formattedCount)`.

### 8.6 New: banner, Settings and Passport

| Android key | iOS key | English | Hindi |
|---|---|---|---|
| `calendarimport_banner_one` (`%1$s` flight, `%2$s` day) | "New flight found: %@ on %@" | New flight found: %1$s on %2$s | नई फ़्लाइट मिली: %2$s को %1$s |
| `calendarimport_banner_many` (plural) | "%lld new flights found in your calendar" (plural) | one: %1$d new flight found in your calendar / other: %1$d new flights found in your calendar | one: आपके कैलेंडर में %1$d नई फ़्लाइट मिली / other: आपके कैलेंडर में %1$d नई फ़्लाइट्स मिलीं |
| `calendarimport_banner_track` | "Track" | Track | ट्रैक करें |
| `calendarimport_banner_review` | "Review" | Review | देखें |
| `calendarimport_banner_dismiss` | "Dismiss" | Dismiss | हटाएँ |
| `calendarimport_banner_tracked` (`%1$s`) | "Now tracking %@" | Now tracking %1$s | अब %1$s ट्रैक हो रही है |
| `calendarimport_settings_title` | "Calendar import" | Calendar import | कैलेंडर से इंपोर्ट |
| `calendarimport_settings_auto` | "Check my calendar for new flights" | Check my calendar for new flights | नई फ़्लाइट्स के लिए मेरा कैलेंडर देखें |
| `calendarimport_settings_auto_hint` | "About twice a day, on this phone only. New flights show up on your Flights screen." | About twice a day, on this phone only. New flights show up on your Flights screen. | दिन में लगभग दो बार, सिर्फ़ इसी फ़ोन पर। नई फ़्लाइट्स आपकी फ़्लाइट्स स्क्रीन पर दिखेंगी। |
| `calendarimport_settings_last` (`%1$s` relative day and time) | "Last checked %@" | Last checked %1$s | आख़िरी बार %1$s देखा गया |
| `calendarimport_settings_never` | "Not checked yet" | Not checked yet | अभी तक नहीं देखा गया |
| `calendarimport_passport_section` | "Added from your calendar" | Added from your calendar | आपके कैलेंडर से जोड़ी गईं |
| `calendarimport_from_calendar_label` | "From calendar" | From calendar | कैलेंडर से |
| `calendarimport_passport_show_all` (`%1$d`) | "Show all (%lld)" | Show all (%1$d) | सभी दिखाएँ (%1$d) |
| `calendarimport_passport_remove` | "Remove from Passport" | Remove from Passport | पासपोर्ट से हटाएँ |
| `calendarimport_passport_remove_confirm` | "Remove this flight from your Passport?" | Remove this flight from your Passport? | यह फ़्लाइट पासपोर्ट से हटाएँ? |
| `calendarimport_passport_remove_action` | "Remove" | Remove | हटाएँ |
| `calendarimport_passport_removed` | "Removed from your Passport" | Removed from your Passport | पासपोर्ट से हटा दी गई |
| `calendarimport_passport_remove_failed` | "Couldn't remove it. Try again." | Couldn't remove it. Try again. | हटा नहीं पाए। फिर कोशिश करें। |
| `calendarimport_passport_note` | "Distances are worked out from the airports. Times and delays are not known for these flights." | Distances are worked out from the airports. Times and delays are not known for these flights. | दूरी एयरपोर्ट के हिसाब से निकाली गई है। इन फ़्लाइट्स का समय और देरी पता नहीं है। |
| `calendarimport_add_failed` | "Couldn't add to your Passport. Check your connection and try again." | Couldn't add to your Passport. Check your connection and try again. | पासपोर्ट में नहीं जोड़ पाए। अपना इंटरनेट जाँचें और फिर कोशिश करें। |

### 8.7 iOS permission text (Info.plist, `en.lproj/InfoPlist.strings`, `hi.lproj/InfoPlist.strings`)

* English: "HeyGate looks through your calendar for flights so you can add them in a tap. Your calendar stays on your phone and is never changed."
* Hindi: "HeyGate आपके कैलेंडर में फ़्लाइट्स ढूँढता है, ताकि आप उन्हें एक टैप में जोड़ सकें। आपका कैलेंडर आपके फ़ोन पर ही रहता है और उसमें कुछ नहीं बदला जाता।"

Android's manifest comment changes from "(Pro)" to "(free)". There is no Android permission text to change.

## 9. Pro gate removal and the tests it touches

Remove:

* Android `CalendarImportRoute` / `CalendarImportScreen`: the `isPro` parameter, the `LocalProState` / `LocalUpsellsHidden` / `ProFeatureTeaser` branch and their imports.
* iOS `CalendarImportScreen`: `isPro`, `proSection`, the `guard isPro` in `.task`. The doc comment on `CalendarImportModel` ("Free users see the Pro upsell") changes to "free for everyone".
* `docs/P3_CONTRACTS.md` A3 title "(Pro)" → "(free, see CALENDAR_IMPORT_V2_CONTRACTS.md)". `docs/FLIGHTY_PARITY.md` calendar row → "Done (free; past flights go to Passport without a provider call)".

No existing test asserts the Pro gate itself (no Android UI test renders `CalendarImportScreen`; the iOS model never gated). These existing tests **must change** because of the new rules:

| Test | Why it changes | New expectation |
|---|---|---|
| Android `CalendarSuggestionsTest` "past events, duplicates and empty reminders are dropped, the rest sorted" | Past finds are kept now | Past ones land in `past`, dupes and empty reminders still dropped; ported to `buildCalendarFinds`. |
| Android `CalendarSuggestionsTest` "no date means it needs details" | Finds without a date are dropped (3.2 step 2) | The dateless candidate gives no find. |
| Android `CalendarSuggestionsTest` other cases | `buildSuggestions` → `buildCalendarFinds` | Same facts, new types (number → CONFIDENT; route → NEEDS_DETAILS with the route action). |
| iOS `CalendarSuggestionTests.testPastDuplicatesAndTrackedFlights` | Past kept | `device:old` is in `past`; `a` / `a2` dedupe unchanged. |
| iOS `CalendarSuggestionTests.testNumberRouteAndDetailsActions` | Dateless `c` dropped; `byRoute` becomes NEEDS_DETAILS | Two finds; `c` gone. |
| iOS `CalendarImportModelTests.testTapAsksThenScansTheNextYear` | Window now 732 days | `range.1 - range.0 == 732 * 86_400` (from `now − 366 d` to `now + 366 d`); the test name changes to "…TwoYears". |
| iOS `CalendarImportModelTests` results pattern matches | `results(suggestions:eventsRead:truncated:)` gains the two lists | Update the pattern to the new state shape. |
| SQL `92_passport.sql`, `99s3_social.sql` | Must keep passing unchanged | No edit expected; if one fails, fix the migration, not the test. |

Parser fixture tests (`CalendarFlightParserTest`, `CalendarParserFixtureTests`) do not change: the parser is not touched.

## 10. Tests each builder adds

* **Backend:** section 4.7.
* **Android (JVM / Robolectric):** `CalendarFindsTest` (every row of 3.7 with the same events, confidence table, state from `known`, sort orders); `CalendarBulkTest` (pick rules 5.4 with its three examples; resolver with a fake repository: cap 20, sequential order, stop on rate limit / offline / tracking limit, 3 provider errors in a row, `AlreadyTracked` counts as tracked, Stop); `CalendarLogbookTest` (request JSON has only the allowed fields; result mapping; 200-chunking; `my_logbook` parsing incl. nulls); `CalendarAutoPickupTest` (due rule incl. a clock set back, new-ness by id and by key, dismissed never returns, prune and caps, wipe on sign-out); `PassportTest` additions (`sources`, empty-carrier longest); a Robolectric test that `CalendarImportScreen` renders the results with no Pro state provided.
* **iOS (XCTest in FlyTrackCore):** the same cases as Android, on `buildCalendarFinds`, `pickCalendarLeg`, the bulk runner model, `LogbookRepository` JSON mapping, `calendarAutoScanDue` / `newCalendarFinds` with the in-memory store, and `parsePassport` additions. Keep Swift 6 strict concurrency (`Sendable` models, `@MainActor` models as today).

## 11. File ownership (disjoint)

Only the owner edits a file. A builder that thinks it needs another builder's file writes that in its summary instead.

### 11.1 Backend builder

* `supabase/migrations/20261202000038_calendar_logbook.sql` (new)
* `supabase/tests/sql/99v1_calendar_logbook.sql` (new)
* `scripts/test-sql.sh` (append the migration)
* `docs/P3_CONTRACTS.md` (A3 note only)
* `docs/FLIGHTY_PARITY.md` (calendar row only)

Nothing under `android/`, `ios/`, `supabase/functions/` or any other migration or SQL test.

### 11.2 Android builder (everything under `android/` that this feature needs, and nothing outside it)

New:
* `app/src/main/kotlin/app/flytrack/feature/calendarimport/CalendarFinds.kt` (finds, keys, confidence, sort)
* `…/calendarimport/CalendarBulk.kt` (pick + resolver)
* `…/calendarimport/CalendarLogbook.kt` (`LogbookRepository` + Supabase implementation: `add_logbook_legs`, `delete_logbook_leg`, `my_logbook`)
* `…/calendarimport/CalendarImportStore.kt` (DataStore `calendar_import`)
* `…/calendarimport/CalendarAutoPickup.kt`
* `…/calendarimport/CalendarImportModule.kt` (Hilt bindings; move the `DeviceCalendar` binding here from `P3SocialModule.kt`)
* `…/calendarimport/CalendarImportBanner.kt`, `CalendarImportPromoCard.kt`, `CalendarImportSettingsSection.kt`, `CalendarImportFinish.kt`, `LogbookSection.kt` (composables)
* tests under `app/src/test/kotlin/app/flytrack/feature/calendarimport/` (`CalendarFindsTest`, `CalendarBulkTest`, `CalendarLogbookTest`, `CalendarAutoPickupTest`)

Edited:
* `…/calendarimport/CalendarImportRoute.kt`, `CalendarImportViewModel.kt`, `CalendarSuggestions.kt` (may be folded into `CalendarFinds.kt` and deleted), `DeviceCalendar.kt` (cap 10,000)
* `…/feature/social/P3SocialModule.kt` (remove the moved binding only)
* `…/feature/flights/FlightsRoute.kt`, `FlightsViewModel.kt` (empty-state button, promo card, banner)
* `…/feature/addflight/AddFlightRoute.kt`, `AddFlightViewModel.kt`, `AddFlightUiState.kt` (past prefill), `…/ui/nav/Routes.kt`, `FlyTrackNavHost.kt`, `AppNavigator.kt` (`prefillPast`, open Passport from finish)
* `…/feature/settings/SettingsRoute.kt` (section placement)
* `…/feature/passport/Passport.kt`, `PassportRepository.kt`, `PassportViewModel.kt`, `PassportRoute.kt`, `PassportPresentation.kt` (sources, empty-carrier longest, logbook section)
* `…/MainActivity.kt` (foreground hook), and the sign-out wipe where Gmail's wipe is called
* `app/src/main/AndroidManifest.xml` (comment only)
* `app/src/main/res/values/strings_calendarimport.xml`, `app/src/main/res/values-hi/strings_calendarimport.xml`
* `app/src/test/kotlin/app/flytrack/feature/calendarimport/CalendarSuggestionsTest.kt` (port or delete), the Passport parse test, any fake that implements a changed interface

### 11.3 iOS builder (everything under `ios/` that this feature needs, and nothing outside it)

New:
* `FlyTrackCore/Sources/FlyTrackCore/CalendarFinds.swift` (finds, keys, confidence, sort, `pickCalendarLeg`)
* `FlyTrackCore/Sources/FlyTrackCore/CalendarBulk.swift` (`@MainActor` bulk runner model)
* `FlyTrackCore/Sources/FlyTrackCore/CalendarLogbook.swift` (models, JSON mapping, `LogbookRepository` protocol)
* `FlyTrackCore/Sources/FlyTrackCore/CalendarPickup.swift` (`CalendarPickupStoring`, in-memory store, `calendarAutoScanDue`, `newCalendarFinds`)
* `FlyTrackCore/Tests/FlyTrackCoreTests/CalendarImportV2Tests.swift`
* `FlyTrack/CalendarImportScreens.swift` (import screen, finish, banner, promo card, settings section, logbook section views)
* `FlyTrack/CalendarImportServices.swift` (`LiveLogbook` over `client.rpc`, `UserDefaultsCalendarPickupStore`, `CalendarAutoPickup`)

Edited:
* `FlyTrackCore/Sources/FlyTrackCore/CalendarImport.swift` (state, window, model), `AddFlightModel.swift` (`AddFlightPrefill.past`), `Passport.swift` (sources, empty-carrier longest)
* `FlyTrackCore/Tests/FlyTrackCoreTests/P3SearchSocialTests.swift` (section 9 changes), the Passport tests that need the new fields
* `FlyTrack/P3Screens.swift` (remove the old calendar screen and the Settings button), `FlyTrack/P3Services.swift` (`DeviceCalendar.maxEvents`)
* `FlyTrack/Screens.swift` (Flights empty state, promo card, banner, Add flight past prefill, Settings section), `FlyTrack/FlyTrackApp.swift` (foreground hook, sign-out wipe, routes), `FlyTrack/PassportScreen.swift`
* `FlyTrack/Localizable.xcstrings`, `FlyTrack/Info.plist`, `FlyTrack/en.lproj/InfoPlist.strings`, `FlyTrack/hi.lproj/InfoPlist.strings`

### 11.4 Nobody

`docs/CALENDAR_IMPORT_V2_CONTRACTS.md` (this file), every other migration, `supabase/functions/**`, `web/**`, `android/wear/**`, iOS widget/watch/share targets.
