#!/usr/bin/env sh
# Host test for Shared/RelayCrypto.swift — decrypting pushes that came
# through the VMflow Push Relay. Same vectors as Android's RelayCryptoTest.kt:
# the RFC 8291 example and a push encrypted by the server's own
# `encryptPayload` (_shared/web-push.ts). Needs CryptoKit, so macOS only.
#
#   ./run.sh            (uses `swiftc` from PATH, or $SWIFTC)
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

"${SWIFTC:-swiftc}" \
  "$DIR/../../Shared/RelayCrypto.swift" \
  "$DIR/main.swift" \
  -o "$OUT/relay-crypto-tests"

"$OUT/relay-crypto-tests"
