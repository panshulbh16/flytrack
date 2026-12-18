# Private iOS billing rehearsal

The staging app opens the FlightNudge Pro paywall directly. It uses a private Supabase Auth guest, a memory-only SwiftData container and the real StoreKit adapter. The guest ID binds each subscription to its buyer. Keep the same staging database and app session through purchase and restore. The normal app entry point, sign-in providers, gifts and flight data are outside this test.

## Build the isolated workspace

Use macOS with Xcode, XcodeGen, PostgreSQL 16, Python 3, Deno, the project’s PostgREST and real Auth fixtures, and a connected Tailscale network with HTTPS available. Use only the Mac and tester phone signed into the same Tailscale identity. The host below must be the Mac's exact Tailscale DNS name.

```sh
export FN_STAGE_HOST="$(tailscale status --json | python3 -c 'import sys,json; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')"
python3 scripts/private-staging/prepare.py
cd .solid-local/private-apple
umask 077
swiftc -j 1 key.swift -o fn-key
./fn-key check
```

Preparation reads the committed Git tree. It refuses to overwrite an existing staging directory. Keep this directory private. The helper stores a separate Apple staging credential in the login Keychain. For a new staging key only, use `./fn-key store "$FN_STAGE_KEY_ID" "$FN_STAGE_ISSUER_ID"` with the original Apple download in Downloads. Verify the Keychain item before removing the temporary download. Never put the private key in Git, an app bundle or a terminal transcript.

## Start the backend

Place the real Auth binary and its migrations under `../tools/auth-v2.199.0/` and PostgREST at `../tools/postgrest-fixture`. Warm the Deno cache for the entitlement function before using cached-only mode. Export FN_STAGE_KEY_ID for the separate sandbox key. On first use, initialize an empty local cluster.

```sh
export PATH="/opt/homebrew/opt/postgresql@16/bin:$PATH"
test ! -e pgpath || exit 1
mktemp -d /tmp/fn-apple.XXXXXX >pgpath
export PGHOST="$(cat pgpath)" PGPORT=54389
initdb -D "$PGHOST/db" -A trust --locale=C -E UTF8
pg_ctl -D "$PGHOST/db" -o "-h '' -p 54389 -k $PGHOST -c shared_buffers=16MB" -l "$PGHOST/db.log" start
psql -X -v ON_ERROR_STOP=1 -d postgres -c 'create role anon; create role authenticated; create role service_role bypassrls;'
pg_ctl -D "$PGHOST/db" stop -m fast
```

Run `zsh private-start.zsh` for each session. The cluster listens only on its owner-private Unix socket. Local identities and grants survive restarts while the temporary cluster exists. The proxy accepts only the serving user's Tailscale identity. It restricts profile reads to the JWT owner, blocks arbitrary database and admin paths, and allows Apple sandbox verification only. Its initial check uses a nonexistent transaction and expects Apple's transaction-not-found response. That check does not prove a successful purchase.

The startup check covers sign-up, token refresh, cross-account denial, entitlement status and logout. From the iPhone, open the staging HTTPS host on port 8443 at /health and confirm a matching iPhone request in private-edge.log. The foreground service is time-limited to approximately two hours. To stop earlier, create an empty file named stop-private in the isolated directory. Check Tailscale Serve status after shutdown. Never enable Funnel.

## TestFlight

Use the generated ios tree, its usual signing inputs and the private URL and anonymous key in PrivateStaging.xcconfig as the final overrides in Config/Secrets.xcconfig. Generate the project and archive with a unique build number and one Xcode job. Export using the generated export.plist with internal testing only. Check every signed bundle and verify the exact private URL, staging anonymous key and absence of production Supabase references or private keys in the IPA before uploading. This build replaces the app on internal testers' devices. Keep it out of App Review.

Wait for Apple's Paid Apps Agreement to become Active. Confirm both India prices from StoreKit, make a sandbox purchase, then relaunch and restore on the same staging guest. Confirm backend verification and the matching Pro profile. A simulated transaction or the catalog price alone cannot establish this.
