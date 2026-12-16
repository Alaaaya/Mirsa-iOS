set -euo pipefail
mkdir -p out
for SRC in live-edit/LiveEdit.m MirsaInspector.m; do
 NAME=$(basename "$SRC" .m); [ "$NAME" != LiveEdit ] || NAME=MirsaLiveEdit
 xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib "$SRC" -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Security -framework LocalAuthentication -framework UniformTypeIdentifiers -install_name "@rpath/$NAME.dylib" -o "out/$NAME.dylib"
 codesign -s - out/$NAME.dylib
 codesign --verify --strict out/$NAME.dylib
done
shasum -a 256 out/*.dylib > out/SHA256.txt
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
APP=out/ScreenExportTest.app
mkdir -p "$APP"
for SRC in live-edit/LiveEdit.m MirsaInspector.m; do
 NAME=$(basename "$SRC" .m); [ "$NAME" != LiveEdit ] || NAME=MirsaLiveEdit
 xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -isysroot "$SDK" -fobjc-arc -fblocks -O2 -Wno-deprecated-declarations -dynamiclib "$SRC" -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Security -framework LocalAuthentication -framework UniformTypeIdentifiers -o "$APP/$NAME.dylib"
done
cat > out/Fixture.swift <<'SWIFT'
import Foundation
@objc(MISwiftFixture) public class MISwiftFixture: NSObject {}
public class NativeSwiftFixture: NSObject {}
SWIFT
xcrun --sdk iphonesimulator swiftc -sdk "$SDK" -target arm64-apple-ios18.0-simulator -emit-library -module-name MIExportFixture out/Fixture.swift -o "$APP/MIExportFixture.dylib"
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -isysroot "$SDK" -fobjc-arc -fblocks -Wno-deprecated-declarations ScreenExportTest.m -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -o "$APP/ScreenExportTest"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.mirsa.screenexporttest</string><key>CFBundleExecutable</key><string>ScreenExportTest</string><key>CFBundleName</key><string>ScreenExportTest</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1</string><key>LSRequiresIPhoneOS</key><true/></dict></plist>
PLIST
codesign --force --deep -s - "$APP"
DEVICE=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for g in json.load(sys.stdin)["devices"].values() for d in g if d["name"].startswith("iPhone")))')
xcrun simctl boot "$DEVICE" || true
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" "$APP"
xcrun simctl launch "$DEVICE" com.mirsa.screenexporttest
CONTAINER=$(xcrun simctl get_app_container "$DEVICE" com.mirsa.screenexporttest data)
# The simulator app produces this marker synchronously at launch.
python3 - "$CONTAINER" <<'PY'
import pathlib,sys,time
p=pathlib.Path(sys.argv[1])/'Documents/result.txt'
for _ in range(120):
 if p.exists():break
 time.sleep(0.25)
assert p.read_text()=='PASS'
PY
cp "$CONTAINER/Documents/result.txt" out/simulator-result.txt
cp "$CONTAINER/Documents/screen-fixture.json" out/screen-fixture.json
cp "$CONTAINER/Documents/collector-fixture.json" out/collector-fixture.json
xcrun lipo out/MirsaLiveEdit.dylib -verify_arch arm64
xcrun lipo out/MirsaInspector.dylib -verify_arch arm64
