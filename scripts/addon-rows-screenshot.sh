#!/bin/bash
# Builds the standalone add-on rows fixture against the production AddonRows.swift and screenshots it on an iOS simulator.
# Usage: scripts/addon-rows-screenshot.sh [out_dir]   (macOS with Xcode; used by CI)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build/addon-rows-shots}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"
APP="$WORK/AddonRowsFixture.app"; mkdir -p "$APP"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
ARCH=$(uname -m); [ "$ARCH" = "arm64" ] || ARCH=x86_64
xcrun swiftc -parse-as-library -sdk "$SDK" -target "$ARCH-apple-ios17.0-simulator" -o "$APP/AddonRowsFixture" \
  "$ROOT/ios-app/Apps/AddonRows.swift" "$ROOT/scripts/addon-rows-fixture/FixtureApp.swift"
cat > "$APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>app.mirsa.addonrowsfixture</string><key>CFBundleExecutable</key><string>AddonRowsFixture</string><key>CFBundleName</key><string>AddonRowsFixture</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1</string><key>UILaunchScreen</key><dict/><key>MinimumOSVersion</key><string>17.0</string></dict></plist>
EOF
codesign --force --sign - "$APP"
UDID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
c=[x for r,l in d.items() if 'iOS' in r for x in l if 'iPhone' in x['name']]
print(sorted(c,key=lambda x:('Pro' not in x['name'],x['name']))[0]['udid'])")
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl ui "$UDID" appearance dark || true
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" app.mirsa.addonrowsfixture
sleep 3
xcrun simctl io "$UDID" screenshot "$OUT/addon-rows-closed.png"
xcrun simctl terminate "$UDID" app.mirsa.addonrowsfixture || true
xcrun simctl launch "$UDID" app.mirsa.addonrowsfixture -popover
sleep 3
xcrun simctl io "$UDID" screenshot "$OUT/addon-rows-popover.png"
ls -l "$OUT"
