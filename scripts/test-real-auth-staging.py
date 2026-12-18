#!/usr/bin/env python3
"""Sequential installed-app real Auth tests + SQL reconciliation. No builds or cloud calls.

Start serve-emulator-staging.py in real Auth mode and the owned emulator-5556 first.
Pass its printed directory; requires absolute ADB/PSQL, private PGHOST/PGPORT.
Installs only localStaging APKs and clears only that separate app package.
Append `expiry` after the evidence directory to test60-second timers and transport recovery.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid
import base64
import hmac
import http.client
import hashlib

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = "com.flightnudge.app.localstaging"


def validate_expiry_schedule(evidence, events):
    """Use real server timestamps to distinguish expiry scheduling from incidental early refresh."""
    signup = next(e for e in events if e["path"] == "/auth/v1/signup" and e["status"] == 200)
    renewed = next(e for e in events if e["path"] == "/auth/v1/token?grant_type=refresh_token" and e["status"] == 200)
    assert signup["exp"] - signup["iat"] == 60
    elapsed = renewed["time_unix_ms"] - signup["iat"] * 1000
    assert 46_000 <= elapsed < 60_000, "Expected the default SDK's80%-of-lifetime refresh schedule"
    assert renewed["exp"] > signup["exp"]
    assert evidence["online_after_expiry_checked_at_ms"] > signup["exp"] * 1000
    return elapsed


def main():
    run = Path(sys.argv[1]).resolve()
    assert run.is_relative_to(ROOT / ".solid-local/emulator-staging")
    fixture = json.loads((run / "fixture.json").read_text())
    assert fixture["auth"] == "real"
    mode = sys.argv[2] if len(sys.argv) == 3 else "default"
    assert len(sys.argv) in (2,3) and mode in ("default","expiry","revoke","delete")
    expiry = mode == "expiry"
    if expiry or mode in ("revoke","delete"):
        assert fixture["jwt_expiry_seconds"] == 60
    db = fixture["db"]
    assert re.fullmatch(r"flytrack_emulator_[0-9a-f]{12}", db)
    host, port, psql, adb = (os.environ[k] for k in ("PGHOST", "PGPORT", "PSQL", "ADB"))
    assert Path(host).is_absolute() and port.isdecimal()
    assert all(Path(p).is_absolute() for p in (psql, adb))
    adb_env = {k: os.environ[k] for k in ("PATH", "HOME", "TMPDIR") if k in os.environ}
    pg_env = {k: os.environ[k] for k in ("PGUSER", "PGPASSWORD") if k in os.environ}

    def device(*args):
        return subprocess.check_output([adb, "-s", "emulator-5556", *args], env=adb_env, timeout=90)

    def sql(statement):
        return subprocess.check_output([psql, "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-h", host,
            "-p", port, "-d", db, "-c", statement], env=pg_env, timeout=30).decode().strip()

    assert device("shell", "getprop", "ro.kernel.qemu").strip() == b"1"
    assert device("shell", "getprop", "sys.boot_completed").strip() == b"1"
    assert sql("select count(*) from auth.users") == "0", "Start a fresh owned real Auth database"
    if mode in ("revoke","delete"):
        (run / "deny-rest").touch()
    device("reverse", "tcp:54391", "tcp:54391")
    def install_exact(apk, package):
        installed=subprocess.run([adb,"-s","emulator-5556","shell","pm","path",package],
            env=adb_env,capture_output=True,text=True,timeout=5)
        match=re.fullmatch(r"package:(/data/app/[A-Za-z0-9_./~+=-]+/base\.apk)",installed.stdout.strip())
        if match:
            remote=device("shell","sha256sum",match.group(1)).decode().split()[0]
            with apk.open("rb") as source:
                if hashlib.file_digest(source,"sha256").hexdigest()==remote:return
        device("install","-r",str(apk))
    install_exact(ROOT / "android/app/build/outputs/apk/localStaging/app-localStaging.apk",PACKAGE)
    install_exact(ROOT / "android/app/build/outputs/apk/androidTest/localStaging/app-localStaging-androidTest.apk",PACKAGE+".test")
    device("shell", "pm", "clear", PACKAGE)

    network_events = []

    def test(method, phase, test_class="LocalRealAuthTest", invalidation_case=None):
        logfile = run / ("real-auth-" + phase + ".log")
        args = [adb, "-s", "emulator-5556", "shell", "am", "instrument", "-w", "-r", "-e", "authPhase", phase, "-e", "class",
                "app.flytrack.staging." + test_class + "#" + method, PACKAGE + ".test/androidx.test.runner.AndroidJUnitRunner"]
        if invalidation_case:
            args[-1:-1] = ["-e","invalidationCase",invalidation_case]
        with logfile.open("wb") as log:
            child = subprocess.Popen(args, env=adb_env, stdout=log, stderr=subprocess.STDOUT)
            deadline, handled = time.monotonic() + 200, set()
            try:
                while child.poll() is None:
                    if time.monotonic() > deadline:
                        raise TimeoutError("Installed-app Auth phase timed out")
                    if phase == "expiry-offline":
                        probe = subprocess.run([adb, "-s", "emulator-5556", "exec-out", "run-as", PACKAGE, "cat",
                            "files/auth-expiry-signal.json"], env=adb_env, capture_output=True, timeout=5)
                        try:
                            state = json.loads(probe.stdout) if probe.returncode == 0 else {}
                        except json.JSONDecodeError:
                            state = {}  # The app is replacing a tiny marker file; read its next complete version.
                        wanted = state.get("phase")
                        if wanted in ("disconnect", "reconnect") and wanted not in handled:
                            if wanted == "disconnect":
                                device("reverse", "--remove", "tcp:54391")
                                marker = "disconnected"
                            else:
                                device("reverse", "tcp:54391", "tcp:54391")
                                marker = "reconnected"
                            network_events.append({"phase": marker, "time_unix_ms": int(time.time()*1000)})
                            device("shell", "run-as", PACKAGE, "touch", "files/auth-expiry-" + marker)
                            handled.add(wanted)
                    if invalidation_case == "delete" and "delete" not in handled:
                        probe = subprocess.run([adb,"-s","emulator-5556","exec-out","run-as",PACKAGE,"cat",
                            "files/auth-invalidation-signal.json"],env=adb_env,capture_output=True,timeout=5)
                        try:
                            state = json.loads(probe.stdout) if probe.returncode==0 else {}
                        except json.JSONDecodeError:
                            state = {}
                        if state.get("action")=="delete":
                            user=str(uuid.UUID(state["user"]))
                            assert sql(f"select count(*) from auth.users where id='{user}' and is_anonymous") == "1"
                            assert sql("select count(*) from auth.users") == "1", "Admin action is limited to this run's sole anonymous user"
                            conf=run/"postgrest.conf"
                            assert conf.stat().st_mode & 0o777 == 0o600
                            key=re.search(r'^jwt-secret = "([0-9a-f]{64})"$',conf.read_text(),re.M).group(1)
                            encode=lambda x:base64.urlsafe_b64encode(json.dumps(x,separators=(",",":")).encode()).decode().rstrip("=")
                            raw=encode({"alg":"HS256","typ":"JWT"})+"."+encode({"role":"service_role","aud":"authenticated","iat":int(time.time()),"exp":int(time.time())+300})
                            admin=raw+"."+base64.urlsafe_b64encode(hmac.digest(key.encode(),raw.encode(),"sha256")).decode().rstrip("=")
                            conn=http.client.HTTPConnection("127.0.0.1",54392,timeout=10)
                            try:
                                conn.request("DELETE","/admin/users/"+user,body='{"should_soft_delete":false}',
                                    headers={"Authorization":"Bearer "+admin,"Content-Type":"application/json"})
                                response=conn.getresponse();response.read()
                                assert response.status==200,"Owned local Auth admin deletion failed"
                            finally:conn.close()
                            (run/"admin-action.json").write_text(json.dumps({"action":"delete","user":user,"status":200})+"\n")
                            device("shell","run-as",PACKAGE,"touch","files/auth-invalidation-deleted")
                            handled.add("delete")
                    time.sleep(.5)
                child.wait()
            except BaseException:
                child.kill(); child.wait()
                device("shell", "am", "force-stop", PACKAGE)
                raise
            finally:
                if phase == "expiry-offline":
                    device("reverse", "tcp:54391", "tcp:54391")
        output = logfile.read_bytes()
        # adb itself exits0 even when AndroidJUnitRunner reports test failures.
        assert b"OK (1 test)" in output and b"FAILURES" not in output, "Instrumentation failed; inspect private phase log"
        print("Installed app real Auth " + phase + ": PASS", flush=True)

    if mode in ("revoke","delete"):
        try:
            test("invalidatedSessionRecoversWithoutPreviousAccountData","invalidation-"+mode,"LocalAuthInvalidationTest",mode)
        finally:
            captured=subprocess.run([adb,"-s","emulator-5556","exec-out","run-as",PACKAGE,"cat",
                "files/auth-invalidation-result.json"],env=adb_env,capture_output=True,timeout=5)
            if captured.returncode==0:(run/"auth-invalidation-observation.json").write_bytes(captured.stdout)
        evidence=json.loads((run/"auth-invalidation-observation.json").read_text())
        old,new=(str(uuid.UUID(evidence[k])) for k in ("old_user","new_user"))
        assert old!=new and evidence["cached_markers_before"]==4 and evidence["cached_markers_after"]==0
        assert sql(f"select count(*) from auth.users where id='{old}'") == ("0" if mode=="delete" else "1")
        assert sql(f"select count(*) from auth.sessions where user_id='{old}'") == "0"
        assert sql(f"select count(*) from auth.refresh_tokens where user_id='{old}' and not revoked") == "0"
        assert sql(f"select count(*) from auth.sessions where user_id='{new}'") == "1"
        assert sql(f"select count(*) from auth.refresh_tokens where user_id='{new}' and not revoked") == "1"
        events=[json.loads(s) for s in (run/"http-events.jsonl").read_text().splitlines()]
        assert sum(e["path"]=="/auth/v1/signup" and e["status"]==200 for e in events)==2
        assert any(e["path"].startswith("/auth/v1/token") and e["status"] in (400,401) for e in events)
        assert all(e["status"]==503 for e in events if e["path"].startswith("/rest/v1/"))
        evidence.update(status="passed",old_user_exists=mode=="revoke",old_sessions=0,new_sessions=1,rest_sync_disabled=True)
        (run/"auth-invalidation-result.json").write_text(json.dumps(evidence,indent=2)+"\n")
        print("Invalidation cache/server reconciliation: PASS",flush=True)
        return

    if expiry:
        test("scheduledRefreshSurvivesOriginalExpiry", "expiry-online", "LocalAuthExpiryTest")
        device("shell", "am", "force-stop", PACKAGE)
        test("expiredSessionRecoversAutomaticallyAfterTransportReturns", "expiry-offline", "LocalAuthExpiryTest")
        evidence = json.loads(device("exec-out", "run-as", PACKAGE, "cat", "files/auth-expiry-result.json"))
        assert evidence["status"] == "passed" and evidence["offline_automatic_recovery"]
        user = str(uuid.UUID(evidence["user"]))
        assert sql("select count(*) from auth.users") == "1"
        assert sql(f"select count(*) from auth.sessions where user_id='{user}'") == "1"
        assert sql(f"select count(*) from auth.refresh_tokens where user_id='{user}' and not revoked") == "1"
        events = [json.loads(line) for line in (run / "http-events.jsonl").read_text().splitlines()]
        assert len([e for e in events if e["path"] == "/auth/v1/signup" and e["status"] == 200]) == 1
        refreshes = [e for e in events if e["path"] == "/auth/v1/token?grant_type=refresh_token" and e["status"] == 200]
        assert len(refreshes) >= 2
        evidence["server_first_refresh_after_iat_ms"] = validate_expiry_schedule(evidence, events)
        assert all(e["sub"] == user and e["session_id"] == evidence["session_id"] for e in refreshes)
        assert len(network_events) == 2
        cut, restored = (e["time_unix_ms"] for e in network_events)
        assert cut < evidence["offline_original_expiry_ms"] < restored
        assert evidence["offline_original_expiry_ms"] < evidence["refresh_failure_at_ms"] <= evidence["reconnected_at_ms"] <= evidence["automatically_recovered_at_ms"]
        assert not any(cut <= e["time_unix_ms"] < restored for e in refreshes)
        assert any(e["time_unix_ms"] >= restored and e["iat"]*1000 > evidence["offline_original_expiry_ms"] for e in refreshes)
        evidence["network_actions"] = network_events
        evidence["server_users"] = evidence["server_sessions"] = evidence["server_active_refresh_tokens"] = 1
        (run / "auth-expiry-result.json").write_text(json.dumps(evidence, indent=2) + "\n")
        print("Expiry and offline automatic recovery SQL/timing reconciliation: PASS", flush=True)
        return

    test("anonymousLoginRefreshLogoutAndNewGuest", "flow")
    device("shell", "am", "force-stop", PACKAGE)
    test("restoresReplacementGuestAfterProcessRestart", "restore")
    evidence = json.loads(device("exec-out", "run-as", PACKAGE, "cat", "files/real-auth-e2e.json"))
    assert evidence["status"] == "passed" and evidence["process_restart_restored"] is True
    assert evidence["flow_pid"] != evidence["restore_pid"]
    user_a, user_b = (str(uuid.UUID(evidence[k])) for k in ("user_a", "user_b"))
    assert user_a != user_b
    states = []
    for user, expected_sessions in ((user_a, 0), (user_b, 1)):
        state = json.loads(sql(f"select json_build_object('user_exists',exists(select 1 from auth.users where id='{user}' and is_anonymous),"
            f"'sessions',(select count(*) from auth.sessions where user_id='{user}'),"
            f"'active_refresh_tokens',(select count(*) from auth.refresh_tokens where user_id='{user}' and not revoked),"
            f"'profile_exists',exists(select 1 from public.profiles where id='{user}'))"))
        assert state["user_exists"] and state["profile_exists"]
        assert state["sessions"] == state["active_refresh_tokens"] == expected_sessions
        states.append(state)
    assert sql("select count(*) from auth.users") == "2"
    events = [json.loads(line) for line in (run / "http-events.jsonl").read_text().splitlines()]
    assert len([e for e in events if e["path"] == "/auth/v1/signup" and e["status"] == 200]) == 2
    assert any(e["path"].startswith("/auth/v1/logout") and e["status"] == 204 for e in events)
    evidence["server_state_a"], evidence["server_state_b"] = states
    evidence["auth_schema_migrations"] = int(sql("select count(*) from auth.schema_migrations"))
    (run / "real-auth-result.json").write_text(json.dumps(evidence, indent=2) + "\n")
    print("Real Auth SQL sessions/revocation/profile reconciliation: PASS", flush=True)
    print("Evidence: " + str(run / "real-auth-result.json"), flush=True)


if __name__ == "__main__":
    main()
