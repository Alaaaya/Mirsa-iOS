#!/bin/bash
# Builds MirsaAppLock.dylib and MirsaLongShot.dylib into ios-app/AddonAssets and runs the host core tests.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=ios-app/AddonAssets; mkdir -p "$OUT"
clang ${HOSTCC:-} -Wall -Wextra -Werror -O1 addons-lock-shot/core_tests.c -lm -o "${TMPDIR:-/tmp}/mirsa-addon-core-tests" 2>/dev/null || clang-21 -Wall -Wextra -Werror -O1 addons-lock-shot/core_tests.c -lm -o "${TMPDIR:-/tmp}/mirsa-addon-core-tests"
"${TMPDIR:-/tmp}/mirsa-addon-core-tests"
if [ "$(uname -s)" = Darwin ]; then
  SDK="${SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"; CC=(xcrun --sdk iphoneos clang); LINK=()
else
  : "${SDK:?Set SDK to an Apple iPhoneOS SDK path}"; CC=(clang-21); LINK=(-fuse-ld=lld -Wl,-adhoc_codesign)
fi
F=(-target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib)
"${CC[@]}" "${F[@]}" addons-lock-shot/AppLock.m -framework UIKit -framework Foundation -framework LocalAuthentication ${LINK[@]+"${LINK[@]}"} -Wl,-install_name,@rpath/MirsaAppLock.dylib -Wl,-headerpad,4096 -o "$OUT/MirsaAppLock.dylib"
"${CC[@]}" "${F[@]}" addons-lock-shot/LongShot.m -framework UIKit -framework Foundation -framework Photos -framework ImageIO -framework CoreGraphics -framework UniformTypeIdentifiers ${LINK[@]+"${LINK[@]}"} -Wl,-install_name,@rpath/MirsaLongShot.dylib -Wl,-headerpad,4096 -o "$OUT/MirsaLongShot.dylib"
