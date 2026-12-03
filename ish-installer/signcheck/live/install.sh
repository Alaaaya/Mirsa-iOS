#!/bin/sh
set -eu
umask 077
case "$(uname -m)" in i386|i486|i586|i686|x86) ;; *) echo 'iSH only'; exit 1;; esac
command -v apk >/dev/null || { echo 'Open iSH first'; exit 1; }
printf '%s\n' 'Mirsa' 'Wi-Fi only' 'LocalDevVPN required' 'Keep iSH open' 'Pairing unchanged'
apk add -q curl ca-certificates python3 py3-cryptography
mkdir -p "$HOME/.mirsa"
chmod 700 "$HOME/.mirsa"
work="$(mktemp -d "$HOME/.mirsa/signcheck-program.XXXXXX")"
trap 'rm -rf "$work"' EXIT HUP INT TERM
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/eb17e5f6977a65abb44e1789e386c1d1ed555a2f/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '0ff39c1437c2ab077c249cc15e008c7e1f829c4e0a8e0a9e57325980bc658825' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
python3 "$work/run.py" </dev/tty
