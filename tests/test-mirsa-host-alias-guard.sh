#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
BUILD=$(mktemp -d /tmp/mirsa-alias-build.XXXXXX)
SWIFTC=${SWIFTC:-/home/kit/swift62-mirsa-qa/usr/bin/swiftc}
clang -x c -c ios-app/Apps/MirsaHostRoots.h -o "$BUILD/host.o" -Wall -Wextra -Werror
"$SWIFTC" -D MIRSA_HOST_ALIAS_FIXTURE ios-app/Apps/MirsaContainerCleanup.swift tests/MirsaHostAliasGuardFixture.swift "$BUILD/host.o" -o "$BUILD/fixture"
"$BUILD/fixture"
