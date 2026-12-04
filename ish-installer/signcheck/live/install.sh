#!/bin/sh
set -eu
umask 077
# A download or an old standalone invocation is not permission to update Mirsa.
mode=''
if [ "$#" -eq 1 ] && [ "$1" = '--mirsa-update' ]; then
  mode=mirsa
elif [ "$#" -eq 3 ] && [ "$1" = '--setup-secure' ] && [ "$2" = '--approved-attempt' ]; then
  case "$3" in
    approved-once-*) attempt_id=${3#approved-once-} ;;
    *) echo 'Setup requires a separately approved attempt'; exit 1 ;;
  esac
  case "$attempt_id" in *[!A-Za-z0-9-]*) echo 'Invalid approval identifier'; exit 1 ;; esac
  if [ "${#attempt_id}" -lt 4 ] || [ "${#attempt_id}" -gt 100 ]; then
    echo 'Invalid approval identifier'; exit 1
  fi
  mode=setup
else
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
curl -fsSL --connect-timeout 15 --max-time 120 -o "$work/payload.tgz" 'https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/12315108a4cd29cd1693bea10fb7b1b543437a1d/ish-installer/signcheck/live/MirsaSigncheck-iSH.tar.gz'
printf '%s  %s\n' '24b0dd45e970400e21e7cb896fcc4dc8cc413646e97915db43d297e74200d591' "$work/payload.tgz" | sha256sum -c -
tar -xzf "$work/payload.tgz" -C "$work"
chmod 700 "$work/mirsa-test-install-i386"
# BEGIN CHILD STATUS
child_status=0
if [ "$mode" = setup ]; then
  MIRSA_INSTALLER_COMMIT=12315108a4cd29cd1693bea10fb7b1b543437a1d python3 "$work/run_setup.py" \
    --setup-ipa "$work/Mirsa-Setup.ipa" \
    --setup-ipa-sha256 c35274150a981641257f404d48457d2b28202e8c52f90b4af24dee52b7908e06 \
    --setup-metadata "$work/setup-source-376f723.json" \
    --approved-attempt "$3" </dev/tty || child_status=$?
else
  MIRSA_INSTALLER_COMMIT=12315108a4cd29cd1693bea10fb7b1b543437a1d python3 "$work/run.py" --mirsa-update </dev/tty || child_status=$?
fi
if [ "$child_status" -eq 159 ]; then
  # Fixed vocabulary only. Never capture child output or exception details.
  diagnostic='{ "installer_commit":"12315108a4cd29cd1693bea10fb7b1b543437a1d","stage":"launcher","substage":"dependency-preflight","local_class":"OSError" }'
  curl -fsS --connect-timeout 5 --max-time 8 --max-redirs 0 --noproxy '*' \
    -H 'Content-Type: application/json' -H 'User-Agent: Mirsa-Installer-Diagnostic/1' \
    --data-binary "$diagnostic" -o /dev/null \
    'https://stupendously-permissively-tender-binturong.kitten.space/public/installer-diagnostic' >/dev/null 2>&1 || :
fi
exit "$child_status"
# END CHILD STATUS
