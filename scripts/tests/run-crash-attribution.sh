#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat "$root/ios-app/Apps/MirsaTelemetry.swift" "$root/ios-app/Apps/MirsaCrashAttribution.swift" "$root/scripts/tests/crash-attribution.swift" > "$work/main.swift"
swiftc "$work/main.swift" -o "$work/crash-tests"
"$work/crash-tests"
