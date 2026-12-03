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
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/6eab5a055fd17414b7046862b5c22df803bf4e89/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '8252a796515adf57bfd01e39c51ac7d357426947506e79d39e99eb7909ba6afe' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
python3 "$work/run.py" --mirsa-update </dev/tty
