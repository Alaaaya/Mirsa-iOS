#!/bin/bash
# Runs the real UIKit fixture on an already booted simulator. No network or device use.
set -euo pipefail
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
ARCH=$(uname -m)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mirsa-keyboard-tests.XXXXXX")
# Whole-lifecycle watchdog: every external command has its own timeout and the entire script is killed after 1320s (central bounds the whole script at 1330s).
to(){ local secs=$1; shift; python3 - "$secs" "$@" <<'PYTO'
import subprocess,sys,time,shlex
print("STAGE timeout="+sys.argv[1]+"s "+shlex.join(sys.argv[2:]),file=sys.stderr,flush=True)
try: sys.exit(subprocess.run(sys.argv[2:],timeout=float(sys.argv[1])).returncode)
except subprocess.TimeoutExpired: print('TIMEOUT after',sys.argv[1],'s:',' '.join(sys.argv[2:])[:200],file=sys.stderr); sys.exit(124)
PYTO
}
SELF=$$
( sleep 1320; echo 'keyboard fixture lifecycle exceeded 1320s' >&2; pkill -P $SELF 2>/dev/null; kill -TERM $SELF 2>/dev/null ) &
WATCHDOG=$!
cleanup(){
  kill $WATCHDOG 2>/dev/null || true
  if [ -n "${CONTAINER:-}" ]; then
    mkdir -p build/keyboard-fixture
    for f in KeyboardBarProgress.json KeyboardBarTests.json FileProtectionObservation.json; do
      test ! -f "$CONTAINER/Documents/$f" || cp "$CONTAINER/Documents/$f" "build/keyboard-fixture/$f"
    done
  fi
 to 3 xcrun simctl terminate booted com.alaa.mirsa.keyboard.fixture >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
APP="$WORK/KeyboardBarTests.app"
mkdir -p "$APP"
to 300 xcrun --sdk iphonesimulator clang -target "$ARCH-apple-ios15.0-simulator" -isysroot "$SDK" -fobjc-arc -fblocks -O1 -Wall -Wextra -Werror -Wno-deprecated-declarations -Wno-unused-function keyboard-bar/Tests.m -framework UIKit -framework CoreGraphics -framework QuartzCore -framework Foundation -o "$APP/KeyboardBarTests"
python3 - "$APP" <<'PY'
import pathlib,plistlib,sys
p=pathlib.Path(sys.argv[1])/'Info.plist'
p.write_bytes(plistlib.dumps(dict(CFBundleExecutable='KeyboardBarTests',CFBundleIdentifier='com.alaa.mirsa.keyboard.fixture',CFBundleName='KeyboardBarTests',CFBundlePackageType='APPL',CFBundleShortVersionString='1.0',CFBundleVersion='1',MinimumOSVersion='15.0',UIDeviceFamily=[1,2],UILaunchScreen={})))
PY
to 8 codesign --force --sign - "$APP"
# The real software keyboard must be visible: disconnect the simulator hardware keyboard before launch.
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false || true
# Compile the cold simulator SDK before boot to avoid competing with data migration.
# CI selects one device; local callers can still use an already-booted simulator.
if [ -n "${MIRSA_FIXTURE_DEVICE:-}" ]; then
  to 45 xcrun simctl boot "$MIRSA_FIXTURE_DEVICE" || true
  to 420 xcrun simctl bootstatus "$MIRSA_FIXTURE_DEVICE" -b
else
  to 30 xcrun simctl bootstatus booted -b
fi
to 420 xcrun simctl install booted "$APP"
mkdir -p build/keyboard-fixture
CONTAINER=$(to 20 xcrun simctl get_app_container booted com.alaa.mirsa.keyboard.fixture data)
LAUNCH=$(to 120 xcrun simctl launch --terminate-running-process --stdout="$PWD/build/keyboard-fixture/stdout.log" --stderr="$PWD/build/keyboard-fixture/stderr.log" booted com.alaa.mirsa.keyboard.fixture)
printf '%s\n' "$LAUNCH" | tee build/keyboard-fixture/launch.log
PID=$(printf '%s\n' "$LAUNCH" | awk '/com.alaa.mirsa.keyboard.fixture:/{print $NF}')
test -n "$PID"
if python3 - "$CONTAINER/Documents/KeyboardBarTests.json" "$PID" "$PWD/build/keyboard-fixture" <<'PYRESULT'
import json,pathlib,sys,time,subprocess,os
p=pathlib.Path(sys.argv[1]);pid=int(sys.argv[2]);out=pathlib.Path(sys.argv[3]);docs=p.parent
shots=set()
start=time.monotonic();sampled=False
while time.monotonic()-start < 60:
 if p.exists(): break
 for name in ('single','double'):
  if name not in shots and (docs/('shot-%s.ready'%name)).exists():
   subprocess.run(['xcrun','simctl','io','booted','screenshot',str(out/('keyboard-%s.png'%name))],check=True,timeout=20);shots.add(name);(docs/('shot-%s.done'%name)).write_text('done')
 try: os.kill(pid,0)
 except ProcessLookupError: raise SystemExit('UIKit fixture process exited before writing result')
 if not sampled and time.monotonic()-start >= 10:
  sampled=True
  with (out/'sample-command.log').open('w') as log:
   try:
    subprocess.run(['/bin/ps','-p',str(pid),'-o','pid,stat,%cpu,etime,command'],stdout=log,stderr=log,timeout=5)
    result=subprocess.run(['/usr/bin/sample',str(pid),'3','-file',str(out/'main-thread-sample.txt')],stdout=log,stderr=log,timeout=12)
    log.write('sample exit='+str(result.returncode)+'\n')
   except (subprocess.TimeoutExpired,OSError) as error: log.write(str(error)+'\n')
 time.sleep(1)
else: raise SystemExit('UIKit fixture did not produce its result within the 60-second fixture bound within the 1330-second script budget')
result=json.loads(p.read_text());print(json.dumps(result,indent=2))
assert result.get('passed') == 1 and not result.get('failures') and result.get('checks',0) >= 117 and shots == {'single','double'} and all((out/('keyboard-%s.png'%n)).stat().st_size > 10000 for n in shots),result
PYRESULT
then
  cp "$CONTAINER/Documents/KeyboardBarTests.json" build/keyboard-fixture/result.json
  cp "$CONTAINER/Documents/RowFrameDump.json" build/keyboard-fixture/row-frame-dump.json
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
  python3 scripts/print-keyboard-fixture-diagnostics.py build/keyboard-fixture || true
  exit 1
fi
