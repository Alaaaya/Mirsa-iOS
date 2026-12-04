#!/bin/bash
# Strip only the main executable before signing. Nested dylibs and their
# dependency order remain untouched. Keep the original symbols out of the IPA.
set -euo pipefail
APP="${1:?app path required}"
OUT="${2:?debug output directory required}"
mkdir -p "$OUT"
EXEC=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Info.plist")
BIN="$APP/$EXEC"
cp "$BIN" "$OUT/$EXEC.unstripped"
xcrun dwarfdump --uuid "$BIN" > "$OUT/uuid.before"
xcrun otool -L "$BIN" | tail -n +2 > "$OUT/dependencies.before"
# dSYM is useful where the runner still has object files. Retain the original
# executable as well, since downloaded Setup IPAs do not carry those objects.
xcrun dsymutil "$BIN" -o "$OUT/$EXEC.dSYM" 2> "$OUT/dsymutil.log"
xcrun strip -S -x "$BIN"
xcrun dwarfdump --uuid "$BIN" > "$OUT/uuid.after"
xcrun otool -L "$BIN" | tail -n +2 > "$OUT/dependencies.after"
cmp "$OUT/dependencies.before" "$OUT/dependencies.after"
cmp "$OUT/uuid.before" "$OUT/uuid.after"
python3 - "$OUT/$EXEC.unstripped" "$BIN" "$OUT/sizes.json" <<'PY'
import json,pathlib,sys
before,after,out=map(pathlib.Path,sys.argv[1:])
a,b=before.stat().st_size,after.stat().st_size
assert b <= a, (a,b)
out.write_text(json.dumps(dict(binary_before_bytes=a,binary_after_bytes=b,saved_bytes=a-b),indent=2))
print(out.read_text())
PY
