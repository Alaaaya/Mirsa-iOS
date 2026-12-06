#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${OUT:-/tmp/MirsaKeyboardBar.dylib}"
if [ "$(uname -s)" = Darwin ]; then
  SDK="${SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"; CC=(xcrun --sdk iphoneos clang); LINK=()
else
  : "${SDK:?Set SDK to an Apple iPhoneOS SDK path}"; CC=(clang-21); LINK=(-fuse-ld=lld -Wl,-adhoc_codesign)
  if [ -n "${BUILTINS_ARCHIVE:-}" ]; then LINK+=("$BUILTINS_ARCHIVE"); fi
fi
"${CC[@]}" -target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib keyboard-bar/KeyboardBar.m -framework UIKit -framework CoreGraphics -framework Foundation -framework QuartzCore ${LINK[@]+"${LINK[@]}"} -Wl,-install_name,@rpath/MirsaKeyboardBar.dylib -Wl,-headerpad,4096 -o "$OUT"

# Device clang does not ad-hoc sign arm64 dylibs by default on Apple hosts.
# Sign the exact finished bytes before structural gates or bundle embedding.
if [ "$(uname -s)" = Darwin ]; then
  codesign --force --sign - --timestamp=none "$OUT"
  codesign --verify --strict --verbose=2 "$OUT"
fi
