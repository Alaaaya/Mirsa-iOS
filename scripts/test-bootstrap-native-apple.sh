#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mirsa-bootstrap-native.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# Bundle identity is required by production scope validation.
mkdir -p "$WORK/Fixture.app/Contents/MacOS"
cat > "$WORK/Fixture.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.mirsa.fixture.bootstrap</string><key>CFBundleExecutable</key><string>Fixture</string></dict></plist>
PLIST
xcrun clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-deprecated-declarations "$ROOT/scripts/bootstrap-fixture/NativeBootstrapFixture.m" -framework Foundation -framework Security -o "$WORK/Fixture.app/Contents/MacOS/Fixture"
"$WORK/Fixture.app/Contents/MacOS/Fixture"
