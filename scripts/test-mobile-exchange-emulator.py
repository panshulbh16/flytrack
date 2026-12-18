#!/usr/bin/env python3
"""Verify localStaging profile reads across an actual exchanged token expiry and account switch.

Start run-mobile-exchange.py --hold-sdk and an owned emulator-5556, install the localStaging
APK and pass the gateway evidence directory. ADB must name the local SDK adb executable.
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
COMPONENT = PACKAGE + "/app.flytrack.staging.LocalExchangeActivity"
ROUTE = "/functions/v1/local-token-exchange"


def main():
    run = Path(sys.argv[1]).resolve()
    assert run.parent == ROOT / ".solid-local/emulator-staging"
    assert json.loads((run / "fixture.json").read_text())["auth"] == "real"
    adb = os.environ["ADB"]
    assert Path(adb).is_absolute()

    def device(*args, stdin=None):
        return subprocess.check_output([adb, "-s", "emulator-5556", *args], input=stdin, timeout=20)

    def events():
        return [json.loads(line) for line in (run / "http-events.jsonl").read_text().splitlines()]

    def tree():
        for _ in range(4):
            output = device("shell", "uiautomator", "dump", "/data/local/tmp/flytrack-exchange-ui.xml")
            if b"dumped to" in output:
                return ET.fromstring(device("exec-out", "cat", "/data/local/tmp/flytrack-exchange-ui.xml"))
            time.sleep(.5)
        raise AssertionError("Could not read emulator accessibility tree")

    def touch(item):
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", item.get("bounds")))
        device("shell", "input", "tap", str((x1+x2)//2), str(y1+(y2-y1)*3//4))

    def node(text):
        end = time.monotonic() + 20
        while time.monotonic() < end:
            items = list(tree().iter("node"))
            for item in items:
                if item.get("enabled") == "true" and text.casefold() in (item.get("text", "").casefold(), item.get("content-desc", "").casefold()):
                    return item
            for item in items:
                if item.get("text") in {"Not now", "Skip"}:
                    touch(item)
                    break
        print([(n.get("text"),n.get("bounds"),n.get("enabled")) for n in items if n.get("text")],flush=True)
        raise AssertionError("Expected visible local staging UI: " + text)

    def tap(text):
        target = node(text)
        if text == "Show account A" and target.get("bounds").startswith("[0,0]"):
            device("shell", "input", "keyevent", "KEYCODE_TAB")
            focused = node(text)
            assert focused.get("focused") == "true"
            device("shell", "input", "keyevent", "KEYCODE_ENTER")
        else:
            touch(target)

    def inspect_menu(expected, absent, stage):
        device("shell", "am", "start", "-W", "-n", PACKAGE + "/app.flytrack.MainActivity")
        tap("Profile and settings")
        node(expected)
        xml = ET.tostring(tree(), encoding="unicode")
        assert expected in xml and absent not in xml
        (run / ("exchange-menu-" + stage + ".png")).write_bytes(device("exec-out", "screencap", "-p"))
        device("shell", "input", "keyevent", "4")

    def observe(action, expected, stage, exchange_required=True):
        baseline = len(events())
        tap(action)
        node(expected)
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            batch = events()[baseline:]
            exchanges = [e for e in batch if e["path"] == ROUTE and e["status"] == 200]
            reads = [e for e in batch if e["path"].startswith("/rest/v1/profiles?") and e["status"] == 200]
            if (exchanges or not exchange_required) and len(reads) >= 2:
                break
            time.sleep(.2)
        else:
            raise AssertionError("Missing exchange or profile reads after " + action)
        node(expected)
        (run / ("exchange-" + stage + ".png")).write_bytes(device("exec-out", "screencap", "-p"))
        return {"profile":expected, "exchange_ms":(exchanges[-1]["time_unix_ms"] if exchanges else None), "last_read_ms":reads[-1]["time_unix_ms"], "reads":len(reads)}

    def suspended_recovery(latest):
        pid = device("shell", "pidof", "-s", PACKAGE).decode().strip()
        assert pid.isdecimal()
        def stopped():
            status = device("shell", "run-as", PACKAGE, "cat", "/proc/" + pid + "/status").decode()
            return bool(re.search(r"^State:\s+T", status, flags=re.M))
        current = events()
        issued = next(e for e in reversed(current) if e["path"] == ROUTE and e["status"] == 200)
        assert issued["time_unix_ms"] == latest["exchange_ms"]
        expires_ms = issued["exchange_exp"] * 1000
        baseline = len(current)
        try:
            device("shell", "run-as", PACKAGE, "kill", "-STOP", pid)
            assert stopped()
            paused = int(time.time() * 1000)
            assert paused < expires_ms
            while time.time() * 1000 < expires_ms + 2000:
                time.sleep(.5)
            assert stopped()
            assert not any(e["path"] == ROUTE for e in events()[baseline:]), "Exchange while app was suspended"
        finally:
            # Restore the measured process before any other UI operation, including failure cleanup.
            resumed = int(time.time() * 1000)
            device("shell", "run-as", PACKAGE, "kill", "-CONT", pid)
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            exchanges = [e for e in events()[baseline:] if e["path"] == ROUTE and e["status"] == 200]
            if exchanges:
                break
            time.sleep(.2)
        else:
            raise AssertionError("No automatic exchange after resuming the expired session")
        assert device("shell", "pidof", "-s", PACKAGE).decode().strip() == pid
        fresh = exchanges[0]
        assert expires_ms < resumed <= fresh["time_unix_ms"] < fresh["exchange_exp"] * 1000
        assert fresh["exchange_exp"] > issued["exchange_exp"]
        loaded = observe("Reload profile", "Mobile B", "resumed", exchange_required=False)
        assert loaded["last_read_ms"] >= fresh["time_unix_ms"]
        inspect_menu("Mobile B", "Mobile A", "resumed")
        assert not any(e["path"].startswith(("/auth/v1/signup", "/auth/v1/token")) for e in events()[baseline:])
        return {"pid": int(pid), "stopped_ms": paused, "issued_expiry_ms": expires_ms, "resumed_ms": resumed,
                "automatic_exchange_ms": fresh["time_unix_ms"], "renewed_expiry_ms":fresh["exchange_exp"]*1000,
                "while_suspended_exchanges":0, "after_resume": loaded}

    assert device("shell", "getprop", "ro.kernel.qemu").strip() == b"1"
    assert device("shell", "getprop", "sys.boot_completed").strip() == b"1"
    device("reverse", "tcp:54391", "tcp:54391")
    device("shell", "run-as", PACKAGE, "mkdir", "-p", "files")
    try:
        device("shell", "-T", "run-as", PACKAGE, "tee", "files/sdk-exchange.json",
               stdin=(run / "sdk-exchange.json").read_bytes())
        device("shell", "am", "start", "-W", "-S", "-n", COMPONENT)
        first = observe("Show account A", "Mobile A", "initial")
        inspect_menu("Mobile A", "Mobile B", "initial")
        if sys.argv[2:] == ["--suspend"]:
            device("shell", "am", "start", "-W", "--activity-reorder-to-front", "-n", COMPONENT)
            switched = observe("Show account B", "Mobile B", "switched")
            recovery = suspended_recovery(switched)
            (run / "exchange-suspended.json").write_text(json.dumps(recovery, indent=2))
            print(json.dumps(recovery))
            return
        time_entered_idle = int(time.time()*1000)
        while time.time() * 1000 <= first["exchange_ms"] + 61_000:
            time.sleep(1)
        idle_renewals = [e["time_unix_ms"] for e in events() if e["path"] == ROUTE and e["status"] == 200
                         and e["time_unix_ms"] > time_entered_idle]
        assert idle_renewals, "No automatic renewal during idle"
        device("shell", "am", "start", "-W", "--activity-reorder-to-front", "-n", COMPONENT)
        renewed = observe("Reload profile", "Mobile A", "renewed", exchange_required=False)
        assert renewed["last_read_ms"] - first["exchange_ms"] > 60_000
        switched = observe("Show account B", "Mobile B", "switched")
        inspect_menu("Mobile B", "Mobile A", "switched")
        inspect_menu("Mobile B", "Mobile A", "revisited")
        evidence = {"initial":first, "automatic_renewal_ms":idle_renewals,"after_expiry":renewed,"after_switch":switched}
        (run / "exchange-emulator.json").write_text(json.dumps(evidence, indent=2))
        print(json.dumps(evidence))
    finally:
        device("shell", "am", "force-stop", PACKAGE)
        device("shell", "run-as", PACKAGE, "rm", "-f", "files/sdk-exchange.json")
        device("shell", "rm", "-f", "/data/local/tmp/flytrack-exchange-ui.xml")
        device("reverse", "--remove", "tcp:54391")


if __name__ == "__main__":
    main()
