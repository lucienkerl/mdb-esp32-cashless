#!/usr/bin/env sh
# Host test for main/ota_guard_logic.h — the decision made at boot after an OTA
# update. No board needed.
#
#   ./run.sh
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

cc -std=c11 -Wall -Wextra -Werror \
   -I "$DIR/../../main" \
   -o "$OUT/test_ota_guard" "$DIR/test_ota_guard.c"

"$OUT/test_ota_guard"
