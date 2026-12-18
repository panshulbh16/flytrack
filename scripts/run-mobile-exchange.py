#!/usr/bin/env python3
"""Run the mobile exchange regression against an owned real GoTrue gateway.

Start serve-emulator-staging.py with FLYTRACK_LOCAL_EDGE_PORT=54394 and real
Auth first. Pass its printed run directory. Add --hold-sdk to keep the local
issuer available and expose two disposable test credentials in a private file.
The caller supplies DENO as an absolute executable path. Ctrl-C ends the run.
"""
import argparse
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import time

ROOT = Path(__file__).resolve().parent.parent


def encode(data):
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--hold-sdk", action="store_true")
    args = parser.parse_args()
    run = args.directory.resolve()
    if run.parent != ROOT / ".solid-local/emulator-staging":
        parser.error("expected run directory from the local gateway")
    fixture = json.loads((run / "fixture.json").read_text())
    if fixture["auth"] != "real" or not re.fullmatch(r"flytrack_emulator_[0-9a-f]{12}", fixture["db"]):
        parser.error("expected disposable real Auth fixture")
    os.kill(fixture["server_pid"], 0)
    deno = Path(os.environ["DENO"])
    if not deno.is_absolute() or not os.access(deno, os.X_OK):
        parser.error("DENO must be an absolute executable")
    config = (run / "postgrest.conf").read_text()
    secret = re.search(r'^jwt-secret = "([0-9a-f]{64})"$', config, re.M)[1]
    claims = {"role": "service_role", "exp": int(time.time()) + 3600}
    unsigned = encode(b'{"alg":"HS256","typ":"JWT"}') + "." + encode(json.dumps(claims).encode())
    signature = hmac.new(secret.encode(), unsigned.encode(), hashlib.sha256).digest()
    env = {k: os.environ[k] for k in ("HOME", "PATH", "DENO_DIR") if k in os.environ}
    env.update(FLYTRACK_LOCAL_EDGE_PORT="54394", FLYTRACK_LOCAL_EXCHANGE_JWT_SECRET=secret,
               SUPABASE_SERVICE_ROLE_KEY=unsigned + "." + encode(signature))
    permits = []
    if args.hold_sdk:
        sdk_file = run / "sdk-exchange.json"
        env["FLYTRACK_LOCAL_SDK_ACCOUNTS"] = str(sdk_file)
        permits.append("--allow-write=" + str(sdk_file))
    command = [str(deno), "run", "--config=supabase/functions/deno.json", "--cached-only",
               "--allow-net=127.0.0.1", "--allow-read", "--allow-env", *permits,
               "scripts/test-mobile-exchange-http.ts"]
    child = subprocess.Popen(command, cwd=ROOT, env=env, start_new_session=True)
    def stop(*_):
        child.send_signal(signal.SIGTERM)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    return child.wait()


if __name__ == "__main__":
    raise SystemExit(main())
