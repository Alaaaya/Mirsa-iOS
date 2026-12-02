#!/bin/sh
set -eu
cd "$(dirname "$0")"
# LLVM clang + ld64.lld cross-compile this no-header, no-UI C app.
# The .tbd is only a link-time stub for iOS's real libSystem, never shipped.
clang -target arm64-apple-ios15.0 -fuse-ld=/usr/lib/llvm-18/bin/ld64.lld -nostdlib \
 -isysroot "$PWD/build-sdk" -Wl,-platform_version,ios,15.0,26.0 \
 -Wl,-headerpad,0x4000 -Wl,-no_adhoc_codesign -Wl,-e,_main -lSystem \
 app/main.c -o app/MirsaSigncheck
python3 - <<'PY'
import zipfile
with zipfile.ZipFile('testapp-unsigned.ipa','w',zipfile.ZIP_DEFLATED) as z:
 for f in ['Info.plist','MirsaSigncheck']:z.write('app/'+f,'Payload/MirsaSigncheck.app/'+f)
PY
