#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
fixture=${1:?synthetic Rust fixture JSON required}
binary=$(mktemp "${TMPDIR:-/tmp}/setup-transfer-interop.XXXXXX")
trap 'rm -f "$binary"' EXIT
swiftc -parse-as-library -target "$(uname -m)-apple-macosx14.0" setup-lite/Sources/TransferCrypto.swift setup-lite/Tests/TransferInterop.swift -o "$binary"
"$binary" "$fixture"
