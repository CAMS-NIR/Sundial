#!/bin/zsh
# Build the Xcode-signed Sundial: the Mac app with the iCloud entitlement, and the watch app.
#
#   ./build.sh              Mac app (iCloud-capable) → ../Sundial.app, and the watch app onto the
#                           paired Apple Watch
#   ./build.sh mac          only the Mac app
#   ./build.sh watch        only the watch app, installed on the paired watch
#   ./build.sh sim          the watch app in the simulator, with sample figures, and a screenshot
#   ./build.sh testflight   archive the watch app and upload it to App Store Connect (TestFlight)
#   ./build.sh project      only regenerate Sundial.xcodeproj (then open it in Xcode)
#
# Needs: Xcode with the watchOS platform, XcodeGen (brew install xcodegen), and your Apple
# Developer team signed in under Xcode › Settings › Accounts. The first build registers the App IDs
# with the iCloud capability and this Mac and watch as development devices, which is what
# -allowProvisioningUpdates and -allowProvisioningDeviceRegistration are for.
#
# For the watch: Developer Mode must be on (Settings › Privacy & Security › Developer Mode on the
# watch), and the watch must be reachable — on the wrist, unlocked, near the paired iPhone.

set -e
cd "$(dirname "$0")"
REPO="$(cd .. && pwd)"
export VERSION="$(cat "$REPO/VERSION" 2>/dev/null || echo 0.0.0)"
# Build number: App Store Connect refuses a second upload with the same one, so it comes from the
# clock (minute resolution) rather than being a number anybody has to remember to bump.
export BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"

# Apple Developer team. Taken from $DEVELOPMENT_TEAM if you have set one, otherwise read off the
# signing certificate in your Keychain (the OU field of its subject is the team id). It is not
# checked into the repository: it says whose Apple account a build came from, and pinning one
# would make every fork edit project.yml before it could build.
if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  for cert in "Apple Development" "Apple Distribution"; do
    DEVELOPMENT_TEAM=$(security find-certificate -c "$cert" -p 2>/dev/null \
      | openssl x509 -noout -subject 2>/dev/null \
      | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1)
    [[ -n "$DEVELOPMENT_TEAM" ]] && break
  done
fi
if [[ -z "$DEVELOPMENT_TEAM" ]]; then
  echo "✗ No Apple Developer team found. Sign in under Xcode › Settings › Accounts so a signing" >&2
  echo "  certificate lands in your Keychain, or set DEVELOPMENT_TEAM=XXXXXXXXXX yourself." >&2
  exit 1
fi
export DEVELOPMENT_TEAM
MODE="${1:-all}"
DERIVED="${TMPDIR:-/tmp}/sundial-xcode"
LOG="$DERIVED/xcodebuild.log"
mkdir -p "$DERIVED"

generate() {
  command -v xcodegen >/dev/null || { echo "✗ xcodegen not found: brew install xcodegen" >&2; exit 1; }
  xcodegen generate --quiet
}

# App Store Connect API key, for signing and uploading without an Xcode account session
# (the session xcodebuild borrows from Xcode expires, and then everything says "No Accounts").
# Make one under App Store Connect › Users and Access › Integrations › Team Keys (App Manager
# role), download the .p8 once, and export:
#   ASC_KEY_ID=ABC123DEFG ASC_ISSUER_ID=xxxxxxxx-... ASC_KEY_PATH=~/.private_keys/AuthKey_ABC123DEFG.p8
ASC_AUTH=()
if [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" && -n "${ASC_KEY_PATH:-}" ]]; then
  ASC_AUTH=(-authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
            -authenticationKeyPath "${ASC_KEY_PATH/#\~/$HOME}")
fi

# Everything goes through the log; only the lines worth reading come to the terminal.
xb() {
  if ! xcodebuild "$@" -derivedDataPath "$DERIVED" \
         -allowProvisioningUpdates -allowProvisioningDeviceRegistration "${ASC_AUTH[@]}" \
         >"$LOG" 2>&1; then
    grep -E "error:|warning: .*(entitlement|provision|sign)|\*\* BUILD" "$LOG" | head -30 >&2
    if grep -q "No Accounts" "$LOG"; then
      echo "  \"No Accounts\" from a watchOS target usually means Xcode could not register the watch as a" >&2
      echo "  development device: the watch needs Developer Mode on and its iPhone reachable, or open" >&2
      echo "  Sundial.xcodeproj in Xcode once and let it finish signing there." >&2
    fi
    echo "✗ xcodebuild failed; full log: $LOG" >&2
    exit 1
  fi
  grep -E "error:|\*\* BUILD" "$LOG" | tail -2
}

build_mac() {
  echo "Building the Mac app (version $VERSION, iCloud-capable)..."
  xb -project Sundial.xcodeproj -scheme Sundial -configuration Release -destination 'platform=macOS' build
  local APP="$DERIVED/Build/Products/Release/Sundial.app"
  # Same rule as ../src/build.sh: the entitlement must be in the seal, or the wrist copy is off.
  codesign -d --entitlements - "$APP" 2>/dev/null | grep -q ubiquity-kvstore-identifier \
    || { echo "✗ The built app carries no iCloud entitlement; check signing in Xcode." >&2; exit 1; }
  rm -rf "$REPO/Sundial.app" && ditto "$APP" "$REPO/Sundial.app"
  echo "✓ $REPO/Sundial.app"
}

# The CoreDevice identifier of the paired watch (a UUID). Picked out by shape: the device name
# comes first on the line and may contain spaces, so counting columns is not safe.
watch_id() {
  xcrun devicectl list devices 2>/dev/null | grep "Apple Watch" | grep -i paired \
    | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1
}

build_watch() {
  local ID
  ID="$(watch_id)"
  [[ -n "$ID" ]] || { echo "✗ No paired Apple Watch found (xcrun devicectl list devices)." >&2; exit 1; }
  # devicectl reports the state from the last time it reached the watch, which can be stale
  # (it said "disabled" for a good while after the switch had been flipped). So this is a note,
  # not a gate; the install below is what actually connects, and its failure is what counts.
  if xcrun devicectl device info details --device "$ID" 2>/dev/null | grep -q "developerModeStatus: disabled"; then
    echo "  (devicectl last saw Developer Mode off on the watch; if it is on now, ignore this)"
  fi
  echo "Building the watch app (version $VERSION)..."
  # Built for the generic watchOS device, not for this watch by id: Xcode only accepts a specific
  # watch as a destination once it has "prepared" it, which fails with "doesn't have a known
  # architecture" until then. The generic build signs the same, and devicectl does the install.
  xb -project Sundial.xcodeproj -scheme SundialWatch -configuration Debug \
     -destination 'generic/platform=watchOS' build
  local APP="$DERIVED/Build/Products/Debug-watchos/Sundial.app"
  echo "Installing on the watch..."
  if ! xcrun devicectl device install app --device "$ID" "$APP"; then
    echo "✗ Could not install. In order of likelihood: Developer Mode is off on the watch (Settings ›" >&2
    echo "  Privacy & Security › Developer Mode); the watch is locked or off the wrist; the iPhone is not" >&2
    echo "  reachable. Fix, then rerun — the build is done, only this step repeats." >&2
    exit 1
  fi
  xcrun devicectl device process launch --device "$ID" com.cams-nir.sundial.watch.watchkitapp >/dev/null 2>&1 || true
  echo "✓ Installed. Add the complication from the watch face editor, or open Sundial on the watch."
}

build_sim() {
  local RT UD
  RT="$(xcrun simctl list runtimes | awk -F'[()]' '/watchOS/ { print $2; exit }')"
  [[ -n "$RT" ]] || { echo "✗ No watchOS simulator runtime: xcodebuild -downloadPlatform watchOS" >&2; exit 1; }
  UD="$(xcrun simctl list devices available | awk '/Apple Watch Ultra/ { gsub(/[()]/, "", $(NF-1)); print $(NF-1); exit }')"
  [[ -n "$UD" ]] || { echo "✗ No Apple Watch simulator device found." >&2; exit 1; }
  echo "Building for the simulator..."
  xb -project Sundial.xcodeproj -scheme SundialWatch -configuration Debug \
     -destination "id=$UD" build
  local APP="$DERIVED/Build/Products/Debug-watchsimulator/Sundial.app"
  xcrun simctl boot "$UD" 2>/dev/null || true
  xcrun simctl bootstatus "$UD" -b >/dev/null     # wait for the boot to finish, or the screenshot is the Apple logo
  xcrun simctl install "$UD" "$APP"
  SIMCTL_CHILD_SUNDIAL_SAMPLE=1 xcrun simctl launch "$UD" com.cams-nir.sundial.watch.watchkitapp >/dev/null
  sleep 5
  xcrun simctl io "$UD" screenshot "$DERIVED/watch.png" >/dev/null
  echo "✓ Screenshot: $DERIVED/watch.png"
}

# Archive the watch app and hand it to App Store Connect. TestFlight then installs it on the watch
# through the iPhone's TestFlight app, with no debug connection between Mac and watch at all —
# which is also how anybody else gets it.
build_testflight() {
  # Archived where Xcode's Organizer looks, so the same archive can be uploaded from the GUI if the
  # command line cannot (App Store methods need an App Store Connect session or an API key).
  local ARCHIVE="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)/SundialWatch $VERSION ($BUILD).xcarchive"
  local EXPORT="$DERIVED/export"
  echo "Archiving the watch app (version $VERSION, build $BUILD)..."
  rm -rf "$EXPORT"
  # The stub scheme, not the watch scheme: App Store Connect takes a watch-only app as an iOS
  # app that carries the watch app inside (see project.yml). Archiving the watch app alone gives
  # an archive Xcode will only export for ad hoc or enterprise use.
  xb -project Sundial.xcodeproj -scheme SundialWatchStub -configuration Release \
     -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" archive
  cat >"$DERIVED/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>${DEVELOPMENT_TEAM}</string>
  <key>uploadSymbols</key><true/>
</dict></plist>
PLIST
  echo "Uploading to App Store Connect..."
  # Not through xb: -exportArchive refuses -derivedDataPath.
  if ! xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$DERIVED/export.plist" \
         -exportPath "$EXPORT" -allowProvisioningUpdates "${ASC_AUTH[@]}" >"$LOG" 2>&1; then
    grep -E "^error|Error =|failed" "$LOG" | cut -c1-200 | head -8 >&2
    echo "✗ Upload failed; full log: $LOG" >&2
    echo "  The archive is in Xcode › Window › Organizer › Archives: select it, Distribute App," >&2
    echo "  TestFlight Internal Only, Upload. The command line can upload on its own once an App Store" >&2
    echo "  Connect API key is set (ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH, see the top of this file)." >&2
    echo "  If either says no application record was found: create the app once at appstoreconnect.apple.com" >&2
    echo "  (Apps › + › New App, platform iOS, bundle ID com.cams-nir.sundial.watch), then try again." >&2
    exit 1
  fi
  echo "✓ Uploaded build $BUILD. It appears under TestFlight in App Store Connect after processing"
  echo "  (a few minutes); add yourself as an internal tester, then install from TestFlight on the iPhone."
}

generate
case "$MODE" in
  project) echo "✓ Sundial.xcodeproj regenerated (version $VERSION)" ;;
  mac)     build_mac ;;
  watch)   build_watch ;;
  sim)     build_sim ;;
  testflight) build_testflight ;;
  all)     build_mac; build_watch ;;
  *)       echo "usage: $0 [all|mac|watch|sim|testflight|project]" >&2; exit 2 ;;
esac
