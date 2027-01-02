#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O -parse-as-library \
  "$MOM/Sources/MOMBuyGua/BuyGuaModels.swift" \
  "$MOM/Sources/MOMBuyGua/BuyGuaCrypto.swift" \
  "$MOM/Sources/MOMBuyGua/BuyGuaHTMLParser.swift" \
  "$MOM/Sources/MOMBuyGua/BuyGuaService.swift" \
  "$HERE/main.swift" \
  -o "$OUT/buygua_cover_bench"
"$OUT/buygua_cover_bench"
