#!/bin/bash
# Runs the real UIKit fixture on an already booted simulator. No network or device use.
set -euo pipefail
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
ARCH=$(uname -m)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mirsa-keyboard-tests.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/KeyboardBarTests.app"
mkdir -p "$APP"
xcrun --sdk iphonesimulator clang -target "$ARCH-apple-ios15.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -O1 -Wall -Wextra -Werror -Wno-deprecated-declarations -Wno-unused-function keyboard-bar/Tests.m -framework UIKit -framework CoreGraphics -framework QuartzCore -framework Foundation -o "$APP/KeyboardBarTests"
python3 - "$APP" <<'PY'
import pathlib,plistlib,sys
p=pathlib.Path(sys.argv[1])/'Info.plist'
p.write_bytes(plistlib.dumps(dict(CFBundleExecutable='KeyboardBarTests',CFBundleIdentifier='com.alaa.mirsa.keyboard.fixture',CFBundleName='KeyboardBarTests',CFBundlePackageType='APPL',CFBundleShortVersionString='1.0',CFBundleVersion='1',MinimumOSVersion='15.0',UIDeviceFamily=[1,2],UILaunchScreen={})))
PY
codesign --force --sign - "$APP"
xcrun simctl bootstatus booted -b
xcrun simctl install booted "$APP"
mkdir -p build/keyboard-fixture
LAUNCH=$(xcrun simctl launch --terminate-running-process --stdout="$PWD/build/keyboard-fixture/stdout.log" --stderr="$PWD/build/keyboard-fixture/stderr.log" booted com.alaa.mirsa.keyboard.fixture)
printf '%s\n' "$LAUNCH" | tee build/keyboard-fixture/launch.log
PID=$(printf '%s\n' "$LAUNCH" | awk '/com.alaa.mirsa.keyboard.fixture:/{print $NF}')
test -n "$PID"
CONTAINER=$(xcrun simctl get_app_container booted com.alaa.mirsa.keyboard.fixture data)
if python3 - "$CONTAINER/Documents/KeyboardBarTests.json" "$PID" "$PWD/build/keyboard-fixture" <<'PYRESULT'
import json,pathlib,sys,time,subprocess,os
p=pathlib.Path(sys.argv[1]);pid=int(sys.argv[2]);out=pathlib.Path(sys.argv[3])
start=time.monotonic();sampled=False
while time.monotonic()-start < 90:
 if p.exists(): break
 try: os.kill(pid,0)
 except ProcessLookupError: raise SystemExit('UIKit fixture process exited before writing result')
 if not sampled and time.monotonic()-start >= 35:
  sampled=True
  with (out/'sample-command.log').open('w') as log:
   try:
    subprocess.run(['/bin/ps','-p',str(pid),'-o','pid,stat,%cpu,etime,command'],stdout=log,stderr=log,timeout=5)
    result=subprocess.run(['/usr/bin/sample',str(pid),'3','-file',str(out/'main-thread-sample.txt')],stdout=log,stderr=log,timeout=12)
    log.write('sample exit='+str(result.returncode)+'\n')
   except (subprocess.TimeoutExpired,OSError) as error: log.write(str(error)+'\n')
 time.sleep(1)
else: raise SystemExit('UIKit fixture did not produce its result within the unchanged 90-second bound')
result=json.loads(p.read_text());print(json.dumps(result,indent=2))
assert result.get('passed') == 1 and not result.get('failures') and result.get('checks') == 50,result
PYRESULT
then
  cp "$CONTAINER/Documents/KeyboardBarTests.json" build/keyboard-fixture/result.json
else
  test ! -f "$CONTAINER/Documents/KeyboardBarProgress.json" || cp "$CONTAINER/Documents/KeyboardBarProgress.json" build/keyboard-fixture/progress.json
  test ! -f "$CONTAINER/Documents/KeyboardBarTests.json" || cp "$CONTAINER/Documents/KeyboardBarTests.json" build/keyboard-fixture/result.json
  find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 2 -type f -name 'KeyboardBarTests*' -exec cp {} build/keyboard-fixture/ \; 2>/dev/null || true
  python3 - "$PWD/build/keyboard-fixture" <<'PYLOG'
import pathlib,subprocess,sys
with (pathlib.Path(sys.argv[1])/'simulator.log').open('w') as log:
 try: subprocess.run(['xcrun','simctl','spawn','booted','log','show','--last','3m','--style','compact','--predicate','process == "KeyboardBarTests"'],stdout=log,stderr=log,timeout=15)
 except (subprocess.TimeoutExpired,OSError) as error: log.write(str(error))
PYLOG
  cat build/keyboard-fixture/*.log build/keyboard-fixture/*.json 2>/dev/null || true
  exit 1
fi
