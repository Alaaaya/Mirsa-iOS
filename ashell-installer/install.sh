#!/bin/sh
# No Python stdin or heredocs. Safe to invoke as curl | sh in a-Shell.
printf '%s\n' 'Mirsa bootstrap starting (preparation build, not a complete installer).'
set -eu
umask 077
fail() { printf '%s\n' "$1" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || fail 'Mirsa needs curl. No files changed.'
command -v python3 >/dev/null 2>&1 || fail 'Mirsa needs python3. No files changed.'
work=$(python3 -c 'import tempfile; print(tempfile.mkdtemp(prefix="mirsa-bootstrap-"))') || fail 'Mirsa could not create a private temporary directory.'
[ -n "$work" ] && [ -d "$work" ] || fail 'Mirsa temporary directory unavailable.'
cleanup() { rm -rf "$work"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
printf '%s\n' 'Mirsa downloading verified bootstrap...'
curl --fail --location --silent --show-error --connect-timeout 15 --max-time 90 --retry 1 --proto '=https' --proto-redir '=https' 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/18ea087542b0c506b4dcfe80aa358745ce46cee8/ashell-installer/payload/bootstrap.py' -o "$work/bootstrap.py" || fail 'Mirsa bootstrap download failed. Check Wi-Fi and retry.'
python3 -c 'import hashlib,sys; p=sys.argv[1]; b=open(p,"rb").read(262145); sys.exit(0 if len(b)<=262144 and hashlib.sha256(b).hexdigest()==sys.argv[2] else "Mirsa bootstrap SHA256 mismatch. Nothing executed.")' "$work/bootstrap.py" 'd9ff541f058828bac6a4713f1b8929308698c79379f07c712e1992665fabf9d5' || fail 'Mirsa bootstrap verification failed.'
printf '%s\n' 'Mirsa downloading preparation package...'
curl --fail --location --silent --show-error --connect-timeout 15 --max-time 120 --retry 1 --max-filesize 20971520 --proto '=https' --proto-redir '=https' 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/18ea087542b0c506b4dcfe80aa358745ce46cee8/ashell-installer/payload/Mirsa-aShell.zip' -o "$work/Mirsa-aShell.zip" || fail 'Mirsa package download failed. Existing state unchanged.'
python3 "$work/bootstrap.py" "$work/Mirsa-aShell.zip" 'aaf4b74eec2298bd22346d25b4fd4b43d900de0defe9fef4eff20a84e67a9a28' || fail 'Mirsa preparation failed. Read the error above; existing identity was not reset.'
# Installed. Open the installer page at once (no mirsa, no Return needed).
# mirsa stays installed for later runs.
cleanup
exec "$HOME/Documents/bin/mirsa" --auto-open
