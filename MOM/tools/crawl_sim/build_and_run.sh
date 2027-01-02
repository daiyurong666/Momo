#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
SS="$OUT/SwiftSoup"
mkdir -p "$OUT" "$SS"
if [ ! -f "$SS/libSwiftSoup.so" ]; then
  echo "[crawl_sim] 首次编译 SwiftSoup 模块（约 2~3 分钟）..."
  swiftc -swift-version 5 -O -emit-library -emit-module -module-name SwiftSoup \
    -emit-module-path "$SS/SwiftSoup.swiftmodule" \
    $(find "$MOM/Vendor/SwiftSoup/Sources" -name '*.swift') \
    -o "$SS/libSwiftSoup.so"
fi
rm -f "$OUT/crawl_sim"
swiftc -swift-version 5 -O -parse-as-library \
  "$MOM/Sources/MOMPeach/PeachFetchControl.swift" \
  "$MOM/Sources/MOMPeach/PeachFetchRouting.swift" \
  "$MOM/Sources/MOMPeach/PeachRobotsPolicy.swift" \
  "$MOM/Sources/MOMPeach/PeachResponseCache.swift" \
  "$MOM/Sources/MOMPeach/PeachLinkExtractor.swift" \
  "$MOM/Sources/MOMPeach/PeachHTTPClient.swift" \
  "$MOM/Sources/MOMPeach/PeachAdaptiveSelector.swift" \
  "$MOM/Sources/MOMPeach/PeachStealthBrowser.swift" \
  "$MOM/Sources/MOMPeach/PeachTLSFingerprint.swift" \
  "$MOM/Sources/MOMPeach/PeachCrawlFrontier.swift" \
  "$MOM/Sources/MOMPeach/PeachSpider.swift" \
  "$MOM/tools/fetch_sim/FetchSimShims.swift" \
  "$HERE/main.swift" \
  -I "$SS" -L "$SS" -lSwiftSoup -Xlinker -rpath -Xlinker "$SS" \
  -o "$OUT/crawl_sim"
"$OUT/crawl_sim"
