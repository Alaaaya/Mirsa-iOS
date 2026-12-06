#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="${1:-iphoneos}"
case "$sdk" in iphoneos) target=arm64-apple-ios18.0;; iphonesimulator) target=arm64-apple-ios18.0-simulator;; *) exit 2;; esac
out="$PWD/out/$sdk"
app="$out/Payload/MirsaStartupProof.app"
mkdir -p "$app/Frameworks"
sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
cc=(xcrun --sdk "$sdk" clang -target "$target" -isysroot "$sysroot" -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-deprecated-declarations)
frameworks=(-framework Foundation -framework UIKit -framework Security -lsqlite3)
# No real IPA, account data, signing ID or installed application is modified.
"${cc[@]}" -dynamiclib src/Dependency.m "${frameworks[@]}" -Wl,-install_name,@rpath/Dependency.dylib -o "$app/Frameworks/Dependency.dylib"
"${cc[@]}" -dynamiclib src/Later.m "${frameworks[@]}" -Wl,-install_name,@rpath/Later.dylib -o "$app/Frameworks/Later.dylib"
# Start with a real MH_EXECUTE, then use the existing native Rust transformation.
"${cc[@]}" src/Guest.m "${frameworks[@]}" "$app/Frameworks/Dependency.dylib" -Wl,-headerpad,4096 -Wl,-export_dynamic -Wl,-rpath,@executable_path -o "$out/GuestExecutable"
cargo run --locked --manifest-path patcher/Cargo.toml -- "$out/GuestExecutable" "$app/Frameworks/Guest.dylib"
# Xcode-style simulated entitlements belong in __TEXT, not the macOS signature.
# Source: Apple DTS https://developer.apple.com/forums/thread/733449
bootstrap_entitlements=()
eager_entitlements=()
if [ "$sdk" = iphonesimulator ]; then
 python3 - "$out" <<'PYENT'
import plistlib,sys,pathlib
out=pathlib.Path(sys.argv[1])
for label in ("fixture","eager"):
 identifier="MIRSAPROOF.com.mirsa.startupproof."+label
 with (out/(label+"-entitlements.plist")).open("wb") as f:
  plistlib.dump({"application-identifier":identifier,
   "keychain-access-groups":[identifier]},f)
with (out/"signature-entitlements.plist").open("wb") as f:
 plistlib.dump({"com.apple.security.get-task-allow":True},f)
PYENT
 bootstrap_entitlements=(-Wl,-sectcreate,__TEXT,__entitlements,"$out/fixture-entitlements.plist")
 eager_entitlements=(-Wl,-sectcreate,__TEXT,__entitlements,"$out/eager-entitlements.plist")
fi
"${cc[@]}" src/Bootstrap.m src/Gate.c "${frameworks[@]}" -framework LocalAuthentication "${bootstrap_entitlements[@]}" -Wl,-export_dynamic -o "$app/MirsaStartupProof"
python3 - "$app/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],"wb") as f:
 plistlib.dump(dict(CFBundleIdentifier="com.mirsa.startupproof.fixture",CFBundleExecutable="MirsaStartupProof",
 CFBundleName="Mirsa Startup Proof",CFBundleDisplayName="Mirsa Startup Proof",CFBundlePackageType="APPL",
 CFBundleVersion="1",CFBundleShortVersionString="0.1",MinimumOSVersion="18.0",
 LSRequiresIPhoneOS=True,UIDeviceFamily=[1,2],UILaunchScreen={},
 NSFaceIDUsageDescription="Authenticate to open synthetic startup test data."),f)
PY
# The simulator requires valid ad-hoc signatures after the executable patch.
for lib in "$app"/Frameworks/*.dylib; do codesign --force --sign - "$lib"; done
sign_fixture_app() {
 local bundle="$1" identity="$2"
 if [ "$sdk" = iphonesimulator ]; then
   # macOS permits this unrestricted entitlement; iOS identity is simulated in TEXT.
   codesign --force --sign - --identifier "$identity" --entitlements "$out/signature-entitlements.plist" "$bundle"
 else
   # Ad-hoc compile artifact only, needs real iOS profile and identity before use.
   codesign --force --sign - --identifier "$identity" "$bundle"
 fi
 codesign --verify --strict "$bundle"
}
sign_fixture_app "$app" com.mirsa.startupproof.fixture fixture
xcrun --sdk "$sdk" otool -L "$app/MirsaStartupProof" > "$out/bootstrap-imports.txt"
if grep -E 'Guest.dylib|Dependency.dylib|Later.dylib' "$out/bootstrap-imports.txt"; then
 echo 'Eager guest graph is forbidden'; exit 1
fi
(cd "$out" && /usr/bin/zip -qry MirsaStartupProof.ipa Payload)
shasum -a 256 "$out/MirsaStartupProof.ipa" > "$out/SHA256.txt"

# Eager dependency negative control, fixture identity only.
eager="$out/EagerPayload/MirsaStartupEager.app"
mkdir -p "$(dirname "$eager")"
cp -R "$app" "$eager"
"${cc[@]}" src/Bootstrap.m src/Gate.c "${frameworks[@]}" -framework LocalAuthentication \
 "${eager_entitlements[@]}" -Wl,-export_dynamic -Wl,-rpath,@executable_path/Frameworks \
 -Wl,-needed_library,"$eager/Frameworks/Dependency.dylib" -o "$eager/MirsaStartupProof"
python3 - "$eager/Info.plist" <<'PYINFO'
import plistlib,sys
p=sys.argv[1]
v=plistlib.load(open(p,"rb"))
v["CFBundleIdentifier"]="com.mirsa.startupproof.eager"
v["CFBundleDisplayName"]="Mirsa Eager Control"
with open(p,"wb") as f: plistlib.dump(v,f)
PYINFO
sign_fixture_app "$eager" com.mirsa.startupproof.eager eager

if [ "$sdk" = iphonesimulator ]; then
 xcrun --sdk "$sdk" otool -s __TEXT __entitlements "$app/MirsaStartupProof" > "$out/fixture-simulated-entitlements.txt"
 xcrun --sdk "$sdk" otool -s __TEXT __entitlements "$eager/MirsaStartupProof" > "$out/eager-simulated-entitlements.txt"
 codesign -d --entitlements :- "$app" > "$out/fixture-signature-entitlements.plist" 2>/dev/null
fi
