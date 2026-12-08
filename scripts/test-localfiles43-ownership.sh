#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library \
  ios-app/Apps/LocalFileServer43Core.swift ios-app/Apps/LocalFileServer43HTTP.swift \
  ios-app/Apps/PortableBackup43Ownership.swift scripts/test-localfiles43-ownership.swift -o "$work/tests"
"$work/tests"
