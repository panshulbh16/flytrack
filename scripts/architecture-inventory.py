#!/usr/bin/env python3
"""Inventory tracked source dependencies and DB operations without reading secrets.

Prints locations and operation names, never source lines or configuration values.
Run from any directory; --output writes an auditable JSON snapshot.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess

VENDORS = {
    "supabase": r"(?:@supabase/|io\.github\.jan\.supabase|^\s*import Supabase\b)",
    "razorpay": r"api\.razorpay\.com",
    "dodo": r"dodopayments\.com",
    "storekit": r"(?:^\s*import StoreKit\b|api\.storekit)",
    "play_billing": r"(?:com\.android\.billingclient|androidpublisher\.googleapis\.com)",
    "revenuecat": r"(?:api\.revenuecat\.com|com\.revenuecat\.|^\s*import RevenueCat\b)",
    "firebase": r"(?:firebase|googleapis\.com/(?:auth/firebase|v1/projects))",
    "aerodatabox": r"(?:aerodatabox|aerodatabox\.p\.rapidapi)",
    "anthropic": r"(?:api\.anthropic\.com|@anthropic-ai/)",
    "cloudflare": r"(?:cloudflare:|cloudflare\.com/client|\bwrangler\b)",
    "google_auth_gmail": r"(?:GoogleSignIn|com\.google\.android\.gms\.auth|gmail\.googleapis|gmail/v1|accounts\.google\.com)",
    "apple_auth_push": r"(?:appleid\.apple\.com|api\.push\.apple\.com|AuthenticationServices)",
    "tripit": r"(?:api\.tripit\.com|api\.tripit\.com)",
    "resend": r"api\.resend\.com",
    "postmark": r"api\.postmarkapp\.com",
    "aviation_weather": r"aviationweather\.gov",
    "opensky": r"opensky-network\.org",
    "flightaware": r"(?:aeroapi\.flightaware\.com|adsbexchange\.com)",
    "room": r"^\s*import androidx\.room\.",
}
SOURCE_SUFFIXES = {".ts", ".js", ".mjs", ".kt", ".swift", ".sql", ".yml", ".yaml"}
QUERY = re.compile(r"\.(from|rpc)\s*\(\s*['\"]([^'\"]+)['\"]")


def inventory(root):
    root = Path(root)
    paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().split("\0")
    integrations, queries, oversized, sql_objects = [], [], [], []
    for name in paths:
        path = root / name
        if path.suffix not in SOURCE_SUFFIXES or not path.is_file():
            continue
        if any(part.lower() in {"tests", "test", "fixtures", "flytrackcoretests", "flytrackuitests"} for part in path.parts) or name.startswith("docs/"):
            continue
        lines = path.read_text(errors="replace").splitlines()
        if len(lines) > 450 and name != "supabase/seed.sql":
            oversized.append({"path": name, "lines": len(lines)})
        if path.suffix == ".sql" and name != "supabase/seed.sql":
            for line_number, line in enumerate(lines, 1):
                match = re.search(r"\bcreate\s+(?:or\s+replace\s+)?(function|policy|table)\s+(?:if\s+not\s+exists\s+)?([\w.]+)", line, re.I)
                if match:
                    sql_objects.append({"path": name, "line": line_number, "kind": match[1].lower(), "name": match[2]})
        for line_number, line in enumerate(lines, 1):
            if line.lstrip().startswith(("//", "*", "--", "#")):
                continue
            for vendor, pattern in VENDORS.items():
                if re.search(pattern, line, re.I if vendor != "revenuecat" else 0):
                    integrations.append({"vendor": vendor, "path": name, "line": line_number})
            for match in QUERY.finditer(line):
                queries.append({"path": name, "line": line_number, "operation": match[1], "resource": match[2]})
    return {
        "scope": "tracked production source; location-based audit, excludes credentials, tests and generated dependencies",
        "limitations": "SQL functions are inventoried by migration location; dynamic resource names and reflected SDK calls require review. This is a dependency register, not proof of decoupling.",
        "integrations": integrations,
        "database_operations": queries,
        "sql_objects": sql_objects,
        "oversized_modules": sorted(oversized, key=lambda item: -item["lines"]),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    result = inventory(args.root)
    encoded = json.dumps(result, indent=2) + "\n"
    if args.output:
        args.output.write_text(encoded)
        print(f"Inventory: {len(result['integrations'])} integration locations, {len(result['database_operations'])} DB calls, {len(result['oversized_modules'])} large modules -> {args.output}")
    else:
        print(encoded, end="")
