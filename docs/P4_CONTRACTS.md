# P4 contracts: the last Flighty features

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker (no "India-first" positioning); alerts and app text are English. See `supabase/migrations/20261202000041_english_only.sql`.

Renamed to FlightNudge on 2026-12-01; old names below are historical.

P4 builds four features: radar, TripIt sync, Gift Pro and terminal maps. Android Auto and CarPlay stay out: both stores only accept certain app types (navigation, media, messaging, parking/charging, weather) and would reject a flight tracker. Alerts already reach the car screen through the phone.

Migrations are **31–34**. Event types and earlier contracts are unchanged unless listed here.

## 1. Radar (Pro)

There are two modes:
* **Ground radar:** aircraft on the ground within 5 km of an airport, filtered on `on_ground`.
* **Proximity radar:** aircraft within 75 km of the user's coarse location, or of their flight's live/estimated position.

**Feed interface (`_shared/positions.ts`)**
* `interface PositionFeed { name; nearby(lat, lon, radiusKm): Promise<AircraftPosition[]> }`
* `AircraftPosition = { icao24, callsign, reg?, lat, lon, alt_ft, gs_kts, track_deg, on_ground, vrate_fpm?, seen_at }`

**Adapters**, chosen by the secret `RADAR_FEED`:

| Value | Adapter | Notes |
|---|---|---|
| `none` (default) | returns `feed_unavailable` | |
| `opensky` | OpenSky REST `/api/states/all?lamin..lomax`, OAuth client credentials | |
| `adsbx` | ADS-B Exchange REST `/v2/lat/{lat}/lon/{lon}/dist/{nm}/`, header `api-auth` | |
| `aeroapi` | FlightAware AeroAPI v4 `GET https://aeroapi.flightaware.com/aeroapi/flights/search?query=-latlong "MINLAT MINLON MAXLAT MAXLON"&max_pages=N` (query URL-encoded), header `x-apikey: AEROAPI_KEY` | See below |

**AeroAPI adapter (`aeroapi`)**
* Secrets: `AEROAPI_KEY` (required), `AEROAPI_MAX_PAGES` (optional, default 1, clamped 1–5), `AEROAPI_BASE_URL` (optional, for tests).
* The box is the bounding box of the circle (centre, radius). One request per cache miss with `max_pages=N`; `links.next` is never followed, because every page (up to 15 flights) is billed. With the default of 1 page, a busy 75 km proximity box can be cut at 15 aircraft.
* Mapping of each flight's `last_position`: `latitude`/`longitude`; `altitude` is in hundreds of feet (`alt_ft = altitude × 100`, 0 on the ground); `groundspeed` knots; `heading` → `track_deg` (0–359); `timestamp` → `seen_at`. `callsign` = `ident_icao`, else `ident` (so the callsign → flight matcher works: `IGO2341` → `6E2341`); `reg` = `registration` when the response has it. `altitude_change` gives no rate, so `vrate_fpm` is absent. Flights without `last_position` are dropped.
* `on_ground` = `altitude ≤ 0`, or groundspeed under 50 kts within 8 km of the query centre (the airport in ground mode). This handles airports whose ground altitude is reported above 0 (DEL ≈ 8, BLR ≈ 30).
* AeroAPI gives no ICAO 24-bit address here, so `icao24` is a stable synthetic id `fa-` + 8 hex digits (FNV-1a of `fa_flight_id`). The apps only use it as an identity and a last-resort label.
* `/flights/search` only returns flights FlightAware considers airborne. In ground radar this means just-landed and taxiing-in aircraft appear, but aircraft waiting at the gate before departure usually do not.
* Errors (401 bad key, 429 AeroAPI rate limit, 5xx) are `feed_error` 502. The 10 s per-cell cache is per Edge isolate, so it limits billed calls to about 6 per cell per minute *per isolate*, not globally; the only global bound is each Pro user's 60 requests per 10 minutes. A user panning proximity radar across new 0.05° cells misses the cache on every request, so worst-case billed result sets ≈ 6 × `AEROAPI_MAX_PAGES` per active Pro user per minute. Set a spending alert / limit in the FlightAware AeroAPI portal before enabling.
* Any feed other than `none` also needs the secret `RADAR_FEED_LICENSED=true`, set by the owner once a commercial licence is in place. Without it, the function returns `{ "error": "feed_unlicensed" }`, so a free non-commercial feed is never used in a paid app by accident.

**Edge Function `radar`**
* JWT; Pro only (`current_user_is_pro()`).
* Request: `GET ?mode=ground&iata=DEL` or `GET ?mode=proximity&lat=28.6&lon=77.2`.
* Coordinates are rounded to 0.05° on the server, both for privacy and for the cache key.
* Results are cached in memory for 10 s per (mode, cell).
* Rate limit: 60 requests per user per 10 minutes, kept in a small table `radar_quota` (migration 31).
* Response: `{ "center": {lat,lon}, "radius_km": 5, "aircraft": [AircraftPosition & { "flight": "6E2341"? }], "feed": "opensky", "as_of": "..." }`. The `flight` field is filled by matching the callsign to our `flights` rows when possible.
* Errors: `pro_required` 402, `feed_unavailable` 503, `feed_unlicensed` 503, `rate_limited` 429.

**Apps**
* A Radar screen opens from the airport card ("Ground radar") and from Settings / the flight list ("Planes near me").
* It uses the existing offline map engine (Android MapLibre bundled land; iOS MapKit) and shows rotated plane icons with callsign labels. It refreshes every 10 s while the screen is visible.
* Location: coarse location only, asked for on tap (Android `ACCESS_COARSE_LOCATION`; iOS when-in-use reduced accuracy).
* When the feed is unavailable or unlicensed, the screen shows a friendly "Radar is coming soon" state, never an error.

## 2. TripIt sync (Pro)

**Secrets:** `TRIPIT_CONSUMER_KEY`, `TRIPIT_CONSUMER_SECRET`. TripIt API v1 uses OAuth 1.0a (HMAC-SHA1).

**Table `tripit_connections`** (migration 32, service-role only)
* Columns: `user_id` (pk), `request_token`, `request_secret`, `access_token`, `access_secret`, `connected_at`, `last_sync_at`, `last_error`.
* Migration 35 (login CSRF fix) adds `callback_code_hash` (sha256 hex of the one-time callback code, unique), `callback_code_expires_at` and `last_manual_sync_at`, plus the service-role RPCs `tripit_claim_callback(code_hash)` and `tripit_claim_manual_sync(user, cooldown_s)`.
* Tokens are stored encrypted with pgsodium / Vault if available; otherwise in plain text in a service-role-only table.
* RPC `tripit_status() returns jsonb`: `{connected, last_sync_at}` for the caller.

**Connect flow** (TripIt sends no `oauth_verifier`, so the browser that reaches the callback proves nothing about who approved; the token exchange happens only in an authenticated call by the user who started the link):
1. App → `tripit-connect` (JWT, Pro): stores the pending request token for the caller and returns `authorize_url`.
2. The app opens it (Android Custom Tab; iOS `ASWebAuthenticationSession`, callback scheme `heygate`); the user approves in TripIt.
3. TripIt → `tripit-callback?oauth_token=...` (public GET). It **never exchanges**. It finds the pending row, generates a one-time code (32 random bytes, base64url, 43 characters), stores `sha256(code)` with a 10-minute expiry, and answers `302 heygate://tripit/callback?code=<code>` with a small HTML page that has the same deep link as a button. Unknown or expired (30 min) request token → `heygate://tripit/failed?error=expired`. **Only one code is ever issued per request token:** a second callback for the same token (for example the link's creator calling it himself) destroys the pending link and answers `expired`.
4. App → `tripit-complete` (JWT, `POST {"code": "..."}`). The code is claimed atomically: the pending request token and the code are cleared whoever sends it (single use). If the row belongs to another user → `403 not_your_link` (the link is already destroyed, nothing is exchanged). Otherwise the request token is exchanged for the access token, `connected_at` is set, a first sync starts in the background and the answer is `200 {"connected": true}`.

So if a stranger sends their authorize link to a victim, the victim's approval ends in the victim's app, signed in as the victim: `not_your_link`, and the stranger's link is gone.

**Edge Functions**
* `tripit-connect` (JWT): gets a request token and returns `{ "authorize_url": "https://www.tripit.com/oauth/authorize?oauth_token=...&oauth_callback=<tripit-callback url>" }`.
* `tripit-callback` (public GET): step 3 above.
* `tripit-complete` (JWT): step 4 above. Errors: `bad_request` 400 (missing / malformed code), `expired` 410 (unknown, used or expired code), `not_your_link` 403, `denied` 409 (TripIt refused the exchange), `tripit_error` 502, `not_configured` 503.
* `tripit-sync` (JWT for manual sync; `x-cron-secret` for the hourly cron, migration 32):
  1. `GET /v1/list/trip/traveler/true/past/false/include_objects/true/format/json`.
  2. For each `AirObject.Segment`, it reads carrier + flight number + local start date + start airport code.
  3. It calls `searchFlight`, then tracks the flight with `source = 'tripit'` (added to the `user_flights.source` check).
  4. Segments already tracked are skipped, so the sync is idempotent.
  5. Manual calls ("Sync now") are limited to one per 60 s per user: `429 {"error": "cooldown", "retry_after_s": n, "message": "retry_after_s=n"}`. The cron path and the first sync after connecting are not limited.
* `tripit-disconnect` (JWT): deletes the row.
* Non-Pro users get `pro_required`.

**Apps:** Settings → "Connect TripIt" opens `authorize_url` in a browser or Custom Tab. The deep link `heygate://tripit/callback?code=...` (caught by `ASWebAuthenticationSession` on iOS, or opened by the system: Android intent filter, iOS `onOpenURL`) is finished with `tripit-complete` as the signed-in user; the apps show "connected", "This TripIt link was started from another account" (`not_your_link`) or "That took too long" (`expired`). A callback without a well-formed code is a failed connect and is never sent to the server. `heygate://tripit/connected` and `heygate://tripit/failed?error=...` are still handled. The screen has "Sync now" (shows the cooldown seconds on 429) and "Disconnect".

## 3. Gift Pro

**Products**
* `heygate_gift_year`: consumable, ₹4,999, gives 365 days.
* `heygate_gift_trip`: consumable, ₹99, gives 7 days.
* Neither is attached to the `pro` entitlement.

**Table `gift_codes`** (migration 33)
* Columns: `code` (pk, 12 chars `XXXX-XXXX-XXXX` from the invite alphabet), `purchaser_id`, `product_id`, `days`, `store_transaction_id` (unique), `created_at`, `redeemed_by`, `redeemed_at`, `voided_at`.

**Webhook**
* `revenuecat-webhook`, on `NON_RENEWING_PURCHASE` of a gift product, creates **one** code per transaction (idempotent on `store_transaction_id`). It does **not** give the purchaser Pro.
* On `CANCELLATION` (refund) of a gift transaction, it sets `voided_at` when the code has not been redeemed. If it has been redeemed, nothing changes, and this is logged.

**RPCs**
* `my_gifts() returns jsonb`: the purchaser's codes and their status (`unused` | `redeemed` | `voided`).
* `redeem_gift(p_code text) returns jsonb`: `{ pro_until }`.
  * It sets `pro_until = greatest(now(), coalesce(pro_until, now())) + days` and `plan = 'pro'`.
  * Errors: `invalid_code` (P0002), `already_redeemed` (23505), `voided` (22023), `own_gift` (22023, you can't redeem your own gift).
  * Failed attempts are rate-limited the same way as P3 friend invites: an attempts table, max 10 failures per hour per user. The function **returns** `{error}` instead of raising, so the attempt is recorded.

**Apps**
* The paywall gets a "Gift Pro" tab: buy a gift product, then show the code with Share / WhatsApp ("I've gifted you HeyGate Pro! Code: …").
* Settings has "Redeem a gift code" and "My gifts".
* Gift text is in en/hi; Hinglish is used in the share text.

## 4. Terminal maps (Pro)

**Data:** OpenStreetMap through Overpass. The build-time script `scripts/build-terminal-maps.mjs` bundles DEL BOM BLR HYD MAA CCU COK AMD into the apps (`BUNDLED`; `--bundled` builds only these). Its full `AIRPORTS` list (~40 Indian airports) feeds the server prebuild in section 4a.
* Query features within each airport's `aeroway=aerodrome` area:
  * `aeroway=terminal|gate|apron|parking_position|taxiway|runway|jet_bridge`
  * `amenity=*` and `shop=*` inside terminal polygons (toilets, food, ATM, lounge, prayer room, pharmacy, charging)
  * `building=*` with `aeroway=terminal`
* The output is one simplified GeoJSON per airport, under ~400 KB, with properties `{kind, ref, name, level?}`.
* It is written to `data/terminal-maps/{IATA}.geojson`, copied into `android/app/src/main/assets/terminal-maps/` and `ios/FlyTrack/Resources/TerminalMaps/`.
* Every map shows the attribution **"© OpenStreetMap contributors (ODbL)"**. A `data/terminal-maps/LICENSE.md` states ODbL and that the data is a Produced Work.
* If Overpass is unreachable when the script runs, it exits clearly, and the apps show "Terminal map not available yet" for airports with no file.

**Apps: a Terminal map screen**
* Opened from the departure and arrival airport cards.
* Shows terminal outlines, gates with their numbers, aprons and taxiways.
* Highlights **the user's gate** (from `dep_gate`) and the arrival belt area when it is known.
* Has a POI list (food, toilets, lounges, ATM, prayer room) with a search filter.
* It works offline from the bundled files.

## 4a. On-demand terminal maps for every airport (Pro)

The bundled files (section 4) cover 8 airports. Every other airport gets its map from the server, built from OpenStreetMap on first request and cached. Bundled files stay the offline fallback; apps should prefer a server map that is newer.

**Shared logic.** `supabase/functions/_shared/terminal-maps.ts` holds the Overpass query, OSM → GeoJSON conversion, Douglas-Peucker simplification, 6-decimal quantization and the 400 KB cap. `scripts/build-terminal-maps.mjs` imports the same file (Node 22.18+ strips the types), and both test suites use the same fixture (`supabase/functions/tests/fixtures/terminal-maps/overpass-cok-small.json`). The GeoJSON format is exactly section 4's (`{kind, ref, name, level?}`, the same kinds, plus `attribution`, `license`, `generated_at`).

**Storage (migration 36, `20261201000036_terminal_maps.sql`).** `terminal_maps(iata pk, icao, status 'ok'|'empty'|'error', geojson jsonb, etag, bytes, feature_counts {terminals,gates,pois}, source 'osm', osm_timestamp, empty_reason, fetched_at, attempted_at, next_attempt_at, attempts, error)`. The GeoJSON lives in the row, not in a public Storage bucket: maps are capped at 400 KB, and a public bucket would bypass the Pro check. Signed-in users can `select` the metadata columns (not `geojson`) directly; only the service role writes.

**Edge Function `terminal-map`** (`verify_jwt = false`; JWT checked in the function)
* `GET ?iata=DEL&meta=1`: any signed-in user, never triggers a fetch. Returns `{iata, icao, status: "ok"|"empty"|"error"|"unknown", available: bool|null, feature_counts, empty_reason, fetched_at, stale, attribution}`. Use it to decide whether to show the "Terminal map" entry (`unknown` = never requested yet: show the entry to Pro users).
* `GET ?iata=DEL`: Pro only (`is_pro`). Optional `If-None-Match: "<etag>"`.
  * `200 {iata, icao, status:"ok", attribution, license:"ODbL-1.0", etag, bytes, feature_counts, fetched_at, osm_timestamp, stale, refreshing, geojson}` plus an `ETag` header. Fresh for 30 days. A stale map is returned at once with `stale: true` and refreshed in the background.
  * `304`: the client's copy (same `etag`) is current.
  * `200 {iata, status:"empty", available:false, empty_reason:"no_aerodrome"|"no_terminals"|"no_icao", ...}`: OSM has no terminal data yet. Cached for 7 days. Show "Terminal map not available yet".
  * `202 {iata, status:"building", retry_after_s:10}` + `Retry-After`: a build is running (this or another request, or the prefetch), or the global Overpass budget is used up. Poll again after `retry_after_s`. A request never waits more than about 40 s.
  * `503 {error:"map_unavailable", status:"error", retry_after_s}` + `Retry-After`: Overpass failed and there is no map to serve. Retries back off from 15 minutes up to 24 hours (`attempts` counts consecutive failures).
  * Errors: `unauthorized` 401, `bad_input` 400 (IATA must be 3 letters/digits), `pro_required` 402, `not_found` 404 (unknown airport), `internal` 500.
* `POST` with `x-cron-secret` (pg_cron at :13 and :43 every hour): warms at most 5 airports, one at a time. These are the departure and arrival airports of flights tracked by a Pro user in the next 48 h whose map is missing or due (`terminal_map_prefetch_targets`). The whole run stays under 130 s.
* **Overpass etiquette:** `User-Agent: FlightNudge/1.0 (+https://flightnudge.com; flight tracker)` with `Accept: application/json`, POST form data, one query per airport at a time. The query declares `[timeout:30]` with a 35 s client timeout: a small declared timeout gets the query a slot sooner on a busy instance (with `[timeout:60]`, queries from Supabase's shared egress IPs queued until they timed out). Instances, in order: `https://overpass-api.de/api/interpreter`, `https://overpass.kumi.systems/api/interpreter`, `https://overpass.private.coffee/api/interpreter`. The next instance is tried on network errors, 403, 406, 429 and 5xx, but not on 400. The optional secret `OVERPASS_URLS` (comma-separated https URLs) overrides this list.
* **Lite fallback:** once the full query **times out** (client timeout, HTTP 504, or an Overpass "timed out" / "out of memory" remark), the remaining attempts use the lite query: the aerodrome, terminal outlines (`aeroway=terminal`, `building=terminal`), gates and baggage claim (`aeroway=baggage_claim`, `amenity=baggage_claim`) only, without aprons, taxiways, runways and the shop/amenity POI pass. So the order is full@overpass-api.de → (full or lite)@kumi → (full or lite)@private.coffee; with a single configured instance, a timed-out full query gets one lite retry on it. A lite map is a normal `ok` map (`feature_counts.pois` = 0) and is refreshed like any other after 30 days (or replaced sooner by the CI prebuild below). A lite result never replaces a stored `ok` map that has POIs: the Edge Function records it as a failed refresh instead (map kept, normal back-off), and the CI SQL skips that row. All attempts share the 110 s build deadline (no new attempt with less than 15 s left); the 150 s lease and the global budget are unchanged.
* **CI prebuild (`.github/workflows/terminal-maps.yml`).** Because Overpass is unreliable from Supabase's egress IPs, maps for the top ~40 Indian airports (`AIRPORTS` in `scripts/build-terminal-maps.mjs`, IATA→ICAO, checked against `seed.sql` by the tests) are built on GitHub Actions (public repo: free minutes, no secrets). It runs on `workflow_dispatch` (inputs: `airports`, space-separated IATA codes, empty = all; `gap_seconds`, default 20) and on push to the branch `ci/terminal-maps`. The script queries one airport at a time with a pause in between, retries with exponential backoff while rotating overpass-api.de → kumi → private.coffee (`[timeout:180]`), falls back to the lite query when every full attempt timed out, stops after 3 unreachable airports in a row, and starts no airport after 140 minutes. The artifact `terminal-maps-<run>` holds one `{IATA}.geojson` per built airport, `terminal_maps_upsert.sql` and `build.log`. Applying it is a manual, reviewed step: `psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f terminal_maps_upsert.sql`. The SQL is one transaction that calls `terminal_map_save_ok` / `terminal_map_save_empty` per airport, exactly like the Edge Function: same GeoJSON, same ETag (first 32 hex chars of SHA-256 of the GeoJSON text, `etagOf` in `_shared/terminal-maps.ts`), `bytes`, `feature_counts`, `osm_timestamp`, `fetched_at = now()`, `attempts = 0`; an existing `ok` map survives a `no_aerodrome` answer. Airports missing from `public.airports` are skipped; airports that failed to build are left untouched. Re-running it is harmless. Note that the rows count towards the hourly budget below for one hour (`attempted_at = now()`). Locally: `node scripts/build-terminal-maps.mjs [IATA ...] --out DIR --no-copy --emit-sql FILE` (Node 22.18+; `--from-dir DIR` converts saved Overpass JSON offline).
* **One fetch per airport:** a leased row in `terminal_map_locks`, claimed by `terminal_map_try_lock` under a transaction-scoped advisory lock with a 150 s lease, which another caller can take over once it expires. Requests in the same isolate also share one in-flight build.
* **Global Overpass budget (abuse protection):** `terminal_map_try_lock` also refuses a new build when 3 builds are already running or 120 airports were fetched in the last hour. Any Pro user can ask for any of the ~7,900 airports, so without this one client could make the server flood the public Overpass instances. A refused GET answers `202 building` (or the stale map with `refreshing: true`), and the prefetch skips the airport.
* **ODbL:** every response, including `empty`, `building` and metadata, carries `"attribution": "© OpenStreetMap contributors (ODbL)"`, and the apps show it on the map.

## 5. Migration numbering

| File | Contents |
|---|---|
| `20261127000031_radar.sql` | `radar_quota` |
| `20261127000032_tripit.sql` | `tripit_connections`, `tripit_status`, `tripit` source, hourly cron |
| `20261127000033_gifts.sql` | `gift_codes`, `gift_attempts`, `my_gifts`, `redeem_gift` |
| `20261127000034_terminal_maps.sql` | nothing server-side unless needed; reserved |
| `20261201000036_terminal_maps.sql` | `terminal_maps`, `terminal_map_locks`, lock / save / prefetch RPCs, 30-min prefetch cron (section 4a) |

## 6. Ownership

| Area | Owns |
|---|---|
| backend-p4 | migrations 31–33; functions `radar`, `tripit-*`; gift handling inside `_shared/billing.ts` + `revenuecat-webhook`; `_shared/positions.ts`, `_shared/oauth1.ts`; tests |
| terminal-maps-data | `scripts/build-terminal-maps.mjs`, `data/terminal-maps/**`, the asset copies on both platforms |
| android-p4 | `feature/radar`, `feature/tripit`, `feature/gift`, `feature/terminalmap`; minimal wiring edits |
| ios-p4 | the same four features on iOS |
| i18n | Hindi for all new strings |

## 7. Backend implementation notes (for the app areas)

These pin down details the sections above leave open. Names match migrations 31–33.

* **Radar.** `GET /functions/v1/radar?...` with the user JWT. Besides the listed errors: `unauthorized` 401, `bad_input` 400 (bad mode / coordinates / IATA), `not_found` 404 (unknown airport), `feed_error` 502 (the feed failed; show the same friendly empty state and retry on the next 10 s tick). Ground mode centres on the airport's exact coordinates (public data, not rounded); proximity rounds to 0.05° before anything else. `radius_km` is 5 (ground) or 75 (proximity). Aircraft without a callsign have `callsign: ""`; `flight` is present only when matched (format `"6E2341"`, no space). `alt_ft` is 0 on the ground; `vrate_fpm` and `reg` may be absent. A cache hit still counts against the 60 / 10 min quota.
* **TripIt.** `tripit-connect`, `tripit-sync` and `tripit-disconnect` are `POST` with the user JWT. `tripit-sync` returns `{segments, added, existing, not_found, skipped, errors}`. Errors: `pro_required` 402, `not_connected` 409, `tripit_revoked` 409 (the user revoked access in TripIt: offer "Connect again"), `tripit_error` 502, `not_configured` 503 (no consumer key yet: hide or disable the row). `tripit-disconnect` works without Pro. `tripit-callback` redirects to `heygate://tripit/callback?code=...`, or `heygate://tripit/failed?error=denied|expired|not_configured|internal`; `tripit-complete` and the `tripit-sync` cooldown are described in section 2. `tripit_status()` also returns `last_error` (`tripit_revoked` | `tripit_error` | null). A first sync starts in the background right after `tripit-complete` connects; flights a user archived are never brought back by a sync.
* **Gifts.** `redeem_gift` returns `{pro_until, days}` on success, otherwise `{error}` with one of `invalid_code`, `already_redeemed`, `voided`, `own_gift`, `rate_limited` (10 failures in the last hour), `lifetime_pro` (the caller already has Pro without an end; the code is not used up). Input is normalised (case, spaces, dashes). `my_gifts()` items: `{code, product_id, days, status, created_at, redeemed_at}`, newest first. After a purchase the code appears in `my_gifts()` once RevenueCat's webhook has arrived (usually seconds): poll `my_gifts()` briefly after the purchase completes. Redeemed gift time is kept by billing when a subscription later expires or is refunded; after a refund (or a TRANSFER away) the gift's days run from the refund (or from redemption), so a cheap gift never preserves refunded subscription time.

## 8. Status (27 Nov 2026)

**Built**
* **Radar over FlightAware AeroAPI (1 Dec 2026):** `RADAR_FEED=aeroapi` adapter in `positions.ts` (section 1), tested with a fixture in AeroAPI's documented `/flights/search` shape (`tests/fixtures/radar/aeroapi-search-del.json`).
* **Email forwarding through Postmark inbound (1 Dec 2026, migration 37):** `inbound-email` accepts Postmark's JSON and HTTP Basic auth; the forwarding address comes from `app_config.inbound_email_template` (docs/P2_WAVE2_CONTRACTS.md section 2).
* **TripIt login CSRF: fixed (migration 35).** TripIt sends no `oauth_verifier`, so a stranger's authorize link used to import the victim's trips into the stranger's account. `tripit-callback` no longer exchanges: it hands the app a single-use, 10-minute code (only its sha256 is stored; one code per request token, a second callback destroys the link), and `tripit-complete` exchanges only for the user who started the link (`403 not_your_link` otherwise, and the pending link is destroyed). "Sync now" has a 60 s per-user cooldown (`429 cooldown`).
* **TripIt residual risk (open, needs TripIt-side protection).** The fix stops the attack when the victim's browser follows TripIt's redirect to our `tripit-callback`: the code then reaches only the victim's device, where `tripit-complete` answers `not_your_link`. It cannot stop an attacker who **edits the `oauth_callback` parameter** of the authorize URL he sends (it is a plain query parameter of OAuth 1.0's authorize step): the victim's browser then goes to the attacker's page (or nowhere) instead of ours, our callback is never hit by the victim, and the attacker calls `tripit-callback?oauth_token=<his token>` himself as the first and only callback, then `tripit-complete` as himself. Without an `oauth_verifier` no server-side check can tell his request from the approving browser's. Remaining mitigations: (1) register the callback URL in the TripIt app settings and ask TripIt whether it then ignores `oauth_callback` on the authorize page (or supports OAuth 1.0a with `oauth_verifier`); (2) the 30-minute request-token window limits how long a link stays usable. Until TripIt confirms (1), treat this as a known limitation.
* **Backend:** radar (`positions.ts`, `radar`, `radar_quota`), TripIt (`oauth1.ts`, which reproduces the RFC 5849 vectors; `tripit-*` functions; hourly cron), Gift Pro (one code per transaction, refunds void unused codes, gift time can't survive a refund of the plan underneath it).
* **Apps:** Android and iOS screens for all four features.
* **Hindi:** Android app 1212/1212 strings, wear 23/23, iOS catalogs.

**Verified here**

| Check | Result |
|---|---|
| Deno tests | 300 passed |
| SQL suite | all files pass |
| `node --test scripts/build-terminal-maps.test.mjs` | 20 passed |
| Android app tests | 1082 passed |
| Android wear tests | 17 passed |
| `assembleDebug` (app + wear) | succeeds |
| iOS | **not compiled** |

**Not done here**
* **Terminal-map data is not generated.** overpass-api.de resets every connection from this sandbox. Run `node scripts/build-terminal-maps.mjs` on a machine with normal internet, then commit `data/terminal-maps/*.geojson` and the asset copies. Until then the apps show "Terminal map not available yet".
* **No live tests against the external services.** Nothing was tried against real TripIt / OpenSky / ADS-B Exchange / FlightAware AeroAPI / Postmark; only fixtures built from their documented formats were used.

**Before enabling**
* **TripIt:**
  * Set `TRIPIT_CONSUMER_KEY` / `TRIPIT_CONSUMER_SECRET`.
  * Deploy `tripit-complete` together with the new `tripit-callback` and migration 35 (apps older than this change only understand `heygate://tripit/connected`, so they cannot finish a connect against the new callback).
* **Radar:** buy a commercial feed licence, then set `RADAR_FEED=opensky|adsbx|aeroapi`, its credentials, and `RADAR_FEED_LICENSED=true`. For FlightAware: `RADAR_FEED=aeroapi`, `AEROAPI_KEY`, `RADAR_FEED_LICENSED=true` (only once FlightAware's terms for your AeroAPI tier allow display in a paid consumer app), optionally `AEROAPI_MAX_PAGES`.
* **Gift products:** create `heygate_gift_year` (₹4,999) and `heygate_gift_trip` (₹99) as consumables, not attached to the `pro` entitlement.
