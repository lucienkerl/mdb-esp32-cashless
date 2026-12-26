#!/usr/bin/env sh
# Host test for VMflow/Models/WhatsApp.swift — the WhatsApp chat rules (24 h
# window, chat list, merging messages, links, attachments). Same cases as the
# web's lib/__tests__/whatsapp.test.ts, plus the decoding of server rows. Pure
# Foundation, so it runs with any Swift toolchain (macOS or Linux), no Xcode
# project needed.
#
#   ./run.sh            (uses `swiftc` from PATH, or $SWIFTC)
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

"${SWIFTC:-swiftc}" \
  "$DIR/../../VMflow/Models/WhatsApp.swift" \
  "$DIR/main.swift" \
  -o "$OUT/whatsapp-tests"

"$OUT/whatsapp-tests"
