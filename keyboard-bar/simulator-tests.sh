#!/bin/bash
# Runs the real UIKit fixture on an already booted simulator. No network or device use.
set -euo pipefail
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
ARCH=$(uname -m)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mirsa-keyboard-tests.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/KeyboardBarTests.app"
mkdir -p "$APP"
xcrun --sdk iphonesimulator clang -target "$ARCH-apple-ios15.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -O1 -Wall -Wextra -Werror -Wno-deprecated-declarations -Wno-unused-function keyboard-bar/Tests.m -framework UIKit -framework CoreGraphics -framework QuartzCore -framework Foundation -o "$APP/KeyboardBarTests"
python3 - "$APP" <<'PY'
import pathlib,plistlib,sys
p=pathlib.Path(sys.argv[1])/'Info.plist'
p.write_bytes(plistlib.dumps(dict(CFBundleExecutable='KeyboardBarTests',CFBundleIdentifier='com.alaa.mirsa.keyboard.fixture',CFBundleName='KeyboardBarTests',CFBundlePackageType='APPL',CFBundleShortVersionString='1.0',CFBundleVersion='1',MinimumOSVersion='15.0',UIDeviceFamily=[1,2],UILaunchScreen={})))
PY
codesign --force --sign - "$APP"
xcrun simctl bootstatus booted -b
xcrun simctl install booted "$APP"
xcrun simctl launch booted com.alaa.mirsa.keyboard.fixture
CONTAINER=$(xcrun simctl get_app_container booted com.alaa.mirsa.keyboard.fixture data)
python3 - "$CONTAINER/Documents/KeyboardBarTests.json" <<'PY'
import json,pathlib,sys,time
p=pathlib.Path(sys.argv[1])
for _ in range(90):
 if p.exists(): break
 time.sleep(1)
else: raise SystemExit('UIKit fixture did not produce its result')
result=json.loads(p.read_text());print(json.dumps(result,indent=2));assert result['passed'],result
PY
