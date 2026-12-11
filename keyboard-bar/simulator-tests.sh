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
started=time.monotonic()
print("STAGE timeout="+sys.argv[1]+"s "+shlex.join(sys.argv[2:]),file=sys.stderr,flush=True)
try:
 result=subprocess.run(sys.argv[2:],timeout=float(sys.argv[1])).returncode
 print("STAGE_END status=%d elapsed=%.3f"%(result,time.monotonic()-started),file=sys.stderr,flush=True)
 sys.exit(result)
except subprocess.TimeoutExpired: print('TIMEOUT after',sys.argv[1],'s:',' '.join(sys.argv[2:])[:200],file=sys.stderr); sys.exit(124)
PYTO
}
TARGET="${MIRSA_FIXTURE_DEVICE:-booted}"
export MIRSA_KEYBOARD_TARGET="$TARGET"
mkdir -p build/keyboard-fixture
printf 'Selected keyboard fixture device %s\n' "$TARGET" >&2
SELF=$$
( sleep 1320; echo 'keyboard fixture lifecycle exceeded 1320s' >&2; pkill -P $SELF 2>/dev/null; kill -TERM $SELF 2>/dev/null ) &
WATCHDOG=$!
cleanup(){
  result=$?
  if [ "$result" -ne 0 ]; then
    # Passive, finite service evidence. Never retry, synthesize a container, or launch after failure.
    to 8 xcrun simctl list devices -j >build/keyboard-fixture/failure-devices.json 2>&1 || true
    to 8 xcrun simctl spawn "$TARGET" launchctl print system >build/keyboard-fixture/failure-services.log 2>&1 || true
  fi
  kill $WATCHDOG 2>/dev/null || true
  if [ -n "${CONTAINER:-}" ]; then
    mkdir -p build/keyboard-fixture
    for f in KeyboardBarProgress.json KeyboardBarTests.json FileProtectionObservation.json readiness-single.json readiness-double.json; do
      test ! -f "$CONTAINER/Documents/$f" || cp "$CONTAINER/Documents/$f" "build/keyboard-fixture/$f"
    done
  fi
 to 3 xcrun simctl terminate "$TARGET" com.alaa.mirsa.keyboard.fixture >/dev/null 2>&1 || true; rm -rf "$WORK"; }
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
  # Prepare the dedicated simulator offline. Cold launchd can hang even after
  # bootstatus succeeds, so do not spawn a preferences process to set first-use flags.
  to 30 xcrun simctl shutdown "$MIRSA_FIXTURE_DEVICE" || true
  to 20 xcrun simctl list devices available -j | python3 -c 'import json,sys; devices=json.load(sys.stdin)["devices"]; assert any(d["udid"]==sys.argv[1] and d["state"]=="Shutdown" for group in devices.values() for d in group), "Simulator must be shutdown before offline preference preparation"' "$MIRSA_FIXTURE_DEVICE"
  python3 - "$MIRSA_FIXTURE_DEVICE" <<'PYINTRO'
import os,pathlib,plistlib,re,sys
device=sys.argv[1]
assert re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}",device),device
data=pathlib.Path.home()/"Library/Developer/CoreSimulator/Devices"/device/"data"
assert data.is_dir(),data
prefs=data/"Library/Preferences"
prefs.mkdir(parents=True,exist_ok=True)
path=prefs/"com.apple.keyboard.preferences.plist"
value=plistlib.loads(path.read_bytes()) if path.exists() else {}
keys=("DidShowContinuousPathIntroduction","DidShowGestureKeyboardIntroduction","MultilingualKeyboardTip")
value.update({key:True for key in keys})
temporary=path.with_suffix(".fixture-tmp")
temporary.write_bytes(plistlib.dumps(value,fmt=plistlib.FMT_BINARY))
os.replace(temporary,path)
actual=plistlib.loads(path.read_bytes())
assert actual==value and all(actual[key] is True for key in keys),actual
print("Offline simulator introduction preferences written and read back",flush=True)
PYINTRO
  to 45 xcrun simctl boot "$MIRSA_FIXTURE_DEVICE" || true
  to 420 xcrun simctl bootstatus "$MIRSA_FIXTURE_DEVICE" -b
else
  to 30 xcrun simctl bootstatus booted -b
  # Fresh simulators can present QuickPath or multilingual onboarding over a valid
  # keyboard. Prepare only simulator first-use state, without changing input behavior.
  for key in DidShowContinuousPathIntroduction DidShowGestureKeyboardIntroduction MultilingualKeyboardTip; do
    to 20 xcrun simctl spawn booted defaults write com.apple.keyboard.preferences "$key" -bool YES
    test "$(to 20 xcrun simctl spawn booted defaults read com.apple.keyboard.preferences "$key")" = 1
  done
fi
to 420 xcrun simctl install "$TARGET" "$APP"
mkdir -p build/keyboard-fixture
CONTAINER=$(to 20 xcrun simctl get_app_container "$TARGET" com.alaa.mirsa.keyboard.fixture data)
LAUNCH=$(to 120 xcrun simctl launch --terminate-running-process --stdout="$PWD/build/keyboard-fixture/stdout.log" --stderr="$PWD/build/keyboard-fixture/stderr.log" "$TARGET" com.alaa.mirsa.keyboard.fixture)
printf '%s\n' "$LAUNCH" | tee build/keyboard-fixture/launch.log
PID=$(printf '%s\n' "$LAUNCH" | awk '/com.alaa.mirsa.keyboard.fixture:/{print $NF}')
test -n "$PID"
if python3 - "$CONTAINER/Documents/KeyboardBarTests.json" "$PID" "$PWD/build/keyboard-fixture" <<'PYRESULT'
import json,pathlib,sys,time,subprocess,os
p=pathlib.Path(sys.argv[1]);pid=int(sys.argv[2]);out=pathlib.Path(sys.argv[3]);docs=p.parent
shots=set()
start=time.monotonic()
while time.monotonic()-start < 180:
 if p.exists(): break
 for name in ('single','double'):
  if name not in shots and (docs/('shot-%s.ready'%name)).exists():
   subprocess.run(['xcrun','simctl','io',os.environ.get('MIRSA_KEYBOARD_TARGET','booted'),'screenshot',str(out/('keyboard-%s.png'%name))],check=True,timeout=60);shots.add(name);(docs/('shot-%s.done'%name)).write_text('done')
 try: os.kill(pid,0)
 except ProcessLookupError: raise SystemExit('UIKit fixture process exited before writing result')
 time.sleep(1)
else: raise SystemExit('UIKit fixture did not produce its result within the 180-second fixture bound within the 1330-second script budget')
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
 try: subprocess.run(['xcrun','simctl','spawn',__import__('os').environ.get('MIRSA_KEYBOARD_TARGET','booted'),'log','show','--last','3m','--style','compact','--predicate','process == "KeyboardBarTests"'],stdout=log,stderr=log,timeout=15)
 except (subprocess.TimeoutExpired,OSError) as error: log.write(str(error))
PYLOG
  python3 scripts/print-keyboard-fixture-diagnostics.py build/keyboard-fixture || true
  exit 1
fi
