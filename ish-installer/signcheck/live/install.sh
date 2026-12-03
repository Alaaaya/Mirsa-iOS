#!/bin/sh
set -eu
umask 077
case "$(uname -m)" in i386|i486|i586|i686|x86) ;; *) echo 'هالنسخة لـ iSH فقط'; exit 1;; esac
command -v apk >/dev/null || { echo 'افتح iSH أولاً'; exit 1; }
apk add -q curl ca-certificates python3 py3-cryptography
mkdir -p "$HOME/.mirsa"
chmod 700 "$HOME/.mirsa"
work="$(mktemp -d "$HOME/.mirsa/signcheck-program.XXXXXX")"
trap 'rm -rf "$work"' EXIT HUP INT TERM
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/100aa6d1ace010771b52575374fc0d0ade5f3835/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '5d659a377f58fd7956f91a8a469b93d5c766d9a1edc8fc96bcc535d8c6b5eb23' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
python3 "$work/run.py" </dev/tty
