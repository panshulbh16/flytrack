#!/usr/bin/env bash
# Archive FlightNudge and upload it to App Store Connect (TestFlight). docs/ACCOUNTS_RELEASE_SPEC.md B.3 and B.4,
# owner steps in docs/RELEASE_RUNBOOK.md (a) and (f). Runs on the owner's Mac and in .github/workflows/ios-testflight.yml.
#
# Required environment:
#   DEVELOPMENT_TEAM   10-character Apple Team ID of the paid team
#   ASC_KEY_ID         App Store Connect API key id
#   ASC_ISSUER_ID      App Store Connect API issuer id
#   ASC_KEY_PATH       path to the AuthKey_XXXX.p8 file (never committed)
# Optional:
#   BUILD_NUMBER       CFBundleVersion for the app and every extension (default: UTC time as yymmdd.HHMM)
#   MARKETING_VERSION  CFBundleShortVersionString (default: the value in Config/Shared.xcconfig)
#   UPLOAD=0           archive and export an .ipa into ios/build/export without uploading
#   TEST_SERVER=1      build against the free test Supabase project (sample flights, no flight-data API, no quota)
#                      from Config/Secrets.test.xcconfig instead of Config/Secrets.xcconfig. docs/TEST_SERVER.md.
#                      Never submit such a build for App Store review: it shows sample flights only.
#
# Example: DEVELOPMENT_TEAM=ABCDE12345 ASC_KEY_ID=... ASC_ISSUER_ID=... ASC_KEY_PATH=~/keys/AuthKey_X.p8 ios/scripts/testflight.sh
set -euo pipefail

missing=()
for name in DEVELOPMENT_TEAM ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
  if [ -z "${!name:-}" ]; then missing+=("$name"); fi
done
if [ ${#missing[@]} -gt 0 ]; then
  echo "error: missing environment: ${missing[*]}" >&2
  echo "See docs/RELEASE_RUNBOOK.md (a) and (f)." >&2
  exit 2
fi
if [ ! -f "$ASC_KEY_PATH" ]; then
  echo "error: ASC_KEY_PATH does not point to a file." >&2
  exit 2
fi

cd "$(dirname "$0")/.."   # ios/

if [ ! -f Config/Secrets.xcconfig ]; then
  echo "error: ios/Config/Secrets.xcconfig is missing. Create it with:" >&2
  echo "  cp ios/Config/Secrets.xcconfig.example ios/Config/Secrets.xcconfig   # then fill in the real values" >&2
  exit 2
fi

# TEST_SERVER=1: only the server address and anon key change, passed as command-line build settings (they win
# over every xcconfig). Everything else (team, bundle id, keys) still comes from Secrets.xcconfig.
server=()
if [ "${TEST_SERVER:-0}" = "1" ]; then
  if [ ! -f Config/Secrets.test.xcconfig ]; then
    echo "error: TEST_SERVER=1 needs ios/Config/Secrets.test.xcconfig. Create it with:" >&2
    echo "  cp ios/Config/Secrets.test.xcconfig.example ios/Config/Secrets.test.xcconfig   # then fill in the test project" >&2
    exit 2
  fi
  xc_value() { sed -n "s/^$1 *= *//p" "$2" | head -n 1 | sed 's|\$()||g; s/[[:space:]]*$//'; }
  test_url="$(xc_value SUPABASE_URL Config/Secrets.test.xcconfig)"
  test_key="$(xc_value SUPABASE_ANON_KEY Config/Secrets.test.xcconfig)"
  live_url="$(xc_value SUPABASE_URL Config/Secrets.xcconfig)"
  if [ -z "$test_url" ] || [ -z "$test_key" ]; then
    echo "error: Config/Secrets.test.xcconfig needs SUPABASE_URL and SUPABASE_ANON_KEY." >&2
    exit 2
  fi
  if [ "$test_url" = "$live_url" ]; then
    echo "error: the test server address is the live one. Use the test project's URL." >&2
    exit 2
  fi
  server=(SUPABASE_URL="$test_url" SUPABASE_ANON_KEY="$test_key")
  echo "TEST_SERVER=1: this build talks to $test_url (sample flights). Do not submit it for App Store review."
fi

if [ -z "${BUILD_NUMBER:-}" ]; then
  # yymmdd.HHMM in UTC (e.g. 261203.2130; 00:05 gives 261204.5): always increasing, and each part stays far below
  # 2^31 (a single yymmddHHMM number would not). One date call, so the two parts never straddle a minute.
  stamp="$(date -u +%y%m%d%H%M)"
  BUILD_NUMBER="${stamp:0:6}.$((10#${stamp:6:4}))"
fi
if [ -z "${MARKETING_VERSION:-}" ]; then
  MARKETING_VERSION="$(sed -n 's/^MARKETING_VERSION *= *\([^ ]*\).*$/\1/p' Config/Shared.xcconfig | head -n 1)"
fi
if ! [[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "error: BUILD_NUMBER must be digits (with up to two dots), got '$BUILD_NUMBER'." >&2
  exit 2
fi
if ! [[ "$MARKETING_VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "error: MARKETING_VERSION must look like 1.2.3, got '$MARKETING_VERSION'." >&2
  exit 2
fi

UPLOAD="${UPLOAD:-1}"
echo "FlightNudge $MARKETING_VERSION ($BUILD_NUMBER), team $DEVELOPMENT_TEAM, upload=$UPLOAD"

command -v xcodegen >/dev/null || { echo "error: xcodegen is not installed (brew install xcodegen)." >&2; exit 2; }
xcodegen generate

rm -rf build/FlyTrack.xcarchive build/export
mkdir -p build

auth=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$ASC_KEY_PATH"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

# Command-line build settings apply to every target, so the app and its extensions always carry the same numbers.
xcodebuild \
  -project FlyTrack.xcodeproj \
  -scheme FlyTrack \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/FlyTrack.xcarchive \
  "${auth[@]}" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  MARKETING_VERSION="$MARKETING_VERSION" \
  ${server[@]+"${server[@]}"} \
  archive

# The committed ExportOptions.plist has no team and uploads; this copy gets the team (and "export" for UPLOAD=0).
options=build/ExportOptions.plist
cp Config/ExportOptions.plist "$options"
/usr/libexec/PlistBuddy -c "Add :teamID string $DEVELOPMENT_TEAM" "$options"
if [ "$UPLOAD" = "0" ]; then
  /usr/libexec/PlistBuddy -c "Set :destination export" "$options"
fi

xcodebuild \
  -exportArchive \
  -archivePath build/FlyTrack.xcarchive \
  -exportOptionsPlist "$options" \
  -exportPath build/export \
  "${auth[@]}"

if [ "$UPLOAD" = "0" ]; then
  echo "Exported to ios/build/export (not uploaded)."
else
  echo "Uploaded FlightNudge $MARKETING_VERSION ($BUILD_NUMBER). It shows in App Store Connect → TestFlight after processing (usually 5 to 30 minutes)."
fi
