#!/usr/bin/env bash
# Safety regressions use a fake PostgreSQL command; never open a database connection.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cat > "$scratch/psql" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$REHEARSAL_TEST_TRACE"
case "$*" in
  *"datname='$REHEARSAL_TEST_EXISTING'"*) printf '1\n' ;;
  *'from pg_database'*) printf '0\n' ;;
  *) echo 'Unexpected database mutation in safety test' >&2; exit 9 ;;
esac
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$scratch/pg_dump"
chmod +x "$scratch/psql" "$scratch/pg_dump"
export REHEARSAL_TEST_TRACE="$scratch/trace"
unset PGHOST PGHOSTADDR PGSERVICE PGSERVICEFILE
for suffix in source restored rollback; do
  : > "$REHEARSAL_TEST_TRACE"
  export REHEARSAL_TEST_EXISTING=flytrack_safety_${suffix}
  if PSQL="$scratch/psql" DB=flytrack_safety bash scripts/rehearse-database-migration.sh > "$scratch/result" 2>&1; then
    echo "Accepted preexisting $suffix database" >&2; exit 1
  fi
  if grep -qiE 'drop database|create database' "$REHEARSAL_TEST_TRACE"; then
    echo 'Preexisting database refusal attempted mutation' >&2; exit 1
  fi
  grep -q 'Refusing preexisting rehearsal database' "$scratch/result"
done
: > "$REHEARSAL_TEST_TRACE"
if PGHOST=production.example PSQL="$scratch/psql" DB=flytrack_safety bash scripts/rehearse-database-migration.sh > "$scratch/result" 2>&1; then
  echo 'Accepted remote migration target' >&2; exit 1
fi
[[ ! -s $REHEARSAL_TEST_TRACE ]] || { echo 'Remote target contacted before refusal' >&2; exit 1; }
printf 'Migration rehearsal safety guards passed\n'
