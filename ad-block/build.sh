#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 ad-block/gen_inc.py
mkdir -p ios-app/AdBlockAssets
if [ "$(uname -s)" = Darwin ]; then
  SDK="${SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
  CC=(xcrun --sdk iphoneos clang)
  LINK=()
else
  : "${SDK:?Set SDK to an Apple iPhoneOS SDK path}"
  CC=(clang-21)
  LINK=(-fuse-ld=lld -Wl,-adhoc_codesign)
fi
"${CC[@]}" -target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib ad-block/MirsaAdBlock.m ad-block/MirsaAdMatch.c -Iad-block -framework Foundation ${LINK[@]+"${LINK[@]}"} -Wl,-install_name,@rpath/MirsaAdBlock.dylib -Wl,-headerpad,4096 -o ios-app/AdBlockAssets/MirsaAdBlock.dylib
