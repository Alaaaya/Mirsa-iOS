#!/bin/sh
# Linux runs real production helper and Swift, Darwin runtime assertions still need iOS CI.
set -eu
cd "$(dirname "$0")/.."
BUILD=$(mktemp -d /tmp/mirsa-root-build.XXXXXX)
SWIFTC=${SWIFTC:-/home/kit/swift62-mirsa-qa/usr/bin/swiftc}
clang -x c -c ios-app/Apps/MirsaHostRoots.h -o "$BUILD/host.o" -Wall -Wextra -Werror
"$SWIFTC" -D MIRSA_HOST_ROOT_FIXTURE ios-app/Apps/MirsaManagedTmp.swift ios-app/Apps/MirsaContainerCleanup.swift tests/MirsaHostRootGuardFixture.swift "$BUILD/host.o" -o "$BUILD/fixture"
for mode in valid invalid tmp-replaced parent-denied; do
    mkdir "$BUILD/$mode-parent"
    "$BUILD/fixture" "$BUILD/$mode-parent/host" "$mode"
done
# Intentionally leave bounded fixtures for inspection, no general host cleanup.
printf 'Fixture directory %s\n' "$BUILD"
