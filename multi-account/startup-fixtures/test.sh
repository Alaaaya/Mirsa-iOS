#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
${CC:-cc} -std=c11 -Wall -Wextra -Werror -pedantic -fsanitize=address,undefined src/Gate.c tests/gate.c -o "$out/gate"
"$out/gate"
