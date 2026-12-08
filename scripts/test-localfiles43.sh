#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 ios-app/Apps/LocalFileServer43Core.swift ios-app/Apps/LocalFileServer43HTTP.swift scripts/test-localfiles43.swift -o "$work/tests"
LOCALFILES43_PAGE="$work/page.html" "$work/tests"
if command -v node >/dev/null; then
  python3 - "$work/page.html" "$work/browser.js" <<'PY'
import re,sys
text=open(sys.argv[1]).read()
open(sys.argv[2],"w").write(re.search(r"<script>(.*?)</script>",text,re.S)[1])
PY
  node --check "$work/browser.js"
  echo "PASS rendered browser JavaScript syntax"
fi

bash scripts/test-localfiles43-ownership.sh
