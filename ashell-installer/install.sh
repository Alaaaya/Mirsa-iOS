#!/bin/sh
# No Python stdin or heredocs. Safe to invoke as curl | sh in a-Shell.
printf '%s\n' 'Mirsa bootstrap starting (preparation build, not a complete installer).'
set -eu
umask 077
fail() { printf '%s\n' "$1" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || fail 'Mirsa needs curl. No files changed.'
command -v python3 >/dev/null 2>&1 || fail 'Mirsa needs python3. No files changed.'
# Stop any old mirsa wizard still holding the loopback port, and drop the
# old copy, so this run owns its port and its code (a stale server answers
# with the old page otherwise).
if [ -f "$HOME/.mirsa-installer/wizard.pid" ]; then
  oldpid=$(cat "$HOME/.mirsa-installer/wizard.pid" 2>/dev/null || true)
  if [ -n "$oldpid" ]; then kill "$oldpid" 2>/dev/null || true; fi
  rm -f "$HOME/.mirsa-installer/wizard.pid"
fi
if command -v pkill >/dev/null 2>&1; then
  pkill -f 'Documents/bin/mirsa' 2>/dev/null || true
fi
rm -rf "$HOME/Documents/.mirsa-installer/app" "$HOME/Documents/.mirsa-installer/.previous-app"
work=$(python3 -c 'import tempfile; print(tempfile.mkdtemp(prefix="mirsa-bootstrap-"))') || fail 'Mirsa could not create a private temporary directory.'
[ -n "$work" ] && [ -d "$work" ] || fail 'Mirsa temporary directory unavailable.'
cleanup() { rm -rf "$work"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
printf '%s\n' 'Mirsa downloading verified bootstrap...'
curl --fail --location --silent --show-error --connect-timeout 15 --max-time 90 --retry 1 --proto '=https' --proto-redir '=https' 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/9285ca6f8fdcaf1e51c4558b1227aaa1aeba96af/ashell-installer/payload/bootstrap.py' -o "$work/bootstrap.py" || fail 'Mirsa bootstrap download failed. Check Wi-Fi and retry.'
python3 -c 'import hashlib,sys; p=sys.argv[1]; b=open(p,"rb").read(262145); sys.exit(0 if len(b)<=262144 and hashlib.sha256(b).hexdigest()==sys.argv[2] else "Mirsa bootstrap SHA256 mismatch. Nothing executed.")' "$work/bootstrap.py" 'd9ff541f058828bac6a4713f1b8929308698c79379f07c712e1992665fabf9d5' || fail 'Mirsa bootstrap verification failed.'
printf '%s\n' 'Mirsa downloading preparation package...'
curl --fail --location --silent --show-error --connect-timeout 15 --max-time 120 --retry 1 --max-filesize 20971520 --proto '=https' --proto-redir '=https' 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/9285ca6f8fdcaf1e51c4558b1227aaa1aeba96af/ashell-installer/payload/Mirsa-aShell.zip' -o "$work/Mirsa-aShell.zip" || fail 'Mirsa package download failed. Existing state unchanged.'
python3 "$work/bootstrap.py" "$work/Mirsa-aShell.zip" '50f52a790d969d2a6147654658effe0cfbf7adf08a3e127d3559fa66ce2caaa0' || fail 'Mirsa preparation failed. Read the error above; existing identity was not reset.'
# Record which build this is, so the wizard can show it (head + payload hash).
# Use python3 (already required) to create the directory and write the file:
# plain mkdir may not be on PATH in a-Shell's dash, which left BUILD unwritten.
python3 -c 'import os,sys; d=os.path.join(os.environ["HOME"],".mirsa-installer"); os.makedirs(d,exist_ok=True); open(os.path.join(d,"BUILD"),"w").write("head=9285ca6f8fdcaf1e51c4558b1227aaa1aeba96af\npayload=50f52a790d969d2a6147654658effe0cfbf7adf08a3e127d3559fa66ce2caaa0\n")' 2>/dev/null || true
# Installed. Open the installer page at once (no mirsa, no Return needed).
# mirsa stays installed for later runs.
cleanup
MIRSA_BUILD_HEAD='9285ca6f8fdcaf1e51c4558b1227aaa1aeba96af' MIRSA_BUILD_PAYLOAD='50f52a790d969d2a6147654658effe0cfbf7adf08a3e127d3559fa66ce2caaa0' exec "$HOME/Documents/bin/mirsa" --auto-open
