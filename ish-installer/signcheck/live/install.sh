#!/bin/sh
set -eu
umask 077
# A download or an old standalone invocation is not permission to update Mirsa.
if [ "$#" -ne 1 ]; then
  printf '%s\n' 'Downloaded only. Mirsa update requires a separately approved explicit invocation.'
  exit 0
fi
case "$1" in
  --mirsa-update|--mirsa-setup) target_mode="$1";;
  *) printf '%s\n' 'Downloaded only. No explicit approved install mode selected.'; exit 0;;
esac
case "$(uname -m)" in i386|i486|i586|i686|x86) ;; *) echo 'iSH only'; exit 1;; esac
command -v apk >/dev/null || { echo 'Open iSH first'; exit 1; }
printf '%s\n' 'Mirsa' 'Wi-Fi only' 'LocalDevVPN required' 'Keep iSH open' 'Pairing unchanged'
apk add -q curl ca-certificates python3 py3-cryptography
mkdir -p "$HOME/.mirsa"
chmod 700 "$HOME/.mirsa"
work="$(mktemp -d "$HOME/.mirsa/signcheck-program.XXXXXX")"
# BEGIN LOCATION KEEPALIVE
location_pid=''
cleanup_location() {
  if [ -n "$location_pid" ]; then
    # This PID is an unreaped direct child only. Never discover/kill by name.
    kill "$location_pid" 2>/dev/null || :
    wait "$location_pid" 2>/dev/null || :
    location_pid=''
  fi
}
cleanup() {
  cleanup_location
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [ -e /dev/location ]; then
  printf '%s\n' 'إذا طلب iSH إذن الموقع اختار دائماً أو أثناء الاستخدام. خليه مفتوح، الاستمرار بالخلفية مو مضمون.'
  cat /dev/location >/dev/null 2>/dev/null &
  location_pid=$!
fi
# END LOCATION KEEPALIVE
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/953fa95addd758829634965c5e3bba4df83d46f1/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' 'f8f0e3a94e724b72d6a12e44c71ff36d0768faa4e738d7e40e1cbaa678d2c9ce' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
if [ "$target_mode" = '--mirsa-setup' ]; then
  curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/mirsa-setup-unsigned.ipa" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/06d8274ba735fbe25abfc4bb74e4435cced83096/ish-installer/signcheck/live/mirsa-setup-unsigned.ipa'
  printf '%s  %s\n' 'b8e62e615d211f2c00ead129a18afeff0bfa604370cad800de1cb726de4a2fe7' "$work/mirsa-setup-unsigned.ipa" | sha256sum -c -
fi
chmod 700 "$work/mirsa-test-install-i386"
# BEGIN CHILD STATUS
child_status=0
MIRSA_INSTALLER_COMMIT=953fa95addd758829634965c5e3bba4df83d46f1 python3 "$work/run.py" "$target_mode" </dev/tty || child_status=$?
if [ "$child_status" -eq 159 ]; then
  # Fixed vocabulary only. Never capture child output or exception details.
  diagnostic='{ "installer_commit":"953fa95addd758829634965c5e3bba4df83d46f1","stage":"launcher","substage":"dependency-preflight","local_class":"OSError" }'
  curl -fsS --connect-timeout 5 --max-time 8 --max-redirs 0 --noproxy '*' \
    -H 'Content-Type: application/json' -H 'User-Agent: Mirsa-Installer-Diagnostic/1' \
    --data-binary "$diagnostic" -o /dev/null \
    'https://stupendously-permissively-tender-binturong.kitten.space/public/installer-diagnostic' >/dev/null 2>&1 || :
fi
exit "$child_status"
# END CHILD STATUS
