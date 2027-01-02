#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
export PATH="$HOME/.local/bin:$PATH"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT/Combine"
# 1) 最小 Combine shim 模块，仅为在 Linux 编译真实 PeachLibraryStore.swift
swiftc -swift-version 5 -emit-module -emit-library -module-name Combine \
  "$HERE/CombineShim.swift" -o "$OUT/Combine/libCombine.so" -emit-module-path "$OUT/Combine/Combine.swiftmodule"
# 2) 用项目真实源码 + 模拟桩编译模拟器
swiftc -swift-version 5 -O -parse-as-library \
  -I "$OUT/Combine" -L "$OUT/Combine" -lCombine \
  -Xlinker -rpath -Xlinker "$OUT/Combine" \
  "$MOM/Sources/MOMPeach/PeachModels.swift" \
  "$MOM/Sources/MOMPeach/PeachCodeRules.swift" \
  "$MOM/Sources/MOMPeach/PeachFilenameCodeRules.swift" \
  "$MOM/Sources/MOMPeach/PeachJunkFileRules.swift" \
  "$MOM/Sources/MOMPeach/PeachJunkFileStore.swift" \
  "$MOM/Sources/MOMPeach/Peach115ListRateState.swift" \
  "$MOM/Sources/MOMPeach/Peach115UploadPolicy.swift" \
  "$MOM/Sources/MOMPeach/Peach115DownurlBatchPlanner.swift" \
  "$MOM/Sources/MOMPeach/Peach115OnlineArtifactSource.swift" \
  "$MOM/Sources/MOMPeach/PeachMediaScanner.swift" \
  "$MOM/Sources/MOMPeach/PeachScrapeCheckpointStore.swift" \
  "$MOM/Sources/MOMPeach/PeachLibraryStore.swift" \
  "$HERE/STRMShims.swift" \
  "$HERE/SimShims.swift" \
  "$HERE/main.swift" \
  -o "$OUT/scan_sim"
"$OUT/scan_sim"
