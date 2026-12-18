#!/usr/bin/env bash
# Local checks are intentionally sequential to avoid saturating a developer laptop.
# No deployment, live provider requests, package installs or system service changes.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: bash scripts/test-regression.sh [light|backend|email|swift|android|sql|all]"
  echo "Requires installed runtimes/dependencies. SQL needs a disposable local DB."
}
mode=${1:-light}
case "$mode" in light|backend|email|swift|android|sql|all) ;; *) usage; exit 2;; esac

if [[ "$mode" == light || "$mode" == all ]]; then
  python3 scripts/test-architecture.py
  python3 scripts/check-architecture.py
  bash scripts/test-db-guard.test.sh
  bash scripts/rehearse-database-migration.test.sh
  node --test --test-concurrency=1 scripts/share-page.test.mjs scripts/build-terminal-maps.test.mjs
fi
if [[ "$mode" == backend || "$mode" == all ]]; then
  (cd supabase/functions && deno test --cached-only -A)
fi
if [[ "$mode" == email || "$mode" == all ]]; then
  (cd cloudflare/email-worker && npm test)
fi
if [[ "$mode" == swift || "$mode" == all ]]; then
  (cd ios/FlyTrackCore && swift test --jobs 1)
fi
if [[ "$mode" == android || "$mode" == all ]]; then
  (cd android && ./gradlew --no-daemon --no-parallel --max-workers=1 '-Dorg.gradle.jvmargs=-Xmx1536m -XX:MaxMetaspaceSize=512m -Dfile.encoding=UTF-8' -Pkotlin.compiler.execution.strategy=in-process :app:testDebugUnitTest :app:assembleDebug)
  (cd android && ./gradlew --no-daemon --no-parallel --max-workers=1 '-Dorg.gradle.jvmargs=-Xmx1536m -XX:MaxMetaspaceSize=512m -Dfile.encoding=UTF-8' -Pkotlin.compiler.execution.strategy=in-process :wear:testDebugUnitTest)
fi
if [[ "$mode" == sql || "$mode" == all ]]; then
  # Existing SQL runner drops/recreates DB: require explicit caller opt-in.
  if [[ "${FLYTRACK_DISPOSABLE_DB:-}" != yes || "${DB:-}" != flytrack_* ]]; then
    echo "SQL checks require FLYTRACK_DISPOSABLE_DB=yes and DB=flytrack_<disposable_name>." >&2
    exit 2
  fi
  bash scripts/test-sql.sh
  bash scripts/test-budget-concurrency.sh
fi
