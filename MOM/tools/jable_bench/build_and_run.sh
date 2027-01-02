#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
export PATH="$HOME/.local/bin:$PATH"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O -parse-as-library \
  "$MOM/Sources/MOMJav/JavJableSource.swift" \
  "$HERE/main.swift" \
  -o "$OUT/jable_bench"
"$OUT/jable_bench" "$@"