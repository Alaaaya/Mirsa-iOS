#!/bin/bash
# macOS/Xcode fixture smoke. Does not change shipped empty table.
set -euo pipefail
cd "$(dirname "$0")"
# CoreSimulator remaps /var paths for Foundation file reads. Keep the dylib and
# its real adjacent override under the workspace, not macOS /var/folders TMPDIR.
TMP=$(mktemp -d "$PWD/.simulator-smoke.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
cp fixtures/ActivationPublicVector.json "$TMP/"
cp RuntimeTranslate.m LocalTemplates.h Online.h OnlineMerge.h Bootstrap.h Activation.h ActivationKey.h Banner.h Bidi.h Tokens.h fishhook.[ch] Smoke.m NativePolicySmoke.m NativeRefreshSmoke.m NativeForegroundSmoke.m "$TMP/"
cd "$TMP"
python3 - <<'PY'
import json
from pathlib import Path
# Compile the production empty baseline. Only the offline launch has a per-app override.
d=json.dumps({"translations":{},"substrings":{},"regex":[]}).encode()
Path("offline-dictionary.json").write_text(json.dumps({"translations":{"取消":"إلغاء","确定":"تأكيد","设置":"الإعدادات"},"substrings":{},"regex":[]}))
Path("Table.h").write_text("static const unsigned char runtime_table[]={"+",".join(map(str,d))+"};\nstatic const unsigned long runtime_table_len=sizeof(runtime_table);\n")
PY
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
ARCH=$(uname -m)
xcrun clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -Wall -Wextra -Werror -dynamiclib RuntimeTranslate.m fishhook.c -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics -framework Security -o MirsaTranslate.dylib
xcrun clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks Smoke.m -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics -framework Security -o smoke
DEVICE=$(xcrun simctl list devices available -j | python3 -c 'import json,sys;print(next(d["udid"] for g in json.load(sys.stdin)["devices"].values() for d in g if "iPhone" in d["name"]))')
xcrun simctl boot "$DEVICE" || true
xcrun simctl bootstatus "$DEVICE" -b
# Separate processes prove both constructor paths without test-only production overrides.
xcrun simctl spawn "$DEVICE" "$TMP/smoke" "$TMP/MirsaTranslate.dylib" inactive
mv offline-dictionary.json MirsaTranslations.json
xcrun simctl spawn "$DEVICE" "$TMP/smoke" "$TMP/MirsaTranslate.dylib" offline
# Included-source fixtures below must also start from the production empty baseline.
mv MirsaTranslations.json offline-dictionary.json

xcrun clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -Wall -Wextra -Werror NativePolicySmoke.m fishhook.c -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics -framework Security -o policy-smoke
# Mutation removes only the fixture cancellation guard. It must abort at the
# deterministic first-chunk assertion, before any dictionary/network scenario.
xcrun clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -Wall -Wextra -Werror -DMIRSA_FIXTURE_NEGATIVE_CANCEL=1 NativePolicySmoke.m fishhook.c -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics -framework Security -o policy-smoke-negative
set +e
xcrun simctl spawn "$DEVICE" "$TMP/policy-smoke-negative" "$TMP/ActivationPublicVector.json" > "$TMP/cancel-negative.log" 2>&1
negative_status=$?
set -e
cat "$TMP/cancel-negative.log"
test "$negative_status" -eq 134
grep -F 'client.chunks==1 && !client.finished' "$TMP/cancel-negative.log"
echo 'Native fixture cancellation negative control rejected ignored cancellation'
xcrun simctl spawn "$DEVICE" "$TMP/policy-smoke" "$TMP/ActivationPublicVector.json"

xcrun clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -Wall -Wextra -Werror NativeRefreshSmoke.m fishhook.c -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics -framework Security -o refresh-smoke
xcrun simctl spawn "$DEVICE" "$TMP/refresh-smoke" "$TMP/ActivationPublicVector.json"

xcrun clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -Wall -Wextra -Werror NativeForegroundSmoke.m fishhook.c -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics -framework Security -o foreground-smoke
xcrun simctl spawn "$DEVICE" "$TMP/foreground-smoke" "$TMP/ActivationPublicVector.json"
