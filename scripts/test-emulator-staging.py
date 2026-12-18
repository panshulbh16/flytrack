#!/usr/bin/env python3
"""Actual installed-app UI → SDK/OkHttp → local REST → SQL rollout checks.

Requires serve-emulator-staging.py, emulator-5556, adb reverse54391, and the localStaging APK.
Only the explicit private fixture database and separate local app package are modified.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = "com.flightnudge.app.localstaging"


def main():
    run = Path(sys.argv[1]).resolve()
    assert run.is_relative_to(ROOT / ".solid-local/emulator-staging")
    fixture = json.loads((run / "fixture.json").read_text())
    db, user, owner = fixture["db"], fixture["app_user"], fixture["owner"]
    assert re.fullmatch(r"flytrack_emulator_[0-9a-f]{12}", db)
    assert all(re.fullmatch(r"[0-9a-f-]{36}", v) for v in (user, owner))
    host, port, psql, adb = (os.environ[k] for k in ("PGHOST", "PGPORT", "PSQL", "ADB"))
    assert Path(host).is_absolute() and port.isdecimal()
    assert Path(psql).is_absolute() and Path(adb).is_absolute()
    env = {k: os.environ[k] for k in ("PGUSER", "PGPASSWORD") if k in os.environ}
    results = []
    adb_env = {k: os.environ[k] for k in ("PATH", "HOME", "TMPDIR") if k in os.environ}

    def device(*args):
        return subprocess.check_output([adb, "-s", "emulator-5556", *args], env=adb_env, timeout=30)

    assert device("shell", "getprop", "ro.kernel.qemu").strip() == b"1", "An emulator is required"
    assert PACKAGE.encode() in device("shell", "pm", "list", "packages", PACKAGE)

    def sql(statement):
        return subprocess.check_output([psql, "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-h", host,
            "-p", port, "-d", db, "-c", statement], env=env, timeout=30).decode().strip()

    def tree():
        device("shell", "uiautomator", "dump", "/sdcard/flytrack-local-ui.xml")
        xml = device("exec-out", "cat", "/sdcard/flytrack-local-ui.xml")
        (run / "last-ui.xml").write_bytes(xml)
        return ET.fromstring(xml)

    def wait(label, seconds=30):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            nodes = tree()
            for node in nodes.iter("node"):
                if label in (node.get("text"), node.get("content-desc")):
                    return node
            for node in nodes.iter("node"):
                if node.get("text") in ("Not now", "Skip"):
                    x1,y1,x2,y2=map(int,re.findall(r"\d+",node.get("bounds")))
                    device("shell","input","tap",str((x1+x2)//2),str((y1+y2)//2))
                    break
            time.sleep(.3)
        device("exec-out", "screencap", "-p")  # Flush any outstanding UI command before reporting.
        raise AssertionError("UI missing: " + label)

    def tap(label):
        n = wait(label)
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
        device("shell", "input", "tap", str((x1+x2)//2), str((y1+y2)//2))

    def capture(name):
        (run / (name + ".png")).write_bytes(device("exec-out", "screencap", "-p"))
        (run / (name + ".xml")).write_bytes(device("exec-out", "cat", "/sdcard/flytrack-local-ui.xml"))

    def launch(code=None):
        device("shell", "am", "force-stop", PACKAGE)
        args = ["shell", "am", "start", "-W", "-n", PACKAGE + "/app.flytrack.MainActivity"]
        if code:
            args += ["-a", "android.intent.action.VIEW", "-d", "flightnudge://friend?code=" + code]
        device(*args)

    def friend(phase):
        launch(fixture["friend_code"])
        wait("Accept invite")
        assert sql(f"select count(*) from public.friendships where user_low=least('{user}'::uuid,'{owner}'::uuid) and user_high=greatest('{user}'::uuid,'{owner}'::uuid)") == "0", "Deep link must not autoaccept"
        tap("Accept invite")
        wait("You and Local Captain are connected")
        capture("friend-" + phase)
        assert sql(f"select count(*) from public.friendships where user_low=least('{user}'::uuid,'{owner}'::uuid) and user_high=greatest('{user}'::uuid,'{owner}'::uuid)") == "1"
        results.append("friend UI and SQL " + phase)
        print(results[-1] + ": PASS", flush=True)

    def family(phase):
        launch()
        tap("Profile and settings")
        tap("Settings")
        tap("Sharing & privacy")
        tap("Pro family plan")
        tap("Family code")
        device("shell", "input", "text", fixture["family_code"])
        device("shell", "input", "keyevent", "KEYCODE_BACK")
        tap("Join family")
        wait("Local Captain")
        wait("Leave family")
        capture("family-" + phase)
        assert sql(f"select count(*) from public.family_members m join public.families f on f.id=m.family_id where m.user_id='{user}' and f.owner_id='{owner}'") == "1"
        results.append("family UI and SQL " + phase)
        print(results[-1] + ": PASS", flush=True)

    def reset():
        sql(f"delete from public.friendships where user_low='{user}' or user_high='{user}'; "
            f"delete from public.family_members where user_id='{user}'; "
            f"update public.friend_invites set used_by=null,used_at=null where user_id='{owner}'; "
            f"update public.family_invites set used_by=null,used_at=null where family_id in(select id from public.families where owner_id='{owner}');")

    def events():
        return [json.loads(line) for line in (run / "http-events.jsonl").read_text().splitlines()]

    def phase_headers(offset):
        for name in ("accept_friend_invite", "accept_family_invite"):
            calls = [e for e in events()[offset:] if e["path"] == "/rest/v1/rpc/" + name]
            assert len(calls) == 1 and calls[0]["status"] == 200 and calls[0]["prefer"] == []

    assert sql("select to_regclass('public.invite_accept_usage') is null") == "t"
    reset()
    launch()
    wait("Profile and settings")
    offset = len(events())
    friend("before53")
    family("before53")
    phase_headers(offset)
    reset()
    device("shell", "am", "force-stop", PACKAGE)
    migration = (ROOT / "supabase/migrations/20261211000053_invite_attempts.sql").read_text()
    sql("begin;" + migration + ";notify pgrst,'reload schema';commit;")
    offset = len(events())
    friend("after53")
    family("after53")
    phase_headers(offset)
    launch("BADX2345")
    tap("Accept invite")
    wait("This code doesn't work. It may be mistyped, used or older than 7 days.")
    capture("invalid-code")
    assert sql(f"select attempts from public.invite_accept_usage where user_id='{user}'") == "3"
    results.append("invalid-code UI and durable failed-attempt counter")
    sql(f"update public.invite_accept_usage set attempts=20,daily_attempts=20 where user_id='{user}'")
    launch("ZZZZZZZZ")
    tap("Accept invite")
    wait("Too many invite attempts. Please try again later.")
    capture("rate-limit")
    assert sql(f"select attempts from public.invite_accept_usage where user_id='{user}'") == "20"
    results.append("429 UI and quota invariant")
    try:
        device("reverse", "--remove", "tcp:54391")
        launch("BADX2345")
        tap("Accept invite")
        wait("You're offline. Try again when you're connected.")
        capture("offline")
        assert sql(f"select attempts from public.invite_accept_usage where user_id='{user}'") == "20"
    finally:
        device("reverse", "tcp:54391", "tcp:54391")
    launch("BADX2345")
    tap("Accept invite")
    wait("Too many invite attempts. Please try again later.")
    results.append("offline UI, unchanged quota, and network reconnection")
    wire_events = events()
    for name in ("accept_friend_invite", "accept_family_invite"):
        calls = [e for e in wire_events if e["path"] == "/rest/v1/rpc/" + name]
        assert len([e for e in calls if e["status"] == 200]) >= 2
        assert all(e["prefer"] == [] for e in calls), "Actual app emitted Prefer on invite acceptance"
    assert len([e for e in wire_events if e["path"] == "/auth/v1/signup"]) == 1, "App restart must retain synthetic identity"
    results.append("actual OkHttp invite headers and persisted identity across restarts")
    (run / "ui-result.json").write_text(json.dumps({"status": "passed", "checks": results,
        "scope": "installed app UI through real SDK/OkHttp and local REST/SQL; synthetic auth"}, indent=2)+"\n")
    print("All installed-app local E2E checks passed", flush=True)


if __name__ == "__main__":
    main()
