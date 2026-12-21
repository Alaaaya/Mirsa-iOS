#!/bin/bash
# Runs the real UIKit fixture on an already booted simulator. No network or device use.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mirsa-keyboard-tests.XXXXXX")
# Whole-lifecycle watchdog: every external command has its own timeout and the entire script is killed after 600s (central bounds the whole script at 610s).
to(){ local secs=$1; shift; python3 scripts/ci_process66.py "$secs" "$@"; }
DEVICE=$(cat build/keyboard-fixture/device.udid)
export MIRSA_KEYBOARD_DEVICE="$DEVICE"
SELF=$$
( sleep 600; echo 'keyboard fixture lifecycle exceeded 600s' >&2; pkill -P $SELF 2>/dev/null; kill -TERM $SELF 2>/dev/null ) &
WATCHDOG=$!
cleanup(){
  kill $WATCHDOG 2>/dev/null || true
  if [ -n "${CONTAINER:-}" ]; then
    mkdir -p build/keyboard-fixture
    for f in KeyboardBarProgress.json KeyboardBarTests.json FileProtectionObservation.json; do
      test ! -f "$CONTAINER/Documents/$f" || cp "$CONTAINER/Documents/$f" "build/keyboard-fixture/$f"
    done
  fi
 to 3 xcrun simctl terminate "$DEVICE" com.alaa.mirsa.keyboard.fixture >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
APP="${MIRSA_KEYBOARD_PREBUILT_APP:-$WORK/KeyboardBarTests.app}"
if [ -n "${MIRSA_KEYBOARD_PREBUILT_APP:-}" ]; then
  python3 scripts/prepare-keyboard-fixture.py --app "$APP" --verify-only
else
  python3 scripts/prepare-keyboard-fixture.py --app "$APP"
fi
# The real software keyboard must be visible: disconnect the simulator hardware keyboard before launch.
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false || true
# Provisioning already polled our target's Booted state and SpringBoard/screenshot.
# Do not reintroduce the unreliable blocking boot-status RPC here.
to 120 xcrun simctl install "$DEVICE" "$APP"
mkdir -p build/keyboard-fixture
CONTAINER=$(to 90 xcrun simctl get_app_container "$DEVICE" com.alaa.mirsa.keyboard.fixture data)
LAUNCH=$(to 120 xcrun simctl launch --terminate-running-process --stdout="$PWD/build/keyboard-fixture/stdout.log" --stderr="$PWD/build/keyboard-fixture/stderr.log" "$DEVICE" com.alaa.mirsa.keyboard.fixture)
printf '%s\n' "$LAUNCH" | tee build/keyboard-fixture/launch.log
PID=$(printf '%s\n' "$LAUNCH" | awk '/com.alaa.mirsa.keyboard.fixture:/{print $NF}')
test -n "$PID"
if python3 - "$CONTAINER/Documents/KeyboardBarTests.json" "$PID" "$PWD/build/keyboard-fixture" <<'PYRESULT'
import json,pathlib,sys,time,subprocess,os
sys.path.insert(0,str(pathlib.Path("scripts").resolve()))
from ci_process66 import bounded_run
p=pathlib.Path(sys.argv[1]);pid=int(sys.argv[2]);out=pathlib.Path(sys.argv[3]);docs=p.parent
shots=set()
start=time.monotonic();sampled=False;sample=None
while time.monotonic()-start < 180:
 if p.exists(): break
 for name in ('single','double'):
  if name not in shots and (docs/('shot-%s.ready'%name)).exists():
   bounded_run(['xcrun','simctl','io',os.environ.get('MIRSA_KEYBOARD_DEVICE','booted'),'screenshot',str(out/('keyboard-%s.png'%name))],check=True,timeout=45);shots.add(name);(docs/('shot-%s.done'%name)).write_text('done')
 try: os.kill(pid,0)
 except ProcessLookupError: raise SystemExit('UIKit fixture process exited before writing result')
 if not sampled and time.monotonic()-start >= 10:
  sampled=True
  with (out/'sample-command.log').open('w') as log:
   try:
    subprocess.run(['/bin/ps','-p',str(pid),'-o','pid,stat,%cpu,etime,command'],stdout=log,stderr=log,timeout=5)
    sample=subprocess.Popen(['/usr/bin/sample',str(pid),'3','-file',str(out/'main-thread-sample.txt')],stdout=log,stderr=log)
    log.write('sample pid='+str(sample.pid)+'\n')
   except (subprocess.TimeoutExpired,OSError) as error: log.write(str(error)+'\n')
 time.sleep(1)
else: raise SystemExit('UIKit fixture did not produce its result within the 180-second fixture bound within the unchanged 610-second script budget')
if sample is not None and sample.poll() is None:
 try: sample.wait(timeout=5)
 except subprocess.TimeoutExpired: sample.kill();sample.wait(timeout=5)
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
import pathlib,subprocess,sys,os
sys.path.insert(0,str(pathlib.Path("scripts").resolve()))
from ci_process66 import bounded_run
with (pathlib.Path(sys.argv[1])/'simulator.log').open('w') as log:
 try: bounded_run(['xcrun','simctl','spawn',os.environ.get('MIRSA_KEYBOARD_DEVICE','booted'),'log','show','--last','3m','--style','compact','--predicate','process == "KeyboardBarTests"'],stdout=log,stderr=log,timeout=15)
 except (subprocess.TimeoutExpired,OSError) as error: log.write(str(error))
PYLOG
  # Exclude the active wrapper log and bound every diagnostic read.
  python3 scripts/fixture_diagnostics.py build/keyboard-fixture || true
  exit 1
fi
