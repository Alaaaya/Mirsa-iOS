#!/bin/sh
set -eu
umask 077
# A download or an old standalone invocation is not permission to update Mirsa.
if [ "$#" -ne 1 ] || [ "$1" != '--mirsa-update' ]; then
  printf '%s\n' 'Downloaded only. Mirsa update requires a separately approved explicit invocation.'
  exit 0
fi
case "$(uname -m)" in i386|i486|i586|i686|x86) ;; *) echo 'iSH only'; exit 1;; esac
command -v apk >/dev/null || { echo 'Open iSH first'; exit 1; }
printf '%s\n' 'Mirsa' 'Wi-Fi only' 'LocalDevVPN required' 'Keep iSH open' 'Pairing unchanged'
apk add -q curl ca-certificates python3 py3-cryptography
mkdir -p "$HOME/.mirsa"
chmod 700 "$HOME/.mirsa"
work="$(mktemp -d "$HOME/.mirsa/signcheck-program.XXXXXX")"
trap 'rm -rf "$work"' EXIT HUP INT TERM
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/68cf7e0491560d2ab0ef20cd5a02771d41a9f6c9/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '6d24413d86fde03c6176afe034e763613357867ff7695a5ce87e2258b4fb3bb9' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
MIRSA_INSTALLER_COMMIT=68cf7e0491560d2ab0ef20cd5a02771d41a9f6c9 python3 "$work/run.py" --mirsa-update </dev/tty
