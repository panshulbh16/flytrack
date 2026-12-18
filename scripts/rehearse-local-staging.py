#!/usr/bin/env python3
"""Local-only rollout rehearsal. Requires an already-running private PostgreSQL fixture.

Required: PGHOST (absolute Unix socket), PGPORT, PSQL (absolute binary),
FLYTRACK_INVITE_HTTP_BINARY (absolute PostgREST binary), JAVA_HOME, ANDROID_HOME.
Owns a fresh random database only; creates no cloud resources. Heavy steps are serial.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import signal
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent


def run_owned(args, *, cwd, env, stdout, timeout):
    """Stop the entire owned process group on failure, timeout, or interruption."""
    child = subprocess.Popen(args, cwd=cwd, env=env, stdout=stdout,
                             stderr=subprocess.STDOUT, start_new_session=True)
    try:
        status = child.wait(timeout=timeout)
        if status:
            raise subprocess.CalledProcessError(status, args)
    except BaseException:
        try:
            os.killpg(child.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        # A parent can exit before its descendants: also kill survivors in the owned group.
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait()
        raise


def main():
    host = os.environ["PGHOST"]
    port = os.environ["PGPORT"]
    psql = os.environ["PSQL"]
    rest = os.environ["FLYTRACK_INVITE_HTTP_BINARY"]
    if not Path(host).is_absolute() or not port.isdecimal():
        raise SystemExit("An explicit private local Unix socket and numeric port are required")
    if not all(Path(p).is_absolute() and Path(p).is_file() for p in (psql, rest)):
        raise SystemExit("Absolute existing psql and PostgREST binaries are required")
    # Never inherit libpq service/routing overrides, Supabase tokens, or remote target variables.
    allowed = ("PATH", "HOME", "TMPDIR", "JAVA_HOME", "ANDROID_HOME", "PGUSER", "PGPASSWORD")
    env = {k: os.environ[k] for k in allowed if k in os.environ}
    env.update(PGHOST=host, PGPORT=port)
    root = ROOT / ".solid-local" / "local-staging"
    root.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=root))
    key = secrets.token_hex(32)
    keyfile = run / "worker-signing-key"
    with open(keyfile, "x", opener=lambda path, flags: os.open(path, flags, 0o600)) as f:
        f.write(key + "\n")
    fingerprint = hashlib.sha256(key.encode()).hexdigest()
    database = "flytrack_local_staging_" + secrets.token_hex(6)
    artifact = run / "android-requests.json"

    def command(args, name, cwd=ROOT, extra=None):
        with (run / (name + ".log")).open("w") as log:
            run_owned(args, cwd=cwd, env={**env, **(extra or {})}, stdout=log, timeout=900)
        print(name + ": PASS", flush=True)

    def sql(statement, db="postgres"):
        subprocess.run([psql, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-d", db, "-c", statement],
                       env=env, cwd=ROOT, check=True, stdout=subprocess.DEVNULL, timeout=30)

    created = False
    try:
        command(["./gradlew", "--no-daemon", "--no-parallel", "--max-workers=1",
                 "-Dorg.gradle.jvmargs=-Xmx1536m -XX:MaxMetaspaceSize=512m -Dfile.encoding=UTF-8",
                 "-Pkotlin.compiler.execution.strategy=in-process", ":app:testDebugUnitTest",
                 "--tests", "app.flytrack.data.remote.InviteRpcPreferencesTest", "--rerun"],
                "android-sdk", ROOT / "android", {"FLYTRACK_ANDROID_REQUEST_FIXTURE": str(artifact)})
        sql('create database "' + database + '"')
        created = True
        # Use the registered migration order; stop before53 for the Android-first baseline.
        script = (ROOT / "scripts/test-sql.sh").read_text()
        files = shlex.split(re.search(r"for f in (.*?); do", script, re.S).group(1))
        baseline = [p for p in files if not p.endswith("53_invite_attempts.sql")]
        assert len(files) == len(baseline) + 1
        command([psql, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-d", database,
                 *[arg for path in baseline for arg in ("-f", path)]], "baseline-through52")
        common = {"FLYTRACK_DISPOSABLE_DB": "yes"}
        command(["npx", "--no-install", "deno", "test", "--cached-only", "-A", "tests/invite-http.test.ts"],
                "android-first-rest", ROOT / "supabase/functions", {**common,
                    "FLYTRACK_ANDROID_REQUEST_FIXTURE": str(artifact),
                    "FLYTRACK_INVITE_HTTP_DB": database, "FLYTRACK_INVITE_HTTP_HOST": host,
                    "FLYTRACK_INVITE_HTTP_PGPORT": port, "FLYTRACK_INVITE_HTTP_PSQL": psql,
                    "FLYTRACK_INVITE_HTTP_BINARY": rest})
        command(["npx", "--no-install", "deno", "test", "--cached-only", "-A", "tests/email-admission-sql.test.ts"],
                "fresh-key-loopback", ROOT / "supabase/functions", {**common,
                    "FLYTRACK_LOCAL_SIGNING_KEY_FILE": str(keyfile),
                    "FLYTRACK_EMAIL_ADMISSION_DB": database, "FLYTRACK_EMAIL_ADMISSION_HOST": host,
                    "FLYTRACK_EMAIL_ADMISSION_PORT": port, "FLYTRACK_EMAIL_ADMISSION_PSQL": psql})
        (run / "result.json").write_text(json.dumps({"status": "passed", "key_sha256": fingerprint,
            "database": database, "scope": "local SDK request replay + REST + signed HTTP/SQL"}, indent=2) + "\n")
    finally:
        if created:
            sql('drop database "' + database + '"')
        print("Evidence directory: " + str(run), flush=True)


if __name__ == "__main__":
    main()
