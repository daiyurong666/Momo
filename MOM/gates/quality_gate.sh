#!/usr/bin/env bash
# 质量门禁：源码规范 + 图标资源 + 版本单调性 + 构建告警
# 用法: ./gates/quality_gate.sh source   # 构建前
#       ./gates/quality_gate.sh build    # 构建后（检查编译日志）
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Sources/MOM"
DESIGN="$ROOT/Sources/MOMDesign"
FLASH="$ROOT/Sources/MOMFlash"
HUB="$ROOT/Sources/MOMHub"
STAGE="${1:-source}"
LOG="$ROOT/gates/build.log"

PASS=0; FAIL=0; FAILED=()

ok()  { PASS=$((PASS+1)); printf "  \033[32m✓\033[0m %s\n" "$1"; }
bad() { FAIL=$((FAIL+1)); FAILED+=("$1"); printf "  \033[31m✗\033[0m %s%s\n" "$1" "${2:+   ← $2}"; }

# 禁止某模式出现在某些文件
forbid() { # $1=名称 $2=正则 $3=扫描范围
  local hit
  hit=$(grep -rnE "$2" $3 2>/dev/null | head -3)
  if [ -z "$hit" ]; then ok "$1"; else bad "$1" "$(echo "$hit" | head -1)"; fi
}
require() { # $1=名称 $2=正则 $3=文件
  if grep -qE "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1" "缺少 $2 @ ${3#$ROOT/}"; fi
}

echo "── 质量门禁 · 源码（$STAGE）──"

if [ "$STAGE" = "source" ]; then
  # Q01 禁用 .foregroundColor（HIG：应使用 foregroundStyle）
  forbid "Q01 无 .foregroundColor" '\.foregroundColor\(' "$SRC $HUB"
  # Q02 禁用 UIKit 语义色（依赖 window trait，主题切换会失效）
  forbid "Q02 无 UIKit 语义色" 'Color\(\.(separator|systemBackground|secondarySystemBackground|systemGroupedBackground|secondarySystemGroupedBackground)\)' "$SRC $HUB"
  # Q03 禁用自绘开关配色（HIG：开关必须系统原生）
  forbid "Q03 无自绘开关配色" 'SwitchToggleStyle\(tint:' "$SRC"
  # Q04 自绘渐变只允许出现在动态背景
  # 只查材质层：设计系统里不允许用渐变模拟玻璃；播放器遮罩与动态背景除外
  local_grad=$(grep -rlnE 'LinearGradient|RadialGradient|AngularGradient' "$DESIGN" | grep -v 'DynamicBackground.swift' || true)
  if [ -z "$local_grad" ]; then ok "Q04 材质层无自绘渐变"; else bad "Q04 材质层无自绘渐变" "$(echo "$local_grad" | head -1)"; fi
  # Q05 iOS 26 玻璃 API 必须有版本保护
  if grep -q 'glassEffect(' "$DESIGN/GlassCard.swift" 2>/dev/null; then
    require "Q05 glassEffect 有 iOS 26 保护" '#available\(iOS 26' "$DESIGN/GlassCard.swift"
  else
    bad "Q05 glassEffect 有 iOS 26 保护" "GlassCard 未使用 glassEffect"
  fi
  # Q06 禁止数字固定字号（语义字号优先；图标尺寸走 Size 常量）
  forbid "Q06 无数字固定字号" '\.font\(\.system\(size: *[0-9]' "$SRC $HUB"
  # Q07 工程分层完整
  for d in App Features; do
    if [ -d "$SRC/$d" ]; then ok "Q07 目录 $d"; else bad "Q07 目录 $d"; fi
  done
  # Q08 部署目标 15.0
  require "Q08 部署目标 .iOS(.v15)" '\.iOS\(\.v15\)' "$ROOT/Package.swift"
  # Q09 源码与门禁目录无 ipa 残留（产物目录 MOM/ 根允许存在当前包）
  stray=$(find "$SRC" "$ROOT/gates" -name '*.ipa' 2>/dev/null | head -1)
  if [ -z "$stray" ]; then ok "Q09 源码目录无 ipa 残留"; else bad "Q09 源码目录无 ipa 残留" "$stray"; fi
  # Q10 AppIcon 齐全、尺寸正确、无 alpha（透明底进包会被系统涂黑）
  if python3 "$ROOT/gates/check_icons.py" "$ROOT" >/tmp/icon_check.log 2>&1; then
    ok "Q10 AppIcon 齐全且不透明（含深色）"
  else
    bad "Q10 AppIcon 齐全且不透明（含深色）" "$(head -1 /tmp/icon_check.log)"
  fi
  # Q11 版本号严格递增（0.0.1 → 0.0.2 … 0.0.9 → 0.1.0），构建号只增不减
  python3 - "$ROOT" <<'PY'
import plistlib, sys, os
root = sys.argv[1]
info = plistlib.load(open(os.path.join(root, "Info.plist"), "rb"))
cur_v = info.get("CFBundleShortVersionString", "0.0.0")
cur_b = int(info.get("CFBundleVersion", "0"))
stamp = os.path.join(root, ".last_release_version")
last_v, last_b = "0.0.0", 0
if os.path.exists(stamp):
    parts = open(stamp).read().split()
    if len(parts) >= 2:
        last_v, last_b = parts[0], int(parts[1])
def sem(v):
    return tuple(int(x) for x in (v.split(".") + ["0", "0"])[:3])
allow_same = os.environ.get("MOM_ALLOW_SAME_VERSION") == "1"
if sem(cur_v) < sem(last_v) or (sem(cur_v) == sem(last_v) and not allow_same):
    print("VERSION_FAIL 版本号未递增: 上次 %s / 本次 %s" % (last_v, cur_v)); sys.exit(1)
if cur_b < last_b or (cur_b == last_b and not allow_same):
    print("VERSION_FAIL 构建号未递增: 上次 %d / 本次 %d" % (last_b, cur_b)); sys.exit(1)
suffix = " · 同版本重打包" if (sem(cur_v) == sem(last_v) and cur_b == last_b) else ""
print("VERSION_OK %s (build %d) ← 上次 %s (build %d)%s" % (cur_v, cur_b, last_v, last_b, suffix))
PY
  if [ $? -eq 0 ]; then ok "Q11 版本号递增"; else bad "Q11 版本号递增" "见上"; fi
else
  # Q12/Q13 编译零告警、零错误
  if [ ! -f "$LOG" ]; then bad "Q12 构建日志存在"; else
    w=$(grep -cE 'warning:' "$LOG" || true)
    if [ "${w:-0}" -eq 0 ]; then ok "Q12 编译零告警"; else bad "Q12 编译零告警" "$w 条 warning"; fi
    e=$(grep -cE 'error:' "$LOG" || true)
    if [ "${e:-0}" -eq 0 ]; then ok "Q13 编译零错误"; else bad "Q13 编译零错误" "$e 条 error"; fi
  fi
fi

echo "── 质量门禁：$PASS 通过 / $FAIL 失败 ──"
if [ "$FAIL" -gt 0 ]; then
  printf '阻断发布：\n'; for f in "${FAILED[@]}"; do printf '  - %s\n' "$f"; done
  exit 1
fi