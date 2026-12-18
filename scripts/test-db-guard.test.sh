#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-db-guard.sh
unset PGHOST PGHOSTADDR PGSERVICE PGSERVICEFILE FLYTRACK_ALLOW_REMOTE_TEST_DB FLYTRACK_DISPOSABLE_DB
PSQL=psql
for DB in postgres template1 flytrack 'flytrack_test;drop_database' 'flytrack_test-bad'; do
  if flytrack_require_test_database 2>/dev/null; then echo "Accepted unsafe DB: $DB" >&2; exit 1; fi
done
DB=flytrack_guard_test
flytrack_require_test_database
for PSQL in 'psql -h localhost' 'psql -h /tmp/socket' 'psql -h127.0.0.1' 'psql --host=localhost'; do flytrack_require_test_database; done
for PSQL in 'psql -h prod.example' 'psql --host=prod.example' 'psql postgresql://user@prod.example/db' 'psql -hprod.example' 'psql --dbname=postgresql://prod.example/db'; do
  if flytrack_require_test_database 2>/dev/null; then echo "Accepted remote target: $PSQL" >&2; exit 1; fi
done
PSQL=psql PGHOST=prod.example
if flytrack_require_test_database 2>/dev/null; then echo 'Accepted remote PGHOST' >&2; exit 1; fi
FLYTRACK_ALLOW_REMOTE_TEST_DB=yes FLYTRACK_DISPOSABLE_DB=yes flytrack_require_test_database
unset PGHOST
printf 'Database runner guards passed\n'
