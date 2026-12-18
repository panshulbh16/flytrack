#!/usr/bin/env bash
# Local-only synthetic export/import, authorization and rollback rehearsal. Never accepts a source dump.
set -euo pipefail
cd "$(dirname "$0")/.."
PSQL=${PSQL:-psql}
DB=${DB:-flytrack_rehearsal}
source scripts/test-db-guard.sh
# Unlike the generic test runner, a migration rehearsal NEVER permits a remote target.
unset FLYTRACK_ALLOW_REMOTE_TEST_DB
flytrack_require_test_database
source_db=${DB}_source
target_db=${DB}_restored
rollback_db=${DB}_rollback
DB=$source_db flytrack_require_test_database
DB=$target_db flytrack_require_test_database
DB=$rollback_db flytrack_require_test_database
read -r -a psql_args <<< "$PSQL"
pg_dump_bin=${PG_DUMP:-$(dirname "$(command -v "${psql_args[0]}")")/pg_dump}
if [[ ! -x $pg_dump_bin ]]; then echo 'pg_dump must be available alongside psql (or set PG_DUMP).' >&2; exit 1; fi
# Never drop a preexisting database, even when it has the reserved test prefix.
for db_name in "$source_db" "$target_db" "$rollback_db"; do
  if [[ $("${psql_args[@]}" -X -qAt -v ON_ERROR_STOP=1 -d postgres -c "select count(*) from pg_database where datname='$db_name'") != 0 ]]; then
    echo "Refusing preexisting rehearsal database: $db_name" >&2; exit 1
  fi
done
scratch=$(mktemp -d)
created_databases=()
cleanup() {
  local db_name
  for db_name in "${created_databases[@]}"; do
    "${psql_args[@]}" -X -q -d postgres -c "drop database if exists $db_name" >/dev/null 2>&1 || true
  done
  rm -rf "$scratch"
}
trap cleanup EXIT
# Exclusive CREATE closes the race after preflight; cleanup records only successful creations.
for db_name in "$source_db" "$target_db" "$rollback_db"; do
  "${psql_args[@]}" -X -q -v ON_ERROR_STOP=1 -d postgres -c "create database $db_name" >/dev/null
  created_databases+=("$db_name")
done
# Every run constructs its own synthetic source; no real user data is read or destroyed.
FLYTRACK_SQL_DB_READY=yes DB=$source_db PSQL=$PSQL bash scripts/test-sql.sh > "$scratch/source-tests.log" 2>&1 || { tail -40 "$scratch/source-tests.log"; exit 1; }
"${psql_args[@]}" -X -q -v ON_ERROR_STOP=1 -d "$source_db" -f scripts/fixtures/migration-rehearsal.sql > /dev/null
# Reuse host/port/user flags but substitute the pg_dump executable. Dump contains synthetic data only.
# ACLs are part of the authorization contract, so preserve them in the actual rehearsal export.
"$pg_dump_bin" "${psql_args[@]:1}" --no-owner "$source_db" > "$scratch/synthetic.sql"
"${psql_args[@]}" -X -q -1 -v ON_ERROR_STOP=1 -d "$target_db" -f "$scratch/synthetic.sql" >/dev/null
"${psql_args[@]}" -X -q -v ON_ERROR_STOP=1 -d "$target_db" -f scripts/fixtures/migration-assertions.sql >/dev/null
# Compare every durable row in both auth/public schemas, including identity JSON and owner UUIDs.
cat > "$scratch/checksums.sql" <<'SQL'
select format('select %L || '':'' || count(*) || '':'' || coalesce(md5(string_agg(to_jsonb(t)::text, chr(10) order by to_jsonb(t)::text)), '''') from %I.%I t;',
 schemaname||'.'||tablename, schemaname, tablename)
 from pg_tables where schemaname in ('auth','public') order by schemaname, tablename
\gexec
SQL
"${psql_args[@]}" -X -qAt -v ON_ERROR_STOP=1 -d "$source_db" -f "$scratch/checksums.sql" > "$scratch/source.checksums"
"${psql_args[@]}" -X -qAt -v ON_ERROR_STOP=1 -d "$target_db" -f "$scratch/checksums.sql" > "$scratch/target.checksums"
cmp "$scratch/source.checksums" "$scratch/target.checksums"
# A failed import must leave no partial schema/data behind. Rollback uses the same transaction boundary.
if "${psql_args[@]}" -X -q -1 -v ON_ERROR_STOP=1 -d "$rollback_db" -f "$scratch/synthetic.sql" -c 'select 1/0' > "$scratch/rollback.log" 2>&1; then
  echo 'Expected injected import failure' >&2; exit 1
fi
if [[ $("${psql_args[@]}" -X -qAt -d "$rollback_db" -c "select count(*) from pg_tables where schemaname in ('auth','public')") != 0 ]]; then
  echo 'Rollback left partial imported tables' >&2; exit 1
fi
printf 'Synthetic migration passed: all table checksums match; UUID/identity/entitlement/itinerary ownership retained; cross-account read/write/delete denied; failed import rolled back.\n'
