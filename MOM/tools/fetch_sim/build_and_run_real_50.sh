#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
SS="$MOM/tools/crawl_sim/.build/SwiftSoup"
mkdir -p "$OUT" "$SS"
swiftc -swift-version 5 -O -parse-as-library \
  "$MOM/Sources/MOMPeach/PeachFetchControl.swift" \
  "$MOM/Sources/MOMPeach/PeachFetchRouting.swift" \
  "$MOM/Sources/MOMPeach/PeachRobotsPolicy.swift" \
  "$MOM/Sources/MOMPeach/PeachResponseCache.swift" \
  "$MOM/Sources/MOMPeach/PeachLinkExtractor.swift" \
  "$MOM/Sources/MOMPeach/PeachHTTPClient.swift" \
  "$HERE/FetchSimShims.swift" \
  "$HERE/real_50_probe.swift" \
  -o "$OUT/real_50_probe"
ALL_PROXY="${ALL_PROXY:-http://127.0.0.1:17890}" MOM_PROBE_PROXY="${MOM_PROBE_PROXY:-127.0.0.1:17890}" "$OUT/real_50_probe"
