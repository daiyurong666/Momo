#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
SOUP="$HERE/.build_swiftsoup"
rm -rf "$OUT" && mkdir -p "$OUT"

# 0) 项目 Vendor/SwiftSoup 仅编译一次（纯 Foundation），供项目真实 JavHTMLParser 复用。
if [ ! -f "$SOUP/libSwiftSoup.so" ]; then
  mkdir -p "$SOUP"
  swiftc -swift-version 5 -O \
    -emit-library -emit-module -module-name SwiftSoup \
    -emit-module-path "$SOUP/SwiftSoup.swiftmodule" \
    -o "$SOUP/libSwiftSoup.so" \
    "$MOM"/Vendor/SwiftSoup/Sources/*.swift
fi

# 1) 用项目真实纯 Foundation 文件编译 MOMJav 子模块（四源解析器），不依赖 iOS 框架。
swiftc -swift-version 5 -O \
  -I "$SOUP" -L "$SOUP" -lSwiftSoup \
  -emit-library -emit-module -module-name MOMJav \
  -emit-module-path "$OUT/MOMJav.swiftmodule" \
  -o "$OUT/libMOMJav.so" \
  "$MOM/Sources/MOMJav/JavModels.swift" \
  "$MOM/Sources/MOMJav/JavStreamFilter.swift" \
  "$MOM/Sources/MOMJav/JavPlayProCore.swift" \
  "$MOM/Sources/MOMJav/JavQualityProbe.swift" \
  "$MOM/Sources/MOMJav/Jav123AVSource.swift" \
  "$MOM/Sources/MOMJav/JavHTMLParser.swift" \
  "$MOM/Sources/MOMJav/JavJableSource.swift" \
  "$MOM/Sources/MOMJav/JavRankingParser.swift" \
  "$MOM/Sources/MOMJav/JavRankingStills.swift" \
  "$MOM/Sources/MOMJav/JavRankingReviews.swift" \
  "$MOM/Sources/MOMJav/JavRankingModels.swift" \
  "$MOM/Sources/MOMJav/JavJavcosmosSource.swift"

# 2) 编译项目真实 LTXSelectModels + 验收入口，链接 MOMJav 与 SwiftSoup。
swiftc -swift-version 5 -O \
  -I "$OUT" -L "$OUT" -lMOMJav \
  -I "$SOUP" -L "$SOUP" -lSwiftSoup \
  -Xlinker -rpath -Xlinker "$OUT" \
  -Xlinker -rpath -Xlinker "$SOUP" \
  "$MOM/Sources/MOMLTXSelect/LTXSelectModels.swift" \
  "$MOM/Sources/MOMLTXSelect/LTXSelectLocalClient.swift" \
  "$HERE/LTXLiveTest.swift" \
  -o "$OUT/ltx_select_live_test"

if [ "$#" -gt 0 ]; then
  "$OUT/ltx_select_live_test" "$@"
else
  "$OUT/ltx_select_live_test" /tmp/ltx_select_live_report.json
fi
