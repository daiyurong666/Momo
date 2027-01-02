#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
swiftc -swift-version 5 -O \
  "$MOM/Sources/MOMLTX/LTXModels.swift" \
  "$MOM/Sources/MOMLTX/LTXCatalogCodec.swift" \
  "$MOM/Sources/MOMLTX/LTXExportFormat.swift" \
  "$HERE/main.swift" \
  -o "$OUT/ltx_catalog_sim"
LTX_FIXTURE_DIR="$HERE" \
LTX_CATALOG="$MOM/Resources/LTXCatalog.json" \
LTX_LIVE_SITEMAP="/tmp/ltx_sitemap.xml" \
"$OUT/ltx_catalog_sim"