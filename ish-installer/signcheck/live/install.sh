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
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/ec83b5694c3b14fe0a606eb633cb8d60319465bb/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '3fa84c86ab403e0bed766b06dbbc92e0e408231ad64f83d2ce3e6139e699d755' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
python3 "$work/run.py" </dev/tty
