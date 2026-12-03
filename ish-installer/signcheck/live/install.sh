#!/bin/sh
set -eu
umask 077
case "$(uname -m)" in i386|i486|i586|i686|x86) ;; *) echo 'هالنسخة لـ iSH فقط'; exit 1;; esac
command -v apk >/dev/null || { echo 'افتح iSH أولاً'; exit 1; }
printf '%s\n' 'هالتجربة Wi-Fi فقط. شغّل LocalDevVPN وخليك داخل iSH. ملف الاقتران الآمن الحالي ما رح يتبدّل.'
apk add -q curl ca-certificates python3 py3-cryptography
mkdir -p "$HOME/.mirsa"
chmod 700 "$HOME/.mirsa"
work="$(mktemp -d "$HOME/.mirsa/signcheck-program.XXXXXX")"
trap 'rm -rf "$work"' EXIT HUP INT TERM
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/b1180ae54d5bf2acd3f1930aa19e53bf632aa27d/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '867091395f0d6b71cad6badd22c456758cf96c97e6f65b3da67b82cd633f63d6' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
python3 "$work/run.py" </dev/tty
