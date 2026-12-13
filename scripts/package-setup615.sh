#!/bin/bash
set -e
VER="6.1.5"
rm -rf setup && mkdir setup && cd setup
unzip -q ../build/Mirsa.ipa
P=$(ls -d Payload/*.app)/Info.plist
PB=/usr/libexec/PlistBuddy
# Extension bundle IDs must remain prefixed by the containing app ID.
# Keep extension versions in sync with Setup as well.
python3 - "$P" "$VER" <<'PYSETUP'
import pathlib, plistlib, sys
parent = pathlib.Path(sys.argv[1])
old_id = plistlib.loads(parent.read_bytes())["CFBundleIdentifier"]
for info in parent.parent.glob("PlugIns/**/*.appex/Info.plist"):
    data = plistlib.loads(info.read_bytes())
    bundle_id = data["CFBundleIdentifier"]
    if not bundle_id.startswith(old_id + "."):
        raise SystemExit("Extension identifier is not prefixed by its parent")
    data["CFBundleIdentifier"] = "com.alaa.mirsa.setup" + bundle_id[len(old_id):]
    data["CFBundleShortVersionString"] = sys.argv[2]
    data["CFBundleVersion"] = plistlib.loads(parent.read_bytes())["CFBundleVersion"]
    info.write_bytes(plistlib.dumps(data))
PYSETUP
# Setup must never claim the Mirsa-only container launch scheme.
python3 - "$P" <<'PYURL'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1]); d = plistlib.loads(p.read_bytes())
d["CFBundleURLTypes"] = [t for t in d.get("CFBundleURLTypes", []) if "mirsa-container" not in t.get("CFBundleURLSchemes", [])]
p.write_bytes(plistlib.dumps(d))
PYURL
$PB -c "Set :CFBundleIdentifier com.alaa.mirsa.setup" "$P"
$PB -c "Set :CFBundleDisplayName Mirsa Setup" "$P" || $PB -c "Add :CFBundleDisplayName string Mirsa Setup" "$P"
$PB -c "Set :CFBundleName Mirsa Setup" "$P"
$PB -c "Delete :MirsaSetupMode" "$P" 2>/dev/null || true
$PB -c "Add :MirsaSetupMode bool true" "$P"
$PB -c "Set :CFBundleShortVersionString $VER" "$P"
python3 - "$P" <<'PYVERSION'
import pathlib,plistlib,sys
p=pathlib.Path(sys.argv[1])
for f in [p]+list(p.parent.glob("PlugIns/**/*.appex/Info.plist")):
    d=plistlib.loads(f.read_bytes());d["CFBundleVersion"]="6.1.5";f.write_bytes(plistlib.dumps(d))
PYVERSION
# Payload is fetched and verified before embedding, never rebuilt or re-signed here.
cp ../build/MirsaEmbedded46.ipa "$(dirname "$P")/MirsaEmbedded46.ipa"
zip -qry ../build/Mirsa-Setup.ipa Payload
cd ..
