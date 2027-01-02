#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
export PATH="$HOME/.local/bin:$PATH"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O \
  "$MOM/Sources/MOMPeach/PeachPlaybackRewriter.swift" \
  "$HERE/main.swift" \
  -o "$OUT/playback_sim"
"$OUT/playback_sim"
