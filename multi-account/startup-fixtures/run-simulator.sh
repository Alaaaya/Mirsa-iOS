#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
: "${SIMULATOR_UDID:?Select an arm64 iOS simulator}"
app="$PWD/out/iphonesimulator/Payload/MirsaStartupProof.app"
bundle=com.mirsa.startupproof.fixture
capture_diagnostics() {
 status=$?
 if [ "$status" -ne 0 ]; then
   xcrun simctl spawn "$SIMULATOR_UDID" log show --last 10m --style compact --predicate 'process == "MirsaStartupProof" OR process == "amfid" OR process == "runningboardd" OR process == "SpringBoard" OR process == "securityd"' > out/iphonesimulator/runtime-diagnostics.txt 2>&1 || true
   mkdir -p out/iphonesimulator/crashes
   find "$HOME/Library/Logs/DiagnosticReports" -name '*MirsaStartup*' -type f -exec cp {} out/iphonesimulator/crashes/ \; || true
 fi
 exit "$status"
}
trap capture_diagnostics EXIT
xcrun simctl bootstatus "$SIMULATOR_UDID" -b
xcrun simctl install "$SIMULATOR_UDID" "$app"
for decision in deny allow; do
 xcrun simctl terminate "$SIMULATOR_UDID" "$bundle" 2>/dev/null || true
 data=$(xcrun simctl get_app_container "$SIMULATOR_UDID" "$bundle" data)
 rm -f "$data/Documents/result.json"
 xcrun simctl launch "$SIMULATOR_UDID" "$bundle" "--fixture-$decision"
 for ((i=0;i<60;i++)); do
   test ! -f "$data/Documents/result.json" || break
   sleep 1
 done
 cp "$data/Documents/result.json" "out/iphonesimulator/$decision.json"
 python3 - "out/iphonesimulator/$decision.json" "$decision" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]))
assert r["passed"] is True,r
assert r["allowed"] == (sys.argv[2]=="allow"),r
print(json.dumps(r,ensure_ascii=False))
PY
done

# Negative control must demonstrate that eager imports ran before authorization.
eager=com.mirsa.startupproof.eager
xcrun simctl install "$SIMULATOR_UDID" "$PWD/out/iphonesimulator/EagerPayload/MirsaStartupEager.app"
xcrun simctl launch "$SIMULATOR_UDID" "$eager" --fixture-deny
data=$(xcrun simctl get_app_container "$SIMULATOR_UDID" "$eager" data)
for ((i=0;i<60;i++)); do
 test ! -f "$data/Documents/result.json" || break
 sleep 1
done
cp "$data/Documents/result.json" out/iphonesimulator/eager.json
python3 - out/iphonesimulator/eager.json <<'PYRESULT'
import json,sys
r=json.load(open(sys.argv[1]))
assert r["passed"] is False,r
assert r["unauthorizedProbes"]>=2,r
assert {"dependency-ctor","dependency-load"} <= set(r["beforeAuthorization"]),r
assert r["events"]["dependency-ctor"] is False,r
assert r["events"]["dependency-load"] is False,r
assert r["error"]=="Eager guest graph or fixture seeding failure",r
print("Eager dependency negative control detected",r)
PYRESULT
