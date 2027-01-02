#!/usr/bin/env bash
# 安全加固门禁：检查 IPA 明文泄露、资源改名加密、JS 混淆、符号裁剪、完整性指纹与全包封印。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IPA="${1:-$ROOT/MOM-unsigned.ipa}"
WORK="${2:-$ROOT/.hardening/work}"
[ -f "$IPA" ] || { echo "缺少 IPA: $IPA"; exit 1; }
[ -d "$WORK" ] || { echo "缺少安全加固工作目录: $WORK"; exit 1; }
python3 "$ROOT/tools/security/verify_hardened_ipa.py" --root "$ROOT" --ipa "$IPA" --work "$WORK"
