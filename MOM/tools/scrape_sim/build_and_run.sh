#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
export PATH="$HOME/.local/bin:$PATH"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT/Combine"
swiftc -swift-version 5 -emit-module -emit-library -module-name Combine \
  "$MOM/tools/scan_sim/CombineShim.swift" -o "$OUT/Combine/libCombine.so" -emit-module-path "$OUT/Combine/Combine.swiftmodule"
swiftc -swift-version 5 -O -parse-as-library -D SCRAPE_SIM \
  -I "$OUT/Combine" -L "$OUT/Combine" -lCombine \
  -Xlinker -rpath -Xlinker "$OUT/Combine" \
  "$MOM/Sources/MOMPeach/PeachModels.swift" \
  "$MOM/Sources/MOMPeach/PeachCodeRules.swift" \
  "$MOM/Sources/MOMPeach/PeachFilenameCodeRules.swift" \
  "$MOM/Sources/MOMPeach/PeachScrapeActiveClock.swift" \
  "$MOM/Sources/MOMPeach/PeachMetadataScraper.swift" \
  "$HERE/ScrapeSimShims.swift" \
  "$HERE/main.swift" \
  -o "$OUT/scrape_sim"
"$OUT/scrape_sim"
