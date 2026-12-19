#!/bin/zsh
set -eu
umask 077
cd "${0:A:h}"
export PATH="/opt/homebrew/opt/postgresql@16/bin:$PATH"
[[ ! -e pgpath && ! -L pgpath ]] || { echo "Existing pgpath, refusing to replace it" >&2; exit 1; }
base="$HOME/.flightnudge-staging"
mkdir -p -m 700 "$base"
[[ -O "$base" && ! -L "$base" && "$(stat -f %Lp "$base")" == 700 ]]
export PGPORT=54389
PGHOST=$(mktemp -d "$base/pg-apple.XXXXXX")
export PGHOST
initdb -D "$PGHOST/db" -A trust --locale=C -E UTF8
pg_ctl -D "$PGHOST/db" -o "-h '' -p 54389 -k $PGHOST -c shared_buffers=16MB" -l "$PGHOST/db.log" start
trap 'pg_ctl -D "$PGHOST/db" stop -m fast' EXIT
psql -X -h "$PGHOST" -p "$PGPORT" -v ON_ERROR_STOP=1 -d postgres -c 'create role anon; create role authenticated; create role service_role bypassrls;'
set -C
print -r -- "$PGHOST" >pgpath
