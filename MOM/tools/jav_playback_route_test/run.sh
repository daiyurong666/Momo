#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
mkdir -p "$OUT"
swiftc -swift-version 5 \
  "$ROOT/Sources/MOMJav/JavPlaybackRoute.swift" \
  "$HERE/main.swift" \
  -o "$OUT/jav_playback_route_test"
"$OUT/jav_playback_route_test"
