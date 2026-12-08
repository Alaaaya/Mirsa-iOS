#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "FAIL native socket checks require macOS and Apple Network.framework" >&2
  exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk macosx --show-sdk-path)
# Compile the actual production sources against the selected Apple SDK.
xcrun --sdk macosx swiftc -sdk "$sdk" -swift-version 5 \
  ios-app/Apps/LocalFileServer43Core.swift \
  ios-app/Apps/LocalFileServer43HTTP.swift \
  ios-app/Apps/LocalFileServer43Transport.swift \
  ios-app/Apps/PortableBackup43Ownership.swift \
  scripts/test-localfiles43-native.swift -o "$work/native-server"
xcrun --sdk macosx swiftc -sdk "$sdk" -swift-version 5 \
  ios-app/Apps/LocalFileServer43Core.swift \
  scripts/test-localfiles43-cancellation.swift -o "$work/cancellation"
"$work/cancellation"
python3 scripts/test-localfiles43-native.py "$work/native-server"
