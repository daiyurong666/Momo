#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/jav_reviews_test_bin"
swiftc -O "$ROOT/Sources/MOMJav/JavModels.swift" "$ROOT/Sources/MOMJav/JavRankingReviews.swift" "$ROOT/tools/jav_reviews_test/main.swift" -o "$OUT"
"$OUT"
