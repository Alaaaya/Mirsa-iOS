set -euo pipefail
mkdir -p out
for SRC in live-edit/LiveEdit.m MirsaInspector.m; do
 NAME=$(basename "$SRC" .m); [ "$NAME" != LiveEdit ] || NAME=MirsaLiveEdit
 xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -dynamiclib "$SRC" -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Security -framework LocalAuthentication -framework UniformTypeIdentifiers -install_name "@rpath/$NAME.dylib" -o "out/$NAME.dylib"
 codesign -s - out/$NAME.dylib
 codesign --verify --strict out/$NAME.dylib
done
shasum -a 256 out/*.dylib > out/SHA256.txt
