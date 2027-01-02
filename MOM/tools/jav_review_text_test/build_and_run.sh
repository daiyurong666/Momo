#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/jav_review_text_test_bin"
swiftc -O "$ROOT/Sources/MOMJav/JavReviewTextParser.swift" "$ROOT/tools/jav_review_text_test/main.swift" -o "$OUT"
"$OUT"