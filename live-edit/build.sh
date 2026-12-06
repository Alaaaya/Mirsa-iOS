#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p ios-app/LiveEditAssets
if [ "$(uname -s)" = Darwin ]; then
  SDK="${SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
  CC=(xcrun --sdk iphoneos clang)
  LINK=()
else
  : "${SDK:?Set SDK to an Apple iPhoneOS SDK path}"
  CC=(clang-21)
  LINK=(-fuse-ld=lld -Wl,-adhoc_codesign)
fi
"${CC[@]}" -target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib live-edit/LiveEdit.m -framework UIKit -framework CoreGraphics -framework QuartzCore -framework Foundation -framework Security -framework LocalAuthentication -framework UniformTypeIdentifiers ${LINK[@]+"${LINK[@]}"} -Wl,-install_name,@rpath/MirsaLiveEdit.dylib -Wl,-headerpad,4096 -o ios-app/LiveEditAssets/MirsaLiveEdit.dylib
