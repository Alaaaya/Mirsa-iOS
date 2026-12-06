#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${OUT:-/tmp/MirsaListMotion.dylib}"
if [ "$(uname -s)" = Darwin ]; then
  SDK="${SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"; CC=(xcrun --sdk iphoneos clang); LINK=()
else
  : "${SDK:?Set SDK to an Apple iPhoneOS SDK path}"; CC=(clang-21); LINK=(-fuse-ld=lld -Wl,-adhoc_codesign)
fi
"${CC[@]}" -target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib list-motion/ListMotion.m -framework UIKit -framework Foundation -framework QuartzCore ${LINK[@]+"${LINK[@]}"} -Wl,-install_name,@rpath/MirsaListMotion.dylib -Wl,-headerpad,4096 -o "$OUT"
