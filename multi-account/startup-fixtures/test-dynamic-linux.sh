#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
export MIRSA_SENTINEL="$out/sentinel"
printf fixture-only > "$MIRSA_SENTINEL"
cc=${CC:-cc}
"$cc" -Wall -Wextra -Werror -fPIC -shared tests/dependency.c -o "$out/dependency.so"
"$cc" -Wall -Wextra -Werror -rdynamic src/Gate.c tests/dynamic.c -ldl -o "$out/deferred"
"$out/deferred" deny "$out/dependency.so"
"$out/deferred" allow "$out/dependency.so"
"$cc" -Wall -Wextra -Werror -rdynamic src/Gate.c tests/dynamic.c -Wl,--no-as-needed "$out/dependency.so" -ldl -o "$out/eager"
"$out/eager" eager "$out/dependency.so"
