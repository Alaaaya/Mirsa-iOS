#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$ROOT/build/setup-lite"
mkdir -p "$OUT"
xcodebuild -project setup-lite/MirsaSetupLite.xcodeproj \
  -scheme MirsaSetupLite -configuration Release \
  -derivedDataPath "$OUT/DerivedData" -destination 'generic/platform=iOS' \
  build CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_ENTITLEMENTS="" LD_GENERATE_MAP_FILE=YES LD_MAP_FILE_PATH="$OUT/link-map.txt"
APP="$OUT/DerivedData/Build/Products/Release-iphoneos/MirsaSetupLite.app"
test -d "$APP"
STAGING="$(mktemp -d "$OUT/staging.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
mkdir -p "$STAGING/Payload"
ditto "$APP" "$STAGING/Payload/MirsaSetupLite.app"
EXE="$STAGING/Payload/MirsaSetupLite.app/MirsaSetupLite"
xcrun strip -x -S "$EXE"
# No provisioning claim and no installation. iSH signs the test package later
# only after independent review and an explicit device-run approval.
rm -rf "$STAGING/Payload/MirsaSetupLite.app/_CodeSignature"
rm -f "$STAGING/Payload/MirsaSetupLite.app/embedded.mobileprovision"
codesign --force --sign - "$STAGING/Payload/MirsaSetupLite.app"
codesign --verify --strict "$STAGING/Payload/MirsaSetupLite.app"
otool -l "$EXE" > "$OUT/macho-load-commands.txt"
(cd "$STAGING" && zip -9 -q -r "$OUT/Mirsa-Setup-Lite.ipa" Payload)
python3 setup-lite/size_report.py "$OUT/Mirsa-Setup-Lite.ipa" "$OUT/size-report.json" "$OUT/macho-load-commands.txt"
shasum -a 256 "$OUT/Mirsa-Setup-Lite.ipa" > "$OUT/device.sha256"
git rev-parse HEAD > "$OUT/source-revision.txt"
