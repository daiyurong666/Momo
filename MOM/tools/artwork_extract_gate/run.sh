#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$(mktemp -d /tmp/mom-artwork-extract-XXXXXX)"
trap 'rm -rf "$OUT"' EXIT
swiftc -O \
  "$ROOT/Sources/MOMPeach/PeachMakerArtworkExtractor.swift" \
  "$ROOT/tools/artwork_extract_gate/main.swift" \
  -o "$OUT/artwork_extract_gate"
"$OUT/artwork_extract_gate"