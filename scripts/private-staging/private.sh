#!/bin/zsh
set -eu
umask 077
cd "${0:A:h}"
export S="$PWD/.." N="$PWD"
export PATH="/opt/homebrew/opt/postgresql@16/bin:$PATH"
export PGHOST=$(cat pgpath) PGPORT=54389 PSQL=$(which psql) FLYTRACK_INVITE_HTTP_BINARY="$S/tools/postgrest-fixture" FLYTRACK_REAL_AUTH_BINARY="$S/tools/auth-v2.199.0/auth" FLYTRACK_LOCAL_EDGE_PORT=54394
[[ ( "$PGHOST" == /tmp/fn-apple.* || "$PGHOST" == "$HOME/.flightnudge-staging/pg-apple."* ) &&
   -O "$PGHOST" && ! -L "$PGHOST" && "$(stat -f %Lp "$PGHOST")" == 700 &&
   -d "$PGHOST/db" && ! -L "$PGHOST/db" ]]
pg_ctl -D "$PGHOST/db" -o "-h '' -p 54389 -k $PGHOST -c shared_buffers=16MB" -l "$PGHOST/db.log" start
cleanup(){ if [[ -n "${gateway:-}" ]];then kill "$gateway" 2>/dev/null || true;wait "$gateway" || true;fi;pg_ctl -D "$PGHOST/db" stop -m fast; }
trap cleanup EXIT
: >gw.log
python3 scripts/private-gateway.py >gw.log 2>&1 &
gateway=$!
for i in {1..300};do grep -q '^READY ' gw.log && break; kill -0 "$gateway";sleep .2;done
export RUN=$(awk '/^READY/{print $2}' gw.log)
[[ -f "$RUN/fixture.json" ]]
python3 private.py >private-edge.log 2>&1 &
edge=$!
finish(){ kill "$edge" 2>/dev/null || true; wait "$edge" || true;cleanup; }
trap finish EXIT
for i in {1..60};do grep -q 'Listening on' private-edge.log && break;kill -0 "$edge";sleep .2;done
kill -0 "$edge"
echo READY
for i in {1..720};do [[ ! -e stop-private ]] || break;kill -0 "$edge";kill -0 "$gateway";sleep 10;done
