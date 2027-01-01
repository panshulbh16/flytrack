#!/usr/bin/env bash
# Applies shim + migrations + seed to a throwaway local Postgres DB, then runs SQL tests.
# Usage: scripts/test-sql.sh   (needs a local postgres; PSQL env var to override the psql command)
set -euo pipefail
cd "$(dirname "$0")/.."
PSQL=${PSQL:-"psql"}
DB=${DB:-flytrack_test}
source scripts/test-db-guard.sh
flytrack_require_test_database
if [[ ${FLYTRACK_SQL_DB_READY:-} == yes ]]; then
  # Rehearsal owns creation/cleanup. Refuse to apply fixtures to a nonempty preexisting schema.
  if [[ $($PSQL -X -qAt -v ON_ERROR_STOP=1 -d "$DB" -c "select count(*) from pg_tables where schemaname not in ('pg_catalog','information_schema')") != 0 ]]; then
    echo 'Refusing to initialize nonempty prepared test database.' >&2; exit 1
  fi
else
  $PSQL -q -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null
fi
for f in supabase/tests/sql/00_supabase_shim.sql supabase/migrations/20261122000001_init.sql supabase/migrations/20261122000003_ticket_parse.sql supabase/migrations/20261122000004_ios_devices.sql supabase/migrations/20261124000005_push_log_test_kind.sql supabase/migrations/20261124000006_live_activities.sql supabase/migrations/20261124000007_gmail_source.sql supabase/migrations/20261126000008_billing.sql supabase/migrations/20261126000009_security.sql supabase/migrations/20261126000010_share_checkin.sql supabase/migrations/20261126000011_history.sql supabase/migrations/20261126000012_poll_precheck.sql supabase/migrations/20261126000013_airport_weather.sql supabase/migrations/20261126000014_passport.sql supabase/migrations/20261126000015_alert_prefs.sql supabase/migrations/20261126000016_push_receipts.sql supabase/migrations/20261126000017_friends.sql supabase/migrations/20261126000018_email_import.sql supabase/migrations/20261126000019_calendar.sql supabase/migrations/20261126000020_forecast.sql supabase/migrations/20261126000021_limits_sources.sql supabase/migrations/20261126000022_timeline.sql supabase/migrations/20261126000023_aircraft.sql supabase/migrations/20261126000024_predictions.sql supabase/migrations/20261126000025_connections.sql supabase/migrations/20261126000026_route_search.sql supabase/migrations/20261126000027_trends_public.sql supabase/migrations/20261126000028_social.sql supabase/migrations/20261126000029_family.sql supabase/migrations/20261126000030_event_types.sql supabase/migrations/20261127000031_radar.sql supabase/migrations/20261127000032_tripit.sql supabase/migrations/20261127000033_gifts.sql supabase/migrations/20261127000035_tripit_csrf.sql supabase/migrations/20261201000036_terminal_maps.sql supabase/migrations/20261201000037_inbound_email_template.sql supabase/migrations/20261202000038_calendar_logbook.sql supabase/migrations/20261202000039_rebrand_airbourne.sql supabase/migrations/20261202000040_pro_tiers.sql supabase/migrations/20261202000041_english_only.sql supabase/migrations/20261202000042_air_time.sql supabase/migrations/20261203000043_provider_budget.sql supabase/migrations/20261203000044_account_deletion.sql supabase/migrations/20261203000045_email_forwarding.sql supabase/migrations/20261203000046_account_merge.sql supabase/migrations/20261203000047_apple_tokens.sql supabase/migrations/20261210000048_account_merge_fixes.sql supabase/migrations/20261210000049_apple_revocation_retry.sql supabase/migrations/20261210000050_rebrand_flightnudge.sql supabase/migrations/20261211000051_email_admission.sql supabase/migrations/20261211000052_push_delivery_retry.sql supabase/migrations/20261211000053_invite_attempts.sql supabase/migrations/20261214000054_single_flight.sql supabase/migrations/20261215000055_direct_payments.sql supabase/migrations/20261218000056_payment_reconciliation.sql supabase/migrations/20261218000057_prepaid_periods.sql supabase/migrations/20261218000058_partial_refund_review.sql supabase/migrations/20261218000059_activate_direct_billing.sql supabase/seed.sql; do
  $PSQL -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" >/dev/null
done
for t in supabase/tests/sql/[1-9]*.sql; do
  echo "== $t"
  $PSQL -q -v ON_ERROR_STOP=1 -d "$DB" -f "$t"
done
# The original fixtures exercise the five-active-flight policy through migration 59.
# Test the upgrade against that populated DB, including existing tracks and subscriptions.
for f in supabase/migrations/20261219000060_launch_limits.sql supabase/migrations/20261219000061_free_features.sql supabase/migrations/20261219000062_yearly_price.sql supabase/migrations/2026122000005*.sql supabase/migrations/20261220000063_waitlist.sql supabase/migrations/20261221000064_travel_sources.sql supabase/migrations/20261222000064_calendar_watch.sql supabase/migrations/20261222000065_google_display_name.sql supabase/migrations/20261222000066_remove_shared_flight.sql supabase/tests/launch/*.sql; do
  echo "== $f"
  $PSQL -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"
done
# Verify existing installations upgrade safely before testing new clients.
for f in supabase/tests/upgrade/before_sharing.sql supabase/migrations/20261228*.sql supabase/tests/dec28/*.sql; do
  echo "== $f"
  $PSQL -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"
done
echo "ALL SQL TESTS PASSED"
