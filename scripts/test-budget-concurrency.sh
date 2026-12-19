#!/usr/bin/env bash
# Proves the provider budget cap holds under concurrency (docs/LAUNCH_CORE_SPEC.md A.10).
# Usage: DB=flytrack_test bash scripts/test-budget-concurrency.sh
#   Uses the database scripts/test-sql.sh left in place; when it is missing (or has no budget functions)
#   it runs scripts/test-sql.sh first. PSQL overrides the psql command, as in test-sql.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
PSQL=${PSQL:-"psql"}
DB=${DB:-flytrack_test}
source scripts/test-db-guard.sh
flytrack_require_test_database
export PSQL DB

has_budget() {
  [ "$($PSQL -qAt -d "$DB" -c "select count(*) from pg_proc where proname = 'reserve_provider_units'" 2>/dev/null || true)" = "1" ]
}
if ! has_budget; then
  bash scripts/test-sql.sh >/dev/null
fi

sql() { $PSQL -qAt -v ON_ERROR_STOP=1 -d "$DB" -c "$1"; }
fail() { echo "FAIL: $1" >&2; restore; exit 1; }

set_cfg() { # month day floors_month floors_day
  sql "delete from public.provider_budget_usage;
       delete from public.ops_alerts;
       delete from public.provider_budget_state;
       insert into public.provider_budget_state (id) values (1);
       insert into public.app_config (key, value) values
         ('provider_kill_switch', 'off'),
         ('provider_budget_month_units', '$1'), ('provider_budget_day_units', '$2'),
         ('provider_class_floors_month', '$3'), ('provider_class_floors_day', '$4')
       on conflict (key) do update set value = excluded.value;" >/dev/null
}
restore() {
  set_cfg 360 24 '{"poll_pro":0,"poll_free":40,"search":80,"route_search":160,"lookup":240}' \
    '{"poll_pro":0,"poll_free":4,"search":8,"route_search":14,"lookup":20}'
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# One session: N reservations of a class, one statement (= one transaction) each; prints t / f per attempt.
session() { # class calls outfile
  local stmts=""
  for _ in $(seq 1 "$2"); do
    stmts+="select (public.reserve_provider_units('$1', 'flight_by_number') ->> 'granted')::boolean;"$'\n'
  done
  printf '%s' "$stmts" | $PSQL -qAt -v ON_ERROR_STOP=1 -d "$DB" -f - >"$3"
}

# ---------- round 1: two units per flight lookup, 20 sessions x 20 attempts against a budget of 100 ----------
set_cfg 100 100 '{}' '{}'
pids=()
for i in $(seq 1 20); do
  session poll_pro 20 "$TMP/r1_$i.out" &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || fail "round 1: a session failed"; done

attempts=$(cat "$TMP"/r1_*.out | wc -l | tr -d ' ')
grants=$(cat "$TMP"/r1_*.out | grep -c '^t$' || true)
refusals=$(cat "$TMP"/r1_*.out | grep -c '^f$' || true)
month=$(sql "select coalesce(sum(units), 0) from public.provider_budget_usage where period_kind = 'month'")
day=$(sql "select coalesce(sum(units), 0) from public.provider_budget_usage where period_kind = 'day'")
calls=$(sql "select coalesce(sum(calls), 0) from public.provider_budget_usage where period_kind = 'month'")
refused=$(sql "select coalesce(sum(refused), 0) from public.provider_budget_usage where period_kind = 'day'")
echo "round 1: attempts=$attempts grants=$grants refusals=$refusals month=$month day=$day refused=$refused"
[ "$attempts" = "400" ] || fail "round 1: expected 400 attempts, got $attempts"
[ "$grants" = "50" ] || fail "round 1: expected exactly 50 grants, got $grants"
[ "$refusals" = "350" ] || fail "round 1: expected 350 refusals, got $refusals"
[ "$month" = "100" ] || fail "round 1: month usage is $month, not 100"
[ "$day" = "100" ] || fail "round 1: day usage is $day, not 100"
[ "$calls" = "50" ] || fail "round 1: calls is $calls, not 50"
[ "$refused" = "350" ] || fail "round 1: refused counter is $refused, not 350"
alerts=$(sql "select count(*) from public.ops_alerts where kind = 'budget_month'")
[ "$alerts" = "3" ] || fail "round 1: expected 3 month alerts (50, 80, 100), got $alerts"

# ---------- round 2: mixed classes, default-shaped floors ----------
FLOORS='{"poll_pro":0,"poll_free":10,"search":20,"route_search":30,"lookup":40}'
set_cfg 100 100 "$FLOORS" '{}'
pids=()
for cls in poll_pro poll_free search route_search lookup; do
  for i in 1 2 3 4; do
    session "$cls" 30 "$TMP/r2_${cls}_$i.out" &
    pids+=($!)
  done
done
for p in "${pids[@]}"; do wait "$p" || fail "round 2: a session failed"; done

total=$(sql "select coalesce(sum(units), 0) from public.provider_budget_usage where period_kind = 'month'")
grants=$(cat "$TMP"/r2_*.out | grep -c '^t$' || true)
echo "round 2: grants=$grants total=$total $(sql "select string_agg(budget_class || '=' || units, ' ' order by budget_class) from public.provider_budget_usage where period_kind = 'month'")"
[ "$total" = "100" ] || fail "round 2: total is $total, expected the cap of 100 (pro polls run to the cap)"
[ "$((grants * 2))" = "$total" ] || fail "round 2: $grants grants but $total units booked"
# A class with floor f is only granted while the total stays at or below budget - f. So the classes whose
# floor is f or higher can never hold more than budget - f units together.
bad=$(sql "with floors(cls, f) as (select key, value::int from jsonb_each_text('$FLOORS'::jsonb)),
                used as (select budget_class as cls, units from public.provider_budget_usage where period_kind = 'month')
           select count(*) from floors a
            where (select coalesce(sum(u.units), 0) from used u join floors b on b.cls = u.cls where b.f >= a.f) > 100 - a.f")
[ "$bad" = "0" ] || fail "round 2: $bad class group(s) ended above their ceiling"
lookup=$(sql "select coalesce(sum(units), 0) from public.provider_budget_usage where period_kind = 'month' and budget_class = 'lookup'")
[ "$lookup" -le 60 ] || fail "round 2: lookup used $lookup, ceiling is 60"

restore
echo "BUDGET CONCURRENCY OK"
