#!/bin/bash
set -euo pipefail

CONFIG="${1:-Release}"

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

echo "==> Building Mirsa ($CONFIG)..."
# CI may reuse compiler outputs; local/release callers retain clean-build defaults.
BUILD_ACTIONS=(clean build)
if [ "${MIRSA_INCREMENTAL_BUILD:-0}" = "1" ]; then
    BUILD_ACTIONS=(build)
else
    rm -rf build/DerivedData
fi
# Always package from fresh staging, never from cached IPA/app copies.
rm -rf build/Payload build/*.app build/*.ipa
mkdir -p build

xcodebuild -project Mirsa.xcodeproj \
    -scheme Mirsa \
    -configuration "$CONFIG" \
    -derivedDataPath build/DerivedData \
    -destination 'generic/platform=iOS' \
    "${BUILD_ACTIONS[@]}" \
    CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGN_ENTITLEMENTS="" CODE_SIGNING_ALLOWED="NO"

APP_PATH="$(find build/DerivedData/Build/Products -name "Mirsa.app" -type d | head -n 1)"
if [ -z "$APP_PATH" ] || [ ! -d "$APP_PATH" ]; then
    echo "Error: Mirsa.app not found in DerivedData"
    exit 1
fi

echo "==> Packaging IPA..."
cp -R "$APP_PATH" build/Mirsa.app

# CI stamps the actual packaged parent and extensions, independently of marketing versions.
if [ -n "${GITHUB_RUN_NUMBER:-}" ]; then
    python3 scripts/stamp_ci_build.py build/Mirsa.app
fi

# Clean any existing signature
rm -rf build/Mirsa.app/_CodeSignature
rm -rf build/Mirsa.app/embedded.mobileprovision

# Control library for the container signer self-test.
mkdir -p build/Mirsa.app/Frameworks
xcrun -sdk iphoneos clang -arch arm64 -dynamiclib -miphoneos-version-min=16.0 \
    -install_name @rpath/MirsaProbe.dylib -o build/Mirsa.app/Frameworks/MirsaProbe.dylib ios-app/Probe/probe.c

# Preserve a minimal own-app group in the delivered executable, matching the
# device-proven access path. This is not a provisioning grant.
cat > build/MirsaWallpaper.entitlements <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>group.com.alaa.mirsa</string></array></dict></plist>
PLIST
# Device CI disables Xcode signing. Sign the explicitly embedded dynamic encoder
# before sealing the parent app; never package an unresolved runtime dependency.
MP3_FRAMEWORK="build/Mirsa.app/Frameworks/SigningMP3Codec.framework"
test -s "$MP3_FRAMEWORK/SigningMP3Codec"
codesign --force --sign - "$MP3_FRAMEWORK"
codesign --verify --strict "$MP3_FRAMEWORK"
# Existing MirsaLiveActivity extension (widgets + live activities) shares the same own app group.
if [ -d "build/Mirsa.app/PlugIns/MirsaLiveActivity.appex" ]; then
    codesign --force --sign - --entitlements build/MirsaWallpaper.entitlements "build/Mirsa.app/PlugIns/MirsaLiveActivity.appex"
    codesign --verify --strict "build/Mirsa.app/PlugIns/MirsaLiveActivity.appex"
fi
codesign --force --sign - --entitlements build/MirsaWallpaper.entitlements build/Mirsa.app
codesign --verify --strict build/Mirsa.app
codesign -d --entitlements :- build/Mirsa.app > build/wallpaper-signature.plist
python3 - <<'VERIFY'
import plistlib
with open("build/wallpaper-signature.plist", "rb") as f:
    assert plistlib.load(f) == {"com.apple.security.application-groups": ["group.com.alaa.mirsa"]}
print("WALLPAPER OWN GROUP SIGNATURE PASS; no debug entitlement")
VERIFY

mkdir -p build/Payload
cp -R build/Mirsa.app build/Payload/Mirsa.app

cd build
zip -qr "Mirsa.ipa" Payload
rm -rf Payload Mirsa.app

echo "==> Done! IPA generated at: $ROOT/build/Mirsa.ipa"
ls -lh "$ROOT/build/Mirsa.ipa"
python3 "$ROOT/scripts/verify_mirsa_ipa.py" "$ROOT/build/Mirsa.ipa"

python3 "$ROOT/scripts/verify-mp3-codec-ipa.py" "$ROOT/build/Mirsa.ipa"

# Keep corresponding LGPL source available beside the IPA, never in app resources.
(cd "$ROOT/vendor" && zip -qr "$ROOT/build/SigningMP3Codec-source.zip" SigningMP3Codec -x '*/.build/*' '*/.swiftpm/*' '*/.DS_Store')
