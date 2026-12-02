#!/bin/bash
set -euo pipefail
umask 077
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?explicit new output directory required}"
# This script only compiles. No identity, Keychain, account, signing or install.
test "$(uname -s)" = Darwin || { echo 'A macOS runner and iPhoneOS SDK are required.' >&2; exit 2; }
test ! -e "$OUT" || { echo 'Refusing existing output.' >&2; exit 2; }
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir -p "$OUT/Payload/MirsaSigncheck.app"
cp "$ROOT/app/Info.plist" "$OUT/Payload/MirsaSigncheck.app/Info.plist"
xcrun --sdk iphoneos clang -arch arm64 -isysroot "$SDK" \
  -miphoneos-version-min=15.0 -Wall -Wextra -Werror \
  -Wl,-headerpad,0x4000 -Wl,-no_adhoc_codesign \
  "$ROOT/app/main.c" -o "$OUT/Payload/MirsaSigncheck.app/MirsaSigncheck"
printf 'Unsigned signing-only own app. NOT DEVICE VALID. No launch test.\n' > "$OUT/Payload/MirsaSigncheck.app/NOT-INSTALLABLE.txt"
file "$OUT/Payload/MirsaSigncheck.app/MirsaSigncheck"
shasum -a 256 "$OUT/Payload/MirsaSigncheck.app/MirsaSigncheck"
