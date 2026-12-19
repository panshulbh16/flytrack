#!/usr/bin/env python3
"""Owned local PostgreSQL/PostgREST + synthetic or real Supabase Auth for Android E2E.

No remote upstreams, provider calls or cloud resources. Default Auth is synthetic.
Requires the existing private PG cluster and explicit PGHOST/PGPORT/PSQL/PostgREST binary.
Synthetic mode skips the invite-attempt migration. Real Auth uses the full registered schema.
Ctrl-C removes the owned database/roles and stops all owned services.
FLYTRACK_LOCAL_DENO_BINARY additionally enables the production delete-account entrypoint on loopback.
FLYTRACK_REAL_AUTH_BINARY selects the official native Auth binary (no synthetic auth fallback).
"""
import base64
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import signal
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parent.parent


def staging_files():
    # Include the launch upgrade after the baseline, without pulling test SQL into staging.
    script = (ROOT / "scripts/test-sql.sh").read_text()
    groups = re.findall(r"^for f in (.*?); do", script, re.M)
    return [path for group in groups for path in shlex.split(group)
            if path.startswith("supabase/migrations/") or
            path in ("supabase/tests/sql/00_supabase_shim.sql", "supabase/seed.sql")]


def main():
    host, port = os.environ["PGHOST"], os.environ["PGPORT"]
    psql, rest = os.environ["PSQL"], os.environ["FLYTRACK_INVITE_HTTP_BINARY"]
    auth_binary = os.environ.get("FLYTRACK_REAL_AUTH_BINARY")
    deno = os.environ.get("FLYTRACK_LOCAL_DENO_BINARY")
    edge_port = os.environ.get("FLYTRACK_LOCAL_EDGE_PORT")
    if edge_port and (not edge_port.isdecimal() or not 1024 <= int(edge_port) <= 65535 or deno):
        raise SystemExit("Set a dedicated loopback Edge port or use the delete-only Deno fixture")
    edge_routes = {"/functions/v1/" + name for name in (
        "search-route", "search-flight", "sync-entitlement", "parse-ticket", "send-test-push",
        "radar", "ack-push", "terminal-map", "delete-account", "apple-token", "merge-guest",
        "tripit-connect", "tripit-complete", "tripit-disconnect", "tripit-sync", "local-token-exchange",
    )}
    jwt_expiry = int(os.environ.get("FLYTRACK_AUTH_JWT_EXP_SECONDS", "3600"))
    if not 60 <= jwt_expiry <= 3600:
        raise SystemExit("Local Auth token lifetime must be between60 and3600 seconds")
    assert Path(host).is_absolute() and port.isdecimal()
    assert all(Path(p).is_absolute() and Path(p).is_file() for p in (psql, rest))
    if auth_binary:
        assert Path(auth_binary).is_absolute() and Path(auth_binary).is_file()
    env = {k: os.environ[k] for k in ("PGUSER", "PGPASSWORD") if k in os.environ}
    env.update(PGHOST=host, PGPORT=port)
    # Bind before any fixture creation; never reuse someone else's service.
    server = ThreadingHTTPServer(("127.0.0.1", 54391), BaseHTTPRequestHandler)
    import socket
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 54390))
    if auth_binary:
        with socket.socket() as probe:
            probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            probe.bind(("127.0.0.1", 54392))
    if deno:
        with socket.socket() as probe:
            probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            probe.bind(("127.0.0.1", 54393))
    runroot = ROOT / ".solid-local/emulator-staging"
    runroot.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=runroot))
    suffix = secrets.token_hex(6)
    db, role = "flytrack_emulator_" + suffix, "flytrack_emulator_" + suffix
    appuser, owner = str(uuid.uuid4()), str(uuid.uuid4())
    jwtkey, refresh = secrets.token_hex(32), secrets.token_hex(32)
    child = auth_child = function_child = None
    db_created = role_created = False
    auth_role = "flytrack_auth_" + suffix
    auth_role_created = False
    compatibility_postgres_created = False
    events = (run / "http-events.jsonl").open("a", buffering=1)

    def sql(statement, database=db):
        out = subprocess.run([psql, "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-d", database, "-c", statement],
                             env=env, capture_output=True, text=True, check=True, timeout=30)
        return out.stdout.strip()

    def token():
        def enc(value):
            return base64.urlsafe_b64encode(json.dumps(value, separators=(",", ":")).encode()).decode().rstrip("=")
        payload = enc({"alg": "HS256", "typ": "JWT"}) + "." + enc({"sub": appuser,
            "role": "authenticated", "aud": "authenticated", "is_anonymous": True,
            "iat": int(time.time()), "exp": int(time.time()) + 3600})
        return payload + "." + base64.urlsafe_b64encode(hmac.digest(jwtkey.encode(), payload.encode(), "sha256")).decode().rstrip("=")

    user = {"id": appuser, "aud": "authenticated", "role": "authenticated", "email": "",
            "is_anonymous": True, "app_metadata": {"provider": "anonymous", "providers": []},
            "user_metadata": {}, "identities": [], "created_at": "2026-12-11T00:00:00Z"}
    def authorized(header):
        try:
            encoded = header.removeprefix("Bearer ")
            head, claims, signature = encoded.split(".")
            expected = base64.urlsafe_b64encode(hmac.digest(jwtkey.encode(), (head+"."+claims).encode(), "sha256")).decode().rstrip("=")
            payload = json.loads(base64.urlsafe_b64decode(claims + "=" * (-len(claims) % 4)))
            return header.startswith("Bearer ") and hmac.compare_digest(signature, expected) and payload["sub"] == appuser and payload["exp"] > time.time()
        except (AttributeError, ValueError, KeyError):
            return False

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *_):
            return None

    # No inherited proxy or redirect can route a loopback REST call to an external service.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    class Gateway(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def handle_request(self):
            length = int(self.headers.get("content-length", "0"))
            if not 0 <= length <= 1048576:
                self.send_error(413)
                return
            body = self.rfile.read(length) if length else None
            status, headers = 404, {"content-type": "application/json"}
            answer = b'{"error":"local_fixture_route_unavailable"}'
            if self.path == "/__health":
                status, answer = 200, b'{"scope":"local-only"}'
            elif self.path.startswith("/auth/v1/") and auth_binary:
                # Real Auth owns signup, token generation, refresh rotation and logout revocation.
                forwarded = {k: v for k, v in self.headers.items() if k.lower() in
                    ("authorization", "content-type", "apikey", "x-client-info", "x-supabase-api-version")}
                request = urllib.request.Request("http://127.0.0.1:54392/" + self.path[len("/auth/v1/"):],
                                                 data=body, headers=forwarded, method=self.command)
                try:
                    response = opener.open(request, timeout=10)
                except urllib.error.HTTPError as error:
                    response = error
                with response:
                    status, answer = response.status, response.read(1048576)
                    headers = {"content-type": response.headers.get("content-type", "application/json")}
            elif self.path.startswith("/auth/v1/"):
                if self.headers.get("apikey") != "local-staging-anon":
                    status = 401
                elif self.path == "/auth/v1/signup" or self.path == "/auth/v1/token?grant_type=refresh_token":
                    valid = self.path.endswith("signup") or json.loads(body or b"{}").get("refresh_token") == refresh
                    status = 200 if valid else 401
                    if valid:
                        answer = json.dumps({"access_token": token(), "refresh_token": refresh, "token_type": "bearer",
                            "expires_in": 3600, "expires_at": int(time.time())+3600, "user": user}).encode()
                elif self.path == "/auth/v1/user" and authorized(self.headers.get("authorization")):
                    status, answer = 200, json.dumps(user).encode()
                elif self.path.startswith("/auth/v1/logout"):
                    status, answer = 204, b""
            elif ((edge_port and self.path.partition("?")[0] in edge_routes) or
                  (self.path == "/functions/v1/delete-account" and function_child)):
                target = f"http://127.0.0.1:{edge_port}{self.path}" if edge_port else "http://127.0.0.1:54393/"
                request = urllib.request.Request(target, data=body,
                    headers={k:v for k,v in self.headers.items() if k.lower() in ("authorization","content-type","apikey")}, method=self.command)
                try:
                    response = opener.open(request, timeout=30)
                except urllib.error.HTTPError as error:
                    response = error
                with response:
                    status, answer = response.status, response.read(1048576)
                if self.path.partition("?")[0] == "/functions/v1/local-token-exchange":
                    headers["cache-control"] = "no-store"
            elif self.path.startswith("/rest/v1/") and (run / "deny-rest").is_file():
                # Local fault injection: a successful sync must not hide stale-cache recovery bugs.
                status, answer = 503, b'{"error":"local_test_rest_unavailable"}'
            elif self.path.startswith("/rest/v1/"):
                # Fixed authority; path can never become a remote URL. Never forward a redirect.
                forwarded = {k: v for k, v in self.headers.items() if k.lower() in
                    ("authorization", "content-type", "prefer", "accept", "range", "range-unit")}
                request = urllib.request.Request("http://127.0.0.1:54390/" + self.path[len("/rest/v1/"):],
                                                 data=body, headers=forwarded, method=self.command)
                try:
                    response = opener.open(request, timeout=10)
                except urllib.error.HTTPError as error:
                    response = error
                with response:
                    status, answer = response.status, response.read(1048576)
                    headers = {k: v for k, v in response.headers.items() if k.lower() in
                               ("content-type", "retry-after", "content-range", "preference-applied")}
            event = {"method": self.command, "path": self.path, "status": status,
                     "prefer": self.headers.get_all("Prefer", []), "time_unix_ms": int(time.time()*1000)}
            if self.path == "/functions/v1/local-token-exchange" and status == 200:
                # Expose only the disposable token expiry to the suspended-process regression.
                encoded = json.loads(answer)["access_token"].split(".")[1]
                claims = json.loads(base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)))
                event["exchange_exp"] = claims["exp"]
            if auth_binary and self.path.startswith("/auth/v1/") and status == 200:
                decoded = json.loads(answer)
                if isinstance(decoded, dict) and isinstance(decoded.get("access_token"), str):
                    # Record only public claims for timing reconciliation, never session credentials.
                    encoded = decoded["access_token"].split(".")[1]
                    claims = json.loads(base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)))
                    event.update({key: claims.get(key) for key in ("sub", "session_id", "iat", "exp")})
            events.write(json.dumps(event) + "\n")
            self.send_response(status)
            for key, value in headers.items():
                self.send_header(key, value)
            self.send_header("content-length", str(len(answer)))
            self.end_headers()
            self.wfile.write(answer)

        do_GET = do_POST = do_PATCH = do_DELETE = handle_request

    def stop(*_):
        raise KeyboardInterrupt()
    signal.signal(signal.SIGTERM, stop)

    try:
        sql('create database "' + db + '"', "postgres")
        db_created = True
        files = staging_files()
        if auth_binary:
            # Upstream Auth migrations grant SELECT to the standard Supabase postgres role.
            # Plain initdb under macOS can omit that role. Own only a new NOLOGIN compatibility role.
            if sql("select count(*) from pg_roles where rolname='postgres'", "postgres") == "0":
                sql("create role postgres noinherit nologin", "postgres")
                compatibility_postgres_created = True
            sql(f"create role {auth_role} noinherit login; create schema auth authorization {auth_role}; alter role {auth_role} set search_path=auth;")
            auth_role_created = True
            from urllib.parse import quote
            auth_env = {"GOMAXPROCS": "1", "GOMEMLIMIT": "256MiB",
                "GOTRUE_DB_DRIVER": "postgres",
                "DATABASE_URL": f"postgresql://{auth_role}@/{db}?host={quote(host,safe='')}&port={port}",
                "DB_NAMESPACE": "auth", "GOTRUE_DB_MAX_POOL_SIZE": "2", "GOTRUE_DB_MAX_IDLE_POOL_SIZE": "1",
                "GOTRUE_DB_MIGRATIONS_PATH": str(Path(auth_binary).parent / "migrations"),
                "GOTRUE_SITE_URL": "http://127.0.0.1:54391", "API_EXTERNAL_URL": "http://127.0.0.1:54391/auth/v1",
                "GOTRUE_API_HOST": "127.0.0.1", "PORT": "54392", "GOTRUE_API_PORT": "54392",
                "GOTRUE_JWT_SECRET": jwtkey, "GOTRUE_JWT_EXP": str(jwt_expiry), "GOTRUE_JWT_AUD": "authenticated",
                "GOTRUE_JWT_DEFAULT_GROUP_NAME": "authenticated", "GOTRUE_JWT_ADMIN_ROLES": "service_role",
                "GOTRUE_EXTERNAL_ANONYMOUS_USERS_ENABLED": "true", "GOTRUE_EXTERNAL_EMAIL_ENABLED": "false",
                "GOTRUE_EXTERNAL_PHONE_ENABLED": "false", "GOTRUE_LOG_LEVEL": "warn"}
            with (run / "auth-migrations.log").open("w") as log:
                subprocess.run([auth_binary, "migrate"], cwd=run, env=auth_env, stdout=log,
                               stderr=subprocess.STDOUT, check=True, timeout=60)
            # These are API privileges/defaults, not a mock auth table or mock auth functions.
            sql("grant usage on schema auth,public to anon,authenticated,service_role; "
                "grant execute on function auth.uid() to anon,authenticated,service_role; "
                "alter default privileges in schema public grant all on tables to anon,authenticated,service_role; "
                "alter default privileges in schema public grant all on functions to anon,authenticated,service_role; "
                "alter default privileges in schema public grant all on sequences to anon,authenticated,service_role;")
            files = [p for p in files if not p.endswith("00_supabase_shim.sql")]
        with (run / "baseline.log").open("w") as log:
            subprocess.run([psql, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-d", db,
                *[arg for path in files if auth_binary or not path.endswith("53_invite_attempts.sql") for arg in ("-f", path)]],
                cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=60)
        if not auth_binary:
            sql(f"insert into auth.users(id) values('{appuser}'),('{owner}'); "
            f"update public.profiles set display_name='Local Captain',plan='pro',pro_until=null where id='{owner}'; "
            f"insert into public.friend_invites(code,user_id) values('EMUR2345','{owner}'); "
            f"insert into public.families(owner_id) values('{owner}'); "
            f"insert into public.family_invites(code,family_id) select 'FAMY2345',id from public.families where owner_id='{owner}';")
        sql(f"create role {role} noinherit login; grant anon,authenticated,service_role to {role};")
        role_created = True
        from urllib.parse import quote
        conf = run / "postgrest.conf"
        conf.write_text(f'db-uri = "postgresql://{role}@/{db}?host={quote(host,safe="")}&port={port}"\n'
                        f'db-schemas = "public"\ndb-anon-role = "anon"\njwt-secret = "{jwtkey}"\n'
                        'server-host = "127.0.0.1"\nserver-port = 54390\ndb-pool = 2\ndb-tx-end = "commit"\n')
        conf.chmod(0o600)
        with (run / "postgrest.log").open("w") as log:
            child = subprocess.Popen([rest, str(conf)], env={"GHCRTS": "-N1 -M256m"}, stdout=log, stderr=log)
        for attempt in range(60):
            if child.poll() is not None:
                raise RuntimeError("Owned PostgREST exited")
            try:
                with opener.open(urllib.request.Request("http://127.0.0.1:54390/", headers={"Authorization": "Bearer " + token()}), timeout=.3):
                    break
            except (OSError, urllib.error.URLError):
                time.sleep(.1)
        else:
            raise RuntimeError("Owned PostgREST readiness timed out")
        if auth_binary:
            with (run / "auth-service.log").open("w") as log:
                auth_child = subprocess.Popen([auth_binary, "serve"], cwd=run, env=auth_env, stdout=log, stderr=log)
            for attempt in range(60):
                if auth_child.poll() is not None:
                    raise RuntimeError("Owned real Auth service exited; inspect private log")
                try:
                    with opener.open("http://127.0.0.1:54392/health", timeout=.3):
                        break
                except (OSError, urllib.error.URLError):
                    time.sleep(.1)
            else:
                raise RuntimeError("Owned real Auth readiness timed out")
        if deno:
            assert auth_binary and Path(deno).is_absolute() and Path(deno).is_file()
            def service_token():
                enc=lambda v: base64.urlsafe_b64encode(json.dumps(v,separators=(",",":")).encode()).decode().rstrip("=")
                data=enc({"alg":"HS256","typ":"JWT"})+"."+enc({"role":"service_role","exp":int(time.time())+3600})
                return data+"."+base64.urlsafe_b64encode(hmac.digest(jwtkey.encode(),data.encode(),"sha256")).decode().rstrip("=")
            function_env={k:os.environ[k] for k in ("HOME","PATH","DENO_DIR") if k in os.environ}
            function_env.update(SUPABASE_URL="http://127.0.0.1:54391",SUPABASE_ANON_KEY="local-staging-anon",
                SUPABASE_SERVICE_ROLE_KEY=service_token(),FLYTRACK_LOCAL_NONCE=secrets.token_hex(24))
            with (run / "delete-function.log").open("w") as log:
                function_child=subprocess.Popen([deno,"run","--cached-only","--node-modules-dir=none","--config",str(ROOT/"supabase/functions/deno.json"),"--allow-read", "--allow-env",
                    "--allow-net=127.0.0.1:54391,127.0.0.1:54393", str(ROOT/"scripts/serve-local-delete.ts")],
                    cwd=ROOT/"supabase/functions",env=function_env,stdout=log,stderr=log)
            for attempt in range(100):
                if function_child.poll() is not None: raise RuntimeError("Local delete function exited; inspect private log")
                try:
                    with opener.open("http://127.0.0.1:54393/__owned_health",timeout=.3) as response:
                        assert response.read().decode()==function_env["FLYTRACK_LOCAL_NONCE"]
                    assert function_child.poll() is None
                except urllib.error.HTTPError: raise RuntimeError("Unexpected local function listener")
                except (OSError,urllib.error.URLError): time.sleep(.1)
                else: break
            else: raise RuntimeError("Local delete function readiness timed out")
        (run / "fixture.json").write_text(json.dumps({"db": db,
            "app_user": None if auth_binary else appuser, "owner": None if auth_binary else owner,
            "friend_code": "EMUR2345", "family_code": "FAMY2345", "initial_schema": 53 if auth_binary else 52,
            "auth": "real" if auth_binary else "synthetic", "server_pid": os.getpid(),
            "jwt_expiry_seconds": jwt_expiry if auth_binary else 3600}, indent=2))
        server.RequestHandlerClass = Gateway
        print("READY " + str(run), flush=True)
        server.serve_forever(poll_interval=.2)
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        for owned in (function_child, child, auth_child):
            if owned:
                owned.terminate()
                try:
                    owned.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    owned.kill()
                    owned.wait()
        try:
            if db_created:
                sql('drop database "' + db + '"', "postgres")
        finally:
            try:
                if role_created:
                    sql('drop role "' + role + '"', "postgres")
            finally:
                try:
                    if auth_role_created:
                        sql('drop role "' + auth_role + '"', "postgres")
                finally:
                    try:
                        if compatibility_postgres_created:
                            sql("drop role postgres", "postgres")
                    finally:
                        events.close()
        print("Owned emulator fixture stopped and removed", flush=True)


if __name__ == "__main__":
    main()
