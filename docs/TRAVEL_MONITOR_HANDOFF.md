# FlightNudge travel rules — operating notes and handoff

## Start here

20 December 2026. Integrated with GitHub main d47f2d9 by three-way merge of the travel-specific files. Existing push retry, billing, email, authorization and mobile changes were retained. The original workspace has older migrations. Always start from current main. Production already had migrations through 20261219000062_yearly_price. The travel rollout adds only versions 20261220000053 through 20261220000056. Use the full timestamp to identify migrations.

## Production release record

PR [#70](https://github.com/panshulbh16/flytrack/pull/70) merged at 2026-12-20 18:57 UTC as `0b511ea`. Its file tree matched the tested head `a2d211c`. No unrelated billing, email or notification changes were rolled back. The old local checkout predates production's billing migrations. Start future integrations from a fresh GitHub main checkout. Do not run the old checkout's migration sequence on production.

- [Mobile CI](https://github.com/panshulbh16/flytrack/actions/runs/50663235766) passed Android unit tests, debug build, Wear tests, Swift core, iOS simulator build and launch/background-return tests. The Android seed test now checks all eight carrier windows. The iOS wording check remains intact. No app-store upload or physical-device push test was performed.
- [Backend CI](https://github.com/panshulbh16/flytrack/actions/runs/50663235758) passed on the PR. An isolated local PostgreSQL run passed the whole migration suite. Local Deno tests reported 578 passing and three environment-specific skips. The Worker passed all five tests and the bundle dry run.
- Production had migrations through `20261219000062_yearly_price`. Supabase CLI dry-run and push applied only `20261220000053_sq_checkin`, `20261220000054_global_checkin`, `20261220000055_travel_monitor` and `20261220000056_travel_sources`. Deployed only poll-flights v33 and travel-monitor v1. Both returned HTTP 401 on unauthenticated POST. The prior poll-flights v32 source matched d47f2d9. The database scheduler remains active every 30 seconds with a no-work precheck.
- Cloudflare Worker `flightnudge-travel-monitor` was deployed with Wrangler 4.163.0 from the merged checkout at 19:00 UTC. Initial version `27efcb61-9eb3-4377-af1b-32bea1b87e2a` was superseded after the runtime fix below. No public HTTP route. The trigger runs every minute. The dedicated secret was provisioned in GitHub production, Supabase and Cloudflare. It must never be stored in this repository.
- [Initial dispatch](https://github.com/panshulbh16/flytrack/actions/runs/50666433231) showed zero jobs and a queued status. GitHub refused both cancel and force-cancel with contradictory state reports. Deployment used the signed-in Wrangler and Supabase CLIs. Never rerun this old revision. Verify the deployed version after any delayed jobs. For future releases use the fixed revision on main.
- The initial Worker failed before the first claim. Its RPC used redirect=error without the Workers compatibility flag. Commit 60af6c8 changed the RPC to manual and retained the non-2xx check. A sixth test confirms a 302 is rejected in one call. Wrangler 4.165.0 deployed the correction at 19:07 UTC, version `6fa5b35b-0f70-4291-8ce7-b4985afe1d73`, keeping the existing secret. Do not roll back to the first Worker. If a rollback is needed, pause the trigger until a tested build is available.
- Supabase recorded a successful scheduled government advisory fetch at 19:07:26 UTC with a 64-character digest and a one-day recheck. Delta and Singapore were moved to the front of the already-due queue for verification. Delta's page was successfully read at 19:08:26 UTC. It produced a 24-hour candidate with a seven-day recheck. The candidate remained pending, as expected. Singapore ICA succeeded at 19:09:24 UTC and was scheduled for the next day. None of the probes published a rule.
- Allow approximately five hours for 297 first checks at one per minute. Check the SQL views below for failed sources and unreviewed baselines. The CSV records local probes only. Use Supabase timestamps and history for current operational evidence. Do not treat successful fetches as verified passenger-specific eligibility.

## Coverage and limitations

- Both bundled airport catalogs have 234 distinct country/territory labels. The 217 distinct GOV.UK Content API documents in data/monitor/advisories.json cover labels through country and grouped regional references. Some dependencies share the parent country page. This is discovery for agents. GOV.UK advice is written for UK travellers and may omit local territory rules. No advisory can publish traveller-specific instructions.
- data/travel/arrival-forms.json is the mobile fallback directory with 47 destinations, including guidance, optional registrations and health/customs declarations. A listed form does not imply a universal obligation. Eligibility, nationality, airport, transit and submission times need confirmation. No passport data is collected by the monitor. Missing entries get the IATA Travel Centre link on recognized international routes. Airport pairs with missing catalog data have no card.
- data/monitor/airlines.json has 33 airline sources. Eight seeded carriers have windows (6E, AI, IX, QP, SG, SQ, AA, EK). AI, IX, QP and SG are inherited unverified defaults. Verify before relying on them. Check-in rules use one opening per carrier and domestic/international cutoffs. Route, airport, codeshare, operating airline, fare and ticket-specific variations cannot be inferred. Do not flatten variable policies into a single verified rule. SQ uses the booking-reference cutoff. Existing rules count back from estimated departure when known. Confirm scheduled versus estimated departure semantics with each airline.
- From migration 20261228000065 and the matching poll-flights release, only tracked flights with a configured check-in window qualify for an opening alert. Carriers without a window no longer get a generic 24-hour reminder. No closing reminder is sent. Polling, tracking, crew mode, mute and quiet-hour settings still apply. Deduplication is per flight event. Late subscribers may miss an already sent event. There is no automatic check-in or form submission. Arrival cards appear on flight detail, without a separate form notification.
- All other tracked carriers qualify for one availability prompt from 24 hours until two hours before scheduled departure (estimated when missing). It reuses CHECKIN_OPEN with payload.reminder=availability, without a closing deadline. BA, DL and UA have additional links. Polling, tracking, crew mode, mute and quiet-hour settings still apply. Deduplication is per flight event. Late subscribers may miss an already sent event. There is no automatic check-in or form submission. Arrival cards appear on flight detail, without a separate form notification.
- See [the initial probe](travel-source-checks.csv). 26 of 80 direct pages yielded readable text (7 airline and 19 arrival) using local requests. The initial check flagged 54 pages. See the 21 December follow-up below. An ok result proves extraction only. A robots refusal, redirect, timeout, anti-bot page or JavaScript shell does not prove a link is broken for users. Singapore uses ICA policy text plus a separate passenger link. All 217 advisory documents parsed in local fixtures. Cloudflare egress may differ. No claim of comprehensive direct-source coverage.

## 21 December 2026 monitoring follow-up

Migration `20261221000064` changed 54 monitoring targets. The 28 arrival checks use [FCDO entry guidance](https://www.gov.uk/foreign-travel-advice), which addresses British passport holders. For 26 carrier checks the sources are [SeatMaestro](https://www.seatmaestro.com/) (24) and [Alternative Airlines](https://www.alternativeairlines.com/) (Air India Express and Akasa Air). These secondary pages can lag or omit local exceptions. Use them only to flag changes for review. Confirm the current rule with the destination authority or carrier before publishing. Keep passenger destinations in `url` separate from the watched `monitor_url`.

Cloudflare preview ran the existing observer against every replacement before migration and again under 54 fresh production leases. All 54 fingerprints matched their reports in Supabase, bringing successful fetches to 297 of 297 at verification. No review was acknowledged and no travel rule was published. The 297 passenger URLs and all existing advisory targets were unchanged. Future target changes retain a failure flag until a new observation succeeds.

## Data flow

1. scripts/travel-sources.mjs validates both catalogs, HTTPS URLs and airline keys and generates the current registry in migration 64. The policy-pages.json map separates monitoring from the passenger link. Migration 55 defines restricted tables and procedures. Mobile apps cannot read evidence or write rules.
2. cloudflare/travel-monitor/wrangler.toml schedules one job per minute, with no public Worker route. At most 1,440 claims per day, including idle attempts. The Worker POSTs to supabase/functions/travel-monitor with a dedicated bearer secret. The Edge Function permits claim and report only. Its service key stays in Supabase. Each claim takes one row with SKIP LOCKED and a ten-minute lease. Failed reports become eligible again. A new lease rejects older reports.
3. The Worker requests robots.txt and the registered HTTPS page with a bounded timeout and size. It does not follow redirects or crawl extracted links. Disallowed paths, positive crawl delays and inaccessible robots files are left for review. Check site terms before enabling a new source. Respect access restrictions. No credentials, flight details or user identifiers go to publishers.
4. Normalize relevant text, hash it together with linked paths, retain only timing candidates and hostnames. Never trust page text or inferred numbers as instructions. Baselines, changes, failures, recoveries and reviews are recorded in travel_history. No full third-party pages are persisted. Daily cadence for arrival and advisory pages, weekly for airlines, with limited six-hour retries. Check travel_attention for stale rows and exceptions. A blocked source keeps its last result. There is no automatic expiry of previously published rules.
5. An authorized reviewer verifies the source and publishes against its current digest. SQL transactions update arrival_overrides or checkin_rules. The existing database trigger retimes upcoming flights. Alert scheduling runs through poll-flights, engine.ts, checkin.ts, repo.ts, alert-text.ts and notify.ts. Migrations 53 and 54 added SQ, AA, EK and the former generic prompt. Migration 20261228000065 updates due_checkin_flights to select only open, unsent windows before boarding. Existing iPhone Live Activities get a closing time from remote updates. Activities started later can use cached carrier rules during the same window. A push handles phones without an active activity. iOS normally starts activities near departure. Muted activity display and normal push preferences are separate.
6. Both mobile apps cache the approved directory for an hour and keep it offline. A null URL overrides a bundled form. Android integration lives in feature/airports/ArrivalDirectory.kt, FlightDetailViewModel.kt, FlightDetailScreen.kt, CheckinRulesRepository.kt and app/build.gradle.kts. iOS uses FlyTrack/Backend.swift, Screens.swift, FlightActivity/*.swift and project.yml. Regenerate the Xcode project. The check-in cache may lag up to 12 hours. Offline bundled rules on older app versions may remain visible.

## Deployment

- Verify official source terms, failures and timing rules in staging. Use the existing backend workflow to apply migrations in order and deploy functions with supabase/config.toml. Ensure the travel-monitor endpoint rejects unauthenticated POSTs with 401. Verify poll-flights is scheduled.
- The new .github/workflows/travel-monitor.yml tests changes on pull requests and deploys the Worker only on manual dispatch from main. It requires the production environment's SUPABASE_PROJECT_REF variable and SUPABASE_ACCESS_TOKEN, CLOUDFLARE_ACCOUNT_ID, CLOUDFLARE_API_TOKEN and TRAVEL_MONITOR_SECRET secrets. Generate the last as 32 random bytes encoded into lowercase hex, stored only in secret management. The workflow installs it on Supabase and Cloudflare. Never paste secrets in agent notes, test output or commits. Use a separate staging project and Worker name for staging. The two deployment workflows can run concurrently. Check both succeeded before relying on coverage.
- Confirm last_success advances, size of the first review queue, and that blocked pages stay unpublished. One complete initial pass takes roughly five hours at one claim per minute. Watch Worker CPU, subrequests and logs. Release the regenerated iOS and Android apps separately. Test tracked foreign/domestic routes, cached offline withdrawals, notification permission, check-in preferences, overdue flights, active and inactive Dynamic Island and real push delivery.

## Operator queries

Run with operator access in the intended Supabase project. Review the entire official page and verify destination, conditions, links, timing basis and local exceptions. Treat every candidate as untrusted input. Never send notifications, update secrets or publish a rule solely on the strength of a scraped value.

```sql
select kind,count(*),count(last_success),count(problem),max(checked_at)
from public.travel_sources where enabled group by kind;
select * from public.travel_attention order by problem nulls last, next_check;
select * from public.unmonitored_airlines order by trackers desc;
select source_id,created_at,action,digest,detail from public.travel_history
where source_id='arrival:Singapore' order by seq desc limit 10;
```

Use the exact observed digest and real reviewer identity. Examples below use placeholders and run inside a rolled-back transaction. Only change to commit for an authorized publication. Acknowledgement alone marks the current fingerprint reviewed. A new digest requires another review.

```sql
begin;
select public.travel_review('advisory:singapore','<digest>','<reviewer>','<evidence for no action>');
select public.travel_review('arrival:Singapore','<digest>','<reviewer>','<official source and exceptions>',
  '{"name":"SG Arrival Card","note":"<verified timing and eligibility>"}');
select public.travel_review('airline:EK','<digest>','<reviewer>','<verified evidence>',
  '{"uniform":true,"opens_hours_before":48,"closes_minutes_before":90,"closes_minutes_before_intl":90}');
rollback;
```

- To withdraw a rule use the same review procedure with {"withdraw":true} after verification. Airline deletion switches to the generic prompt. To restore a prior rule, inspect travel_history.detail.previous and re-publish the verified fields. Restore any prior URL in the registry first. Emergency corrections on an inaccessible source require an audited manual database migration because review rejects failed or stale observations. To pause monitoring disable the schedule or set enabled=false and lease=null for affected sources. This leaves published rules unchanged.
- Expand coverage by working down unmonitored_airlines, then failed and stale sources. For new countries check the immigration authority, customs and health departments. For airlines prefer official check-in instructions over booking forms. Verify ownership, public access terms, browser/mobile behavior and route scope. Add entries in data/monitor or data/travel. Use a policy-pages override when necessary. Run node probe.js from the Worker directory as shown below. Generate a **new** migration with node scripts/travel-sources.mjs. Update the workflow's comparison target and SQL harness to the latest migration. Removed sources need an explicit disable migration. Do not change historical migrations already deployed.
- Track each follow-up in this file with date, source, affected rules, evidence, reviewer, test results, deployment ID and unresolved risks. No credentials or personal data.

## Verification log

28 December 2026. Issue #103 changes check-in delivery only. No source, rule or review process changed. The generated source seed matched migration 56 byte for byte. Six Worker tests and the Wrangler bundle dry run passed. Check-in tests cover opening and closing boundaries, missing windows, retiming, retries and duplicate suppression. No Worker deployment was needed. A physical-device alert and Live Activity check remains outstanding.

20 December 2026. The integration checkout passed 578 backend tests with three ignored, the complete isolated SQL suite, six Worker tests including the runtime regression, architecture checks and Wrangler dry run. The production migration dry run listed only the four new travel migrations. Check the release record for the actual deployment status.

```sh
# From flytrack
node scripts/travel-sources.mjs | diff - supabase/migrations/20261221000064_travel_sources.sql
(cd cloudflare/travel-monitor && npm ci && npm test && npm run dry-run)
(cd cloudflare/travel-monitor && node probe.js arrival Singapore)
(cd cloudflare/travel-monitor && node probe.js airline DL)
(cd supabase/functions && deno check travel-monitor/index.ts && deno test -A)
# Only on a disposable Postgres cluster. The script recreates the named database.
DB=flytrack_disposable bash scripts/test-sql.sh
(cd android && sh gradlew :app:compileDebugKotlin)
(cd ios && xcodegen generate && xcodebuild -project FlyTrack.xcodeproj -scheme FlyTrack -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build)
```

References include the [GOV.UK Content API](https://content-api.publishing.service.gov.uk/reference.html), [ICA arrival requirements](https://www.ica.gov.sg/information-and-e-services/entry-and-departure/entering-singapore/sg-arrival-card-with-electronic-health-declaration), [Cloudflare limits](https://developers.cloudflare.com/workers/platform/limits/) and the individual publisher URLs in the registry.
