#!/usr/bin/env bash
# Builds, signs and uploads the invoice app to TestFlight from the command line, using an App
# Store Connect API key (same approach as PalabraDeLaHora's tools/testflight.sh). TestFlight
# builds last 90 days, instead of the 7 days of a build installed straight from Xcode.
# Run it on your Mac, from the repo root:
#
#   ASC_ISSUER_ID=69a6de7e-... scripts/testflight.sh    # first time
#   scripts/testflight.sh                               # after that
#
# The issuer ID is shown above the keys list in App Store Connect → Users and Access →
# Integrations → App Store Connect API. The key is the AuthKey_<KEYID>.p8 downloaded there; it's
# found in ~/.appstoreconnect/private_keys or ~/Downloads (or set ASC_KEY_PATH), and the key ID
# is read from its name. The IDs and the key's location (not the key) are remembered in
# Config/testflight.local, which isn't committed.
#
# What it does: regenerates the Xcode project (XcodeGen), picks a new build number (date + time),
# archives the app (Release) with the team and bundle ID from Config/Secrets.xcconfig, lets Xcode
# create the distribution certificate and App Store profile with the API key, and uploads the
# build to App Store Connect. It shows up under TestFlight after Apple's processing (10–30 min).
# The key is passed to xcodebuild only; it's never printed or saved.
set -euo pipefail
cd "$(dirname "$0")/.."

LOCAL=Config/testflight.local
# shellcheck disable=SC1090
[[ -f "$LOCAL" ]] && source "$LOCAL"

# The key: ASC_KEY_PATH, or the only AuthKey_*.p8 in the usual places. Its name holds the key ID.
if [[ -z "${ASC_KEY_PATH:-}" ]]; then
  keys=()
  while IFS= read -r key; do keys+=("$key"); done < <(
    ls "$HOME"/.appstoreconnect/private_keys/AuthKey_"${ASC_KEY_ID:-}"*.p8 "$HOME"/Downloads/AuthKey_"${ASC_KEY_ID:-}"*.p8 2>/dev/null)
  [[ ${#keys[@]} -gt 1 ]] && { echo "Several AuthKey_*.p8 files found; set ASC_KEY_PATH to the one to use."; exit 1; }
  ASC_KEY_PATH="${keys[0]:-}"
fi
KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
[[ -n "$KEY_PATH" && -f "$KEY_PATH" ]] || { echo "No App Store Connect API key (.p8) found. Set ASC_KEY_PATH."; exit 1; }
if [[ -z "${ASC_KEY_ID:-}" ]]; then
  ASC_KEY_ID=$(basename "$KEY_PATH" .p8)
  ASC_KEY_ID=${ASC_KEY_ID#AuthKey_}
fi
: "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID the first time (shown above the keys list in App Store Connect → Integrations)}"
# Remember the IDs and where the key is (not the key itself) for next time.
printf 'ASC_KEY_ID=%q\nASC_ISSUER_ID=%q\nASC_KEY_PATH=%q\n' "$ASC_KEY_ID" "$ASC_ISSUER_ID" "$KEY_PATH" > "$LOCAL"

# The team and bundle ID live in Config/Secrets.xcconfig (not committed).
setting() { grep -E "^[[:space:]]*$1[[:space:]]*=" Config/Secrets.xcconfig 2>/dev/null | tail -1 | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//'; }
TEAM=$(setting APP_TEAM_ID)
BUNDLE_ID=$(setting APP_BUNDLE_ID)
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || { echo "Set APP_TEAM_ID (your 10-character team ID) in Config/Secrets.xcconfig"; exit 1; }
[[ -n "$BUNDLE_ID" && "$BUNDLE_ID" != com.example.* ]] || { echo "Set APP_BUNDLE_ID in Config/Secrets.xcconfig"; exit 1; }

command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }
xcodegen generate >/dev/null

BUILD=$(date +%Y%m%d%H%M)
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
mkdir -p build
LOG=build/testflight.log
: > "$LOG"

fail() {
  echo
  echo "✗ $1 failed. The errors (full log: $LOG):"
  grep -E "error:|Error Domain|requires a provisioning|agreement|not have permission|No profiles|No signing|bundle identifier" "$LOG" \
    | sed 's/^/   /' | sort -u | head -20
  exit 1
}

echo "▸ Archiving $BUNDLE_ID (team $TEAM, build $BUILD) — a few minutes"
rm -rf build/InvoiceApp.xcarchive
xcodebuild -project InvoiceApp.xcodeproj -scheme InvoiceApp -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/InvoiceApp.xcarchive \
  CURRENT_PROJECT_VERSION="$BUILD" "${AUTH[@]}" archive >>"$LOG" 2>&1 || fail "Archive"

# Xcode 15.3+ calls the method app-store-connect; older versions app-store.
XCODE_MAJOR=$(xcodebuild -version | awk 'NR==1{split($2,v,"."); print v[1]*100+v[2]}')
METHOD=$([[ $XCODE_MAJOR -ge 1503 ]] && echo app-store-connect || echo app-store)
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>$METHOD</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$TEAM</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

echo "▸ Signing and uploading to App Store Connect"
rm -rf build/export
xcodebuild -exportArchive -archivePath build/InvoiceApp.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist -exportPath build/export "${AUTH[@]}" >>"$LOG" 2>&1 || fail "Upload"

echo "✓ Uploaded build $BUILD. It appears under TestFlight in App Store Connect after processing (10–30 min)."
