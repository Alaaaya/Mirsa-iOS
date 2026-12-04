#!/bin/sh
# Build the native iSH helper. signcheck/live/build-linux.sh builds the tiny iOS test app instead.
set -eu
cd "$(dirname "$0")"
target=i686-unknown-linux-musl
cargo build --offline --no-default-features --release --target "$target"
target_dir="${CARGO_TARGET_DIR:-target}"
cp "$target_dir/$target/release/mirsa-pair-probe" signcheck/live/mirsa-test-install-i386
chmod 700 signcheck/live/mirsa-test-install-i386
