#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O \
  "$MOM/Sources/MOMJav/JavRankingStills.swift" \
  "$HERE/main.swift" \
  -o "$OUT/jav_stills_test"
"$OUT/jav_stills_test"
