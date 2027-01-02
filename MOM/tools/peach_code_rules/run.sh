#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
mkdir -p "$OUT"
swiftc -swift-version 5 -parse-as-library \
  "$MOM/Sources/MOMPeach/PeachCodeRules.swift" \
  "$HERE/main.swift" -o "$OUT/peach_code_rules"
"$OUT/peach_code_rules"
