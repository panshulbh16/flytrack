"""Assemble the isolated Apple sandbox workspace from committed sources."""
from pathlib import Path
import os
import plistlib
import re
import shutil
import subprocess
import sys

os.umask(0o077)
here = Path(__file__).resolve().parent
root = here.parents[1]
host = os.environ["FN_STAGE_HOST"]
if not re.fullmatch(r"[a-z0-9-]+\.[a-z0-9-]+\.ts\.net", host):
    sys.exit("Expected a Tailscale device DNS name")
dest = root / ".solid-local" / "private-apple"
dest.mkdir(parents=True, exist_ok=False)


def run(*args):
    subprocess.run(args, cwd=dest, check=True)


archive = dest / "source.tar"
subprocess.run(
    ["git", "archive", "-o", str(archive), "HEAD", "ios", "scripts/test-sql.sh",
     "scripts/serve-emulator-staging.py", "supabase/functions", "supabase/migrations",
     "supabase/seed.sql", "supabase/tests/sql"],
    cwd=root, check=True,
)
run("tar", "-xf", str(archive))
archive.unlink()
for src in here.iterdir():
    if src.is_file() and src.suffix in (".py", ".ts", ".sh", ".zsh", ".swift") and src != Path(__file__).resolve():
        shutil.copyfile(src, dest / src.name)
shutil.copyfile(dest / "scripts/serve-emulator-staging.py", dest / "scripts/private-gateway.py")
run("patch", "-s", "-p1", "-i", str(here / "gateway.patch"))
app = dest / "ios/FlyTrack"
# Use the release paywall and its StoreKit lifecycle. Omit the gift screen and AppShell.
paywall = app / "PaywallScreen.swift"
ui = paywall.read_text()
view = ui[ui.index("struct PaywallScreen:"):ui.index("\n}\n")+3]
view = view.replace("struct PaywallScreen:", "struct PrivatePaywall:")
view = view.replace("@ObservedObject var shell: AppShell", "let service: ProService")
view = (view[:view.index("                    // P4 section")]
        + "                    if let store {\n"
        + view[view.index("                        if store.state.pro.isPro"):])
view = view.replace("shell.pro.service", "service")
view = view.replace("await shell.proChanged()", "_ = await service.proState()")
view = view.replace('String(localized: "Pro")', '"Private staging · Apple sandbox"')
if "shell." in view or "PrivatePaywall" not in view:
    sys.exit("Review the updated release paywall before staging")
paywall.write_text(ui + "\n" + view)
original = app / "FlyTrackApp.swift"
source = original.read_text()
marker = "@main\nstruct FlyTrackApp"
if source.count(marker) != 1:
    sys.exit("Unexpected app entry point")
original.write_text(source.replace(marker, "struct FlyTrackApp"))
(app / "PrivateStaging.swift").write_text(
    (here / "entry.swift.in").read_text().replace("STAGING_HOST", host)
)
(dest / "PrivateStaging.xcconfig").write_text(
    f"SUPABASE_URL = https:/$()/{host}:8443\nSUPABASE_ANON_KEY = local-staging-anon\n"
)
options = plistlib.loads((dest / "ios/Config/ExportOptions.plist").read_bytes())
options.update(destination="export", testFlightInternalTestingOnly=True)
(dest / "export.plist").write_bytes(plistlib.dumps(options))
print("Private workspace ready. No network services started.")
