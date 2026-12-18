"""Check the exported staging IPA before internal TestFlight upload."""
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

if len(sys.argv) != 3 or not __debug__:
    sys.exit("Usage: python3 verify-ipa.py exported.ipa build-number")
ipa = Path(sys.argv[1]).resolve()
host = os.environ["FN_STAGE_HOST"]
assert re.fullmatch(r"[a-z0-9-]+\.[a-z0-9-]+\.ts\.net", host)
expected = "com.flightnudge.ios"
with zipfile.ZipFile(ipa) as archive:
    for name in archive.namelist():
        assert not name.lower().endswith((".p8", ".env", ".pem", ".xcconfig"))
        data = archive.read(name)
        assert b"-----BEGIN PRIVATE KEY-----" not in data
        assert not re.search(rb"[a-z0-9]{20}\.supabase\.co", data)
with tempfile.TemporaryDirectory() as root:
    subprocess.run(["ditto", "-x", "-k", ipa, root], check=True)
    app, = (Path(root) / "Payload").glob("*.app")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    info = plistlib.loads((app / "Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == expected
    assert info["SupabaseURL"] == f"https://{host}:8443"
    assert info["SupabaseAnonKey"] == "local-staging-anon"
    assert not info.get("RevenueCatAPIKey")
    profiles = list(app.rglob("embedded.mobileprovision"))
    assert len(profiles) == 6
    for profile in profiles:
        meta = plistlib.loads((profile.parent / "Info.plist").read_bytes())
        ident = meta["CFBundleIdentifier"]
        assert ident == expected or ident.startswith(expected + ".")
        assert meta["CFBundleVersion"] == sys.argv[2]
        raw = profile.read_bytes()
        prov = plistlib.loads(raw[raw.index(b"<?xml"):raw.index(b"</plist>")+8])
        ent = prov["Entitlements"]
        assert ent["application-identifier"] == prov["TeamIdentifier"][0] + "." + ident
        assert not ent.get("get-task-allow") and "ProvisionedDevices" not in prov
print("Verified", sys.argv[2], hashlib.sha256(ipa.read_bytes()).hexdigest())
