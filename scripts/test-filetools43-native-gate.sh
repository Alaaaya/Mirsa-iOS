#!/usr/bin/env bash
# Run on the parent's prepared Apple-SDK build host, after Rust/dependency setup.
# Unlike swift -parse or the Linux helper harness, this compiles actual SwiftUI,
# UIKit, native wrappers and their integration as part of the real app target.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then
  echo 'Apple SDK required. Parse/helper checks are NOT a native UI typecheck.' >&2
  exit 1
fi
xcodebuild -project Mirsa.xcodeproj -scheme Mirsa -configuration Debug \
  -destination 'generic/platform=iOS' -sdk iphoneos \
  -derivedDataPath "${FILETOOLS43_DERIVED_DATA:-build/FileTools43NativeGate}" \
  CODE_SIGNING_ALLOWED=NO build "$@"
