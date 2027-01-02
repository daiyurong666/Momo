#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O \
  "$MOM/Sources/MOMPeach/PeachJavRankingIndexParser.swift" \
  "$HERE/main.swift" \
  -o "$OUT/javranking_index_test"
"$OUT/javranking_index_test"