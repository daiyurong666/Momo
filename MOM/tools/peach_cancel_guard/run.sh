#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
export PATH="$HOME/.local/bin:$PATH"
OUT="$HERE/.build"
rm -rf "$OUT" && mkdir -p "$OUT"
python3 "$HERE/check.py" "$ROOT/Sources"
swiftc -swift-version 5 -O -parse-as-library "$HERE/sim.swift" -o "$OUT/cancel_sim"
"$OUT/cancel_sim"
