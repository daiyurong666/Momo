#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O -parse-as-library \
  "$MOM/Sources/MOMPlayer/MOMCaptionRenderer.swift" \
  "$MOM/Sources/MOMPlayer/MOMSubtitleService.swift" \
  "$HERE/main.swift" \
  -o "$OUT/subtitle_sim"
"$OUT/subtitle_sim"
