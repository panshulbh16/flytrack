#!/usr/bin/env python3
"""Normal-app forced-Doze and expired-token cold-start tests; no active instrumentation.

Requires a fresh real Auth60-second fixture, the bounded emulator-5556, and a localStaging APK.
Explicit ADB/PSQL/PGHOST/PGPORT are required. No cloud, build, global AVD wipe or token dumps.
"""
import json
import http.client
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = "com.flightnudge.app.localstaging"


def restore_emulator(device):
    failures = []
    for args in (("shell", "dumpsys", "deviceidle", "unforce"), ("shell", "dumpsys", "battery", "reset"),
                 ("shell", "input", "keyevent", "KEYCODE_WAKEUP"), ("reverse", "tcp:54391", "tcp:54391")):
        try:
            device(*args)
        except Exception as failure:
            failures.append(type(failure).__name__)
    if failures:
        raise RuntimeError("Owned emulator cleanup failed: " + ",".join(failures))


def main():
    run = Path(sys.argv[1]).resolve()
    assert run.is_relative_to(ROOT / ".solid-local/emulator-staging")
    fixture = json.loads((run / "fixture.json").read_text())
    assert fixture["auth"] == "real" and fixture["jwt_expiry_seconds"] == 60
    doze_only = len(sys.argv) == 3 and sys.argv[2] == "doze-only"
    assert len(sys.argv) == 2 or doze_only
    db = fixture["db"]
    assert re.fullmatch(r"flytrack_emulator_[0-9a-f]{12}", db)
    host, port, psql, adb = (os.environ[k] for k in ("PGHOST", "PGPORT", "PSQL", "ADB"))
    assert Path(host).is_absolute() and port.isdecimal()
    assert all(Path(p).is_absolute() for p in (psql, adb))
    adb_env = {k: os.environ[k] for k in ("PATH", "HOME", "TMPDIR") if k in os.environ}
    pg_env = {k: os.environ[k] for k in ("PGUSER", "PGPASSWORD") if k in os.environ}
    checkpoints, checks = [], []

    def device(*args):
        return subprocess.check_output([adb, "-s", "emulator-5556", *args], env=adb_env, timeout=30).decode().strip()

    def sql(statement):
        return subprocess.check_output([psql, "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-h", host,
            "-p", port, "-d", db, "-c", statement], env=pg_env, timeout=30).decode().strip()

    def pid():
        p = subprocess.run([adb, "-s", "emulator-5556", "shell", "pidof", PACKAGE],
                           env=adb_env, capture_output=True, text=True, timeout=5)
        return p.stdout.strip() if p.returncode == 0 else ""

    def probe():
        assert pid(), "Never start a stopped process with a diagnostic broadcast"
        nonce = uuid.uuid4().hex
        device("shell", "am", "broadcast", "-a", "app.flytrack.LOCAL_AUTH_PROBE", "-n",
               PACKAGE + "/app.flytrack.staging.LocalAuthProbeReceiver", "--es", "probe_id", nonce)
        data = json.loads(device("exec-out", "run-as", PACKAGE, "cat", "files/local-auth-probe.json"))
        assert data["probe_id"] == nonce, "Diagnostic did not execute; check DUMP permission/local APK"
        return data

    def save(label, data):
        checkpoints.append({"phase": label, "state": data})
        (run / "background-checkpoints.json").write_text(json.dumps(checkpoints, indent=2)+"\n")

    def launch():
        device("shell", "input", "keyevent", "KEYCODE_WAKEUP")
        device("shell", "wm", "dismiss-keyguard")
        device("shell", "am", "start", "-W", "-n", PACKAGE + "/app.flytrack.MainActivity")

    def ready(previous=None, timeout=40):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            state = probe()
            if previous:
                assert state.get("repository_user") in (None, previous["sub"]), "App replaced the persisted user"
                assert state.get("sub") in (None, previous["sub"]), "SDK replaced the persisted user"
            if (state["auth_status"] == "Authenticated" and state.get("exp", 0)*1000 > time.time()*1000
                    and state.get("repository_user") == state.get("sub") and state.get("repository_anonymous") is True):
                if previous:
                    assert state["session_id"] == previous["session_id"]
                    assert state["exp"] > previous["exp"]
                assert state.get("repository_user") == state["sub"]
                assert state.get("repository_anonymous") is True
                return state
            time.sleep(.5)
        raise AssertionError("Normal app did not restore an authenticated session")

    def events():
        return [json.loads(line) for line in (run / "http-events.jsonl").read_text().splitlines()]

    def deep():
        return device("shell", "dumpsys", "deviceidle", "get", "deep")

    def assert_no_instrumentation():
        text = device("shell", "dumpsys", "activity", "processes")
        assert text.startswith("ACTIVITY MANAGER RUNNING PROCESSES"), "Unsupported process diagnostics"
        assert "Active instrumentation" not in text and "mActiveInstrumentation=" not in text
        return text

    def wait_past_expiry(state, expected_pid, idle=False):
        until = state["exp"]*1000 + 2_000
        while time.time()*1000 < until:
            assert pid() == expected_pid, "Unexpected process death/restart during held interval"
            if idle:
                assert deep() == "IDLE", "Device left forced deep Doze before expiry"
            time.sleep(min(2, max(.1, (until-time.time()*1000)/1000)))
        assert pid() == expected_pid
        if idle:
            assert deep() == "IDLE"

    def expired_cold_start(previous, offline):
        device("shell", "input", "keyevent", "KEYCODE_HOME")
        time.sleep(2)
        device("shell", "am", "force-stop", PACKAGE)
        assert not pid()
        stopped_at = int(time.time()*1000)
        # No app probes/broadcasts while the process is stopped.
        wait_past_expiry(previous, "")
        assert not any(e["path"].startswith("/auth/v1/token") and e["time_unix_ms"] >= stopped_at for e in events())
        if offline:
            device("reverse", "--remove", "tcp:54391")
        launched_at = int(time.time()*1000)
        launch()
        if offline:
            deadline = time.monotonic() + 35
            while time.monotonic() < deadline:
                state = probe()
                if state["auth_status"] == "RefreshFailure" and state.get("repository_user") == previous["sub"]:
                    assert state["repository_state"] == "SignedIn"
                    save("expired-cold-start-offline-retained", state)
                    break
                time.sleep(.5)
            else:
                raise AssertionError("Expired offline cold start lost its stored account or never reached RefreshFailure")
            device("reverse", "tcp:54391", "tcp:54391")
        restored = ready(previous)
        assert restored["pid"] != previous["pid"], "Expected a genuinely new process"
        assert not restored["ignoring_battery_optimizations"]
        name = "expired-cold-start-offline-reconnect" if offline else "expired-cold-start-online"
        save(name, restored)
        checks.append({"case": name, "old_exp_ms": previous["exp"]*1000,
                       "launched_at_ms": launched_at, "restored_at_ms": restored["time_unix_ms"],
                       "old_pid": previous["pid"], "new_pid": restored["pid"]})
        print(name + ": PASS", flush=True)
        return restored

    assert device("shell", "getprop", "ro.kernel.qemu") == "1"
    assert device("shell", "getprop", "sys.boot_completed") == "1"
    assert sql("select count(*) from auth.users") == "0"
    health = http.client.HTTPConnection("127.0.0.1", 54391, timeout=5)
    try:
        health.request("GET", "/auth/v1/health")
        response = health.getresponse()
        assert response.status == 200 and json.loads(response.read())["version"] == "v2.199.0"
    finally:
        health.close()
    assert_no_instrumentation()
    device("reverse", "tcp:54391", "tcp:54391")
    apk = ROOT / "android/app/build/outputs/apk/localStaging/app-localStaging.apk"
    installed = subprocess.run([adb,"-s","emulator-5556","shell","pm","path",PACKAGE],
                               env=adb_env,capture_output=True,text=True,timeout=5)
    same_apk = False
    match = re.fullmatch(r"package:(/data/app/[A-Za-z0-9_./~+=-]+/base\.apk)", installed.stdout.strip())
    if match:
        remote_hash = device("shell","sha256sum",match.group(1)).split()[0]
        with apk.open("rb") as source:
            same_apk = hashlib.file_digest(source,"sha256").hexdigest() == remote_hash
    if not same_apk:
        device("install", "-r", str(apk))
    device("shell", "pm", "clear", PACKAGE)
    try:
        launch()
        before = ready()
        assert before["exp"] - before["iat"] == 60
        assert not before["ignoring_battery_optimizations"]
        package_dump = device("shell","dumpsys","package",PACKAGE)
        uid = int(re.search(r"(?:appId|userId)=(\d+)",package_dump).group(1))
        save("before-background", before)
        resident = pid()
        device("shell", "input", "keyevent", "KEYCODE_HOME")
        time.sleep(2)  # Let ProcessLifecycleOwner dispatch onStop and cancel SDK auto-refresh.
        device("shell", "dumpsys", "battery", "unplug")
        device("shell", "input", "keyevent", "KEYCODE_SLEEP")
        for _ in range(30):
            if "mScreenOn=false" in device("shell","dumpsys","deviceidle"):
                break
            time.sleep(.2)
        else:
            raise AssertionError("Device idle controller did not observe screen off")
        device("shell", "dumpsys", "deviceidle", "force-idle")
        assert deep() == "IDLE"
        held_at = int(time.time()*1000)
        assert held_at < before["exp"]*1000
        power = device("shell", "dumpsys", "power")
        battery = device("shell", "dumpsys", "battery")
        assert "mWakefulness=Asleep" in power or "mWakefulness=Dozing" in power
        assert not re.search(r"(?:AC|USB|Wireless|Dock) powered: true", battery)
        idle_dump = device("shell","dumpsys","deviceidle")
        assert "mScreenOn=false" in idle_dump and "mCharging=false" in idle_dump
        whitelists = re.findall(r"mDeviceIdle(?:Temp)?Whitelist=\[([^\]]*)\]", power)
        assert len(whitelists) == 2, "Missing power exemption diagnostics"
        for value in whitelists:
            assert uid not in [int(v.strip()) for v in value.split(",") if v.strip()]
        (run / "held-doze-system.txt").write_text(idle_dump + "\n" + power + "\n" + battery + "\n" + assert_no_instrumentation())
        # During held Doze, system/PID observations only: no diagnostic receiver or instrumentation.
        wait_past_expiry(before, resident, idle=True)
        assert_no_instrumentation()
        assert not any(e["path"].startswith("/auth/v1/token") and e["time_unix_ms"] >= held_at for e in events())
        (run / "after-held-doze.txt").write_text(device("shell", "dumpsys", "deviceidle"))
        device("shell", "dumpsys", "deviceidle", "unforce")
        device("shell", "dumpsys", "battery", "reset")
        resumed_at = int(time.time()*1000)
        launch()
        resumed = ready(before)
        assert pid() == resident, "Warm resume must keep the same process"
        save("after-doze-warm-resume", resumed)
        checks.append({"case": "background-doze-warm-resume", "old_exp_ms": before["exp"]*1000,
                       "held_at_ms": held_at, "resumed_at_ms": resumed_at,
                       "restored_at_ms": resumed["time_unix_ms"], "pid": resumed["pid"]})
        print("background-doze-warm-resume: PASS", flush=True)
        final = resumed
        if not doze_only:
            online = expired_cold_start(resumed, offline=False)
            final = expired_cold_start(online, offline=True)
        user = str(uuid.UUID(final["sub"]))
        assert sql("select count(*) from auth.users") == "1"
        assert sql(f"select count(*) from auth.sessions where user_id='{user}'") == "1"
        assert sql(f"select count(*) from auth.refresh_tokens where user_id='{user}' and not revoked") == "1"
        refreshes = [e for e in events() if e["path"].startswith("/auth/v1/token") and e["status"] == 200]
        assert len(refreshes) >= (1 if doze_only else 3)
        assert all(e["sub"] == user and e["session_id"] == final["session_id"] for e in refreshes)
        assert sum(e["path"] == "/auth/v1/signup" and e["status"] == 200 for e in events()) == 1
        (run / "background-auth-result.json").write_text(json.dumps({"status": "passed", "checks": checks,
            "user": user, "session_id": final["session_id"], "server_users": 1, "server_sessions": 1,
            "server_active_refresh_tokens": 1, "app_uid": uid,
            "instrumentation_during_checks": False}, indent=2)+"\n")
        print("Normal-app background/restart SQL reconciliation: PASS", flush=True)
    finally:
        # All commands target only the owned emulator; preserve other apps and host settings.
        restore_emulator(device)


if __name__ == "__main__":
    main()
