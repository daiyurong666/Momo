#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
SS="$MOM/tools/crawl_sim/.build/SwiftSoup"
mkdir -p "$OUT" "$SS"
if [ ! -f "$SS/libSwiftSoup.so" ]; then
  echo "[real_crawl_probe] 需要先构建 SwiftSoup 模块（运行 tools/crawl_sim/build_and_run.sh 一次）" >&2
  exit 1
fi
swiftc -swift-version 5 -O -parse-as-library \
  "$MOM/Sources/MOMPeach/PeachFetchControl.swift" \
  "$MOM/Sources/MOMPeach/PeachFetchRouting.swift" \
  "$MOM/Sources/MOMPeach/PeachRobotsPolicy.swift" \
  "$MOM/Sources/MOMPeach/PeachResponseCache.swift" \
  "$MOM/Sources/MOMPeach/PeachLinkExtractor.swift" \
  "$MOM/Sources/MOMPeach/PeachHTTPClient.swift" \
  "$MOM/Sources/MOMPeach/PeachAdaptiveSelector.swift" \
  "$HERE/FetchSimShims.swift" \
  "$HERE/real_crawl_probe.swift" \
  -I "$SS" -L "$SS" -lSwiftSoup -Xlinker -rpath -Xlinker "$SS" \
  -o "$OUT/real_crawl_probe"
ALL_PROXY="${ALL_PROXY:-http://127.0.0.1:17890}" MOM_PROBE_PROXY="${MOM_PROBE_PROXY:-127.0.0.1:17890}" "$OUT/real_crawl_probe"
