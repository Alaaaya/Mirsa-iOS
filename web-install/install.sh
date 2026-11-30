#!/bin/sh
# Original Mirsa staging bootstrap. No SideInstaller code or builds.
set -eu
umask 077
set +x
mode="${1:-install}"
case "$mode" in install|--prepare|--refresh) ;; *) printf '%s\n' 'Use install.sh [--prepare|--refresh]' >&2; exit 2;; esac
if [ "$mode" != --prepare ]; then
  case "$(uname -m)" in arm64|aarch64) ;; *) echo 'Run in Open Minis on the iPhone.' >&2; exit 1;; esac
  command -v minis-bonjour >/dev/null 2>&1 || { echo 'Open Minis 1.16+ is required.' >&2; exit 1; }
fi
if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
  command -v apk >/dev/null 2>&1 || { echo 'Install python3 and curl first.' >&2; exit 1; }
  apk add --no-cache python3 curl ca-certificates
fi
: "${HOME:?Home directory required}"
root="$HOME/.mirsa-web-install"
[ ! -L "$root" ] || { echo 'Linked storage refused.' >&2; exit 1; }
mkdir -p "$root"
chmod 700 "$root"
work=$(mktemp -d "$root/run.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
download() {
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --max-redirs 5 --connect-timeout 20 --max-time 900 --max-filesize "$3" --output "$2" "$1"
}
echo 'Mirsa staging. No Apple Account input is collected by this script or website.'
echo 'Checking the latest public release, not a private test build.'
download https://api.github.com/repos/Alaaaya/Mirsa-iOS/releases/latest "$work/release.json" 2097152
python3 - "$work" <<'PY'
import json,pathlib,re,sys,urllib.parse
root=pathlib.Path(sys.argv[1])
release=json.loads((root/"release.json").read_text())
if release.get("draft") or release.get("prerelease"): raise SystemExit("Stable public release required.")
assets=[a for a in release.get("assets",[]) if a.get("name")=="Mirsa.ipa"]
if len(assets)!=1: raise SystemExit("Exactly one official Mirsa.ipa required.")
asset=assets[0]; url=asset.get("browser_download_url","")
p=urllib.parse.urlsplit(url)
if p.scheme!="https" or p.netloc!="github.com" or p.query or p.fragment or not re.fullmatch(r"/Alaaaya/Mirsa-iOS/releases/download/[A-Za-z0-9_.-]+/Mirsa\.ipa",p.path):
    raise SystemExit("Unexpected official release URL.")
digest=asset.get("digest","")
if not re.fullmatch(r"sha256:[a-f0-9]{64}",digest): raise SystemExit("Release lacks SHA256. Stopped safely.")
(root/"url").write_text(url); (root/"sha").write_text(digest[7:])
print("Public release",release.get("tag_name"))
PY
download "$(cat "$work/url")" "$work/Mirsa.ipa" 1073741824
python3 - "$work" <<'PY'
import hashlib,pathlib,plistlib,re,sys,zipfile
root=pathlib.Path(sys.argv[1]); path=root/"Mirsa.ipa"
h=hashlib.sha256()
with path.open("rb") as f:
    for block in iter(lambda:f.read(1048576),b""): h.update(block)
if h.hexdigest()!=(root/"sha").read_text(): raise SystemExit("Release SHA256 mismatch.")
with zipfile.ZipFile(path) as z:
    items=z.infolist()
    if len(items)>100000 or sum(x.file_size for x in items)>2147483648: raise SystemExit("Oversized archive.")
    for item in items:
        parts=pathlib.PurePosixPath(item.filename)
        if parts.is_absolute() or ".." in parts.parts: raise SystemExit("Unsafe archive path.")
    infos=[x for x in items if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist",x.filename)]
    if len(infos)!=1 or infos[0].file_size>2097152: raise SystemExit("Invalid application metadata.")
    info=plistlib.loads(z.read(infos[0]))
    if info.get("CFBundleIdentifier")!="com.alaa.mirsa": raise SystemExit("Not Mirsa.")
    if z.testzip(): raise SystemExit("Corrupt archive.")
print("Verified official Mirsa IPA SHA256, bundle identifier and ZIP integrity.")
PY
if [ "$mode" = --prepare ]; then
  echo 'Preparation passed. No pairing, credentials, signing or installation attempted.'
  exit 0
fi
# Fail closed until a clean-source local engine is compiled and reviewed.
echo 'BLOCKED: clean-source on-device pairing/signing/install engine is not approved in this staging build.' >&2
echo 'No Apple password was requested. Nothing installed or refreshed.' >&2
exit 78
