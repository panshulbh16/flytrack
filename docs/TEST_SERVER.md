# Test server: sample flights, no flight-data quota

Before (12 Dec 2026): every dev, simulator and TestFlight build talked to the live Supabase project, which calls
AeroDataBox through one RapidAPI key. Testing on a phone spent the same 400 free units a month as real users,
and the free plan ran out on 12 Dec.

After: test builds talk to a second, free Supabase project that runs the built-in sample flights
(`FLIGHT_PROVIDER=mock`, `ALLOW_MOCK_FLIGHTS=true`) and has no AeroDataBox key. Testing costs no units.
The live project is unchanged.

## What the test project needs

| Item | Value |
|---|---|
| Account | the projects Supabase account (bharadwajprojects116) |
| Plan | Free (no card) |
| Name | `flightnudge-test` |
| Region | Singapore (`ap-southeast-1`), the same as live (docs/DEPLOYMENT.md) |
| Database password | generated in the dashboard, kept in a password manager, never committed |
| Migrations | all of `supabase/migrations` (`supabase db push`) |
| Functions | all of `supabase/functions` (`supabase functions deploy`) |
| Secrets | `supabase/functions/test-server.env.example` (no `ADB_API_KEY`) |
| Cron | the same pg_cron schedule as live (`poll-flights` every 30 s), with the test project's `cron_secret` |

## Steps

1. Create the project in the dashboard (Free plan), name `flightnudge-test`.
2. Link and push the schema from the repo root:
   ```
   supabase link --project-ref <test-project-ref>
   supabase db push
   ```
3. Set the secrets (fill in the two random values first), then deploy the functions:
   ```
   supabase secrets set --project-ref <test-project-ref> --env-file /tmp/test-server.env
   supabase functions deploy --project-ref <test-project-ref>
   ```
4. Store the test `cron_secret` in the test project's vault, exactly as for live (docs/DEPLOYMENT.md).
5. Point test builds at it:
   - iOS TestFlight: copy `ios/Config/Secrets.test.xcconfig.example` to `ios/Config/Secrets.test.xcconfig`, fill in
     the test URL and anon key, then run `TEST_SERVER=1 ios/scripts/testflight.sh`. Never submit that build for review.
   - Simulator / Debug: put the test URL and anon key in `ios/Config/Secrets.xcconfig` while testing.
   - Android debug: `SUPABASE_URL` and `SUPABASE_ANON_KEY` of the test project in the Android secrets file.
6. Re-link the CLI to the live project afterwards (`supabase link --project-ref <live-project-ref>`), so a later
   `db push` cannot go to the wrong place.

## Sample flights

Any flight number from 1 to 3999 works on any date; the last digit picks the story: 0, 1, 2 on time; 3 and 4
delayed; 5 gate change; 6 cancelled; 7 late inbound aircraft (Pro alert); 8 belt change; 9 diverted.
For example `6E 2345` shows a gate change. `supabase/functions/_shared/providers/mock.ts` has the details.
