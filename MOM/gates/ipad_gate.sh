#!/usr/bin/env bash
# iPad 大屏适配门禁：静态检查 iPad 分支存在、iPhone 路径保留、宽度策略隔离。
# 只做源码/产物级断言，不替代真机 iPad 验收。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Sources/MOM"
PAD="$SRC/Features/Shell/PadShell.swift"
ROOT_SHELL="$SRC/Features/Shell/RootShell.swift"
PAD_LAYOUT="$ROOT/Sources/MOMDesign/PadAdaptiveLayout.swift"
INFO="$ROOT/Info.plist"
if [ -f "$ROOT/.hardening/stage/xtool/MOM.app/Info.plist" ]; then
  BUILT_INFO="$ROOT/.hardening/stage/xtool/MOM.app/Info.plist"
else
  BUILT_INFO="$ROOT/xtool/MOM.app/Info.plist"
fi
DISC="$SRC/Features/Discover/DiscoverSection.swift"
SUBSCRIPTION="$SRC/Features/Discover/SubscriptionSection.swift"

PASS=0; FAIL=0; FAILED=()
ok()  { PASS=$((PASS+1)); printf "  \033[32m✓\033[0m %s\n" "$1"; }
bad() { FAIL=$((FAIL+1)); FAILED+=("$1"); printf "  \033[31m✗\033[0m %s%s\n" "$1" "${2:+   ← $2}"; }
has() { grep -qF -- "$2" "$3" 2>/dev/null && ok "$1" || bad "$1" "缺少 $2 @ ${3#$ROOT/}"; }
not() { grep -qF -- "$2" "$3" 2>/dev/null && bad "$1" "命中 $2 @ ${3#$ROOT/}" || ok "$1"; }

echo "── iPad 门禁 · 安装形态 ──"

python3 - "$INFO" "$BUILT_INFO" <<'PY'
import os, plistlib, sys
source_path, built_path = sys.argv[1:3]
path = built_path if os.path.exists(built_path) else source_path
info = plistlib.load(open(path, "rb"))
if os.path.exists(built_path):
    family = info.get("UIDeviceFamily", [])
    assert family == [1, 2], f"产物 UIDeviceFamily 必须同时包含 iPhone/iPad: {family}"
assert info.get("UIRequiresFullScreen") is not True, "不得强制全屏，需允许 iPad 多任务窗口"
ipad = info.get("UISupportedInterfaceOrientations~ipad", [])
assert set(ipad) == {
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
}, f"iPad 方向不完整: {ipad}"
PY
if [ $? -eq 0 ]; then
  ok "P01 安装形态覆盖 iPhone+iPad、四向旋转且非强制全屏"
else
  bad "P01 安装形态 iPad 配置"
fi

echo "── iPad 门禁 · 设备分流与 iPhone 隔离 ──"

has "P02 仅 iPad 进入 PadShell" 'UIDevice.current.userInterfaceIdiom == .pad' "$ROOT_SHELL"
has "P03 RootShell 调用 PadShell" 'PadShell(selection: $tab)' "$ROOT_SHELL"
has "P04 iPhone iOS18+ 保留 ModernTabShell" 'ModernTabShell(selection: $tab)' "$ROOT_SHELL"
has "P05 iPhone/紧凑旧系统保留 LegacyTabShell" 'LegacyTabShell(selection: $tab)' "$ROOT_SHELL"
has "P06 旧系统紧凑路径保留 tabItem" '.tabItem {' "$ROOT_SHELL"
not "P07 RootShell 不直接使用 sidebarAdaptable" '.tabViewStyle(.sidebarAdaptable)' "$ROOT_SHELL"
has "P08 RootShell iPhone 分支仍在 else" '} else if #available(iOS 18.0, *) {' "$ROOT_SHELL"

echo "── iPad 门禁 · 壳层与系统适配 ──"

has "P09 iPadOS 18+ 使用系统 sidebarAdaptable" '.tabViewStyle(.sidebarAdaptable)' "$PAD"
has "P10 iPad 壳层含系统 Tab builder" 'Tab(BottomTab.library.title' "$PAD"
has "P11 iPadOS 15–17 有固定侧边栏回退" 'PadLegacySidebarShell' "$PAD"
has "P12 旧系统侧边栏 + 详情两栏" 'HStack(spacing: 0)' "$PAD"
has "P13 旧系统侧边栏响应式宽度" 'min(max(geometry.size.width * 0.24, 232), 300)' "$PAD"
has "P14 旧系统页面复用媒体库" 'LibrarySection()' "$PAD"
has "P15 旧系统页面复用快闪" 'FlashSection()' "$PAD"
has "P16 旧系统页面复用发现" 'DiscoverSection()' "$PAD"
has "P17 旧系统页面复用订阅" 'SubscriptionSection()' "$PAD"
has "P18 旧系统页面复用设置" 'SettingsSection()' "$PAD"
has "P19 PadShell 显式开启宽屏布局" '.environment(\.momPadWideLayout, true)' "$PAD"

echo "── iPad 门禁 · 宽度策略隔离 ──"

has "P20 宽屏环境默认关闭" 'static let defaultValue: Bool = false' "$PAD_LAYOUT"
has "P21 仅在 PadShell 且 regular 宽度放宽" 'if padWideLayout && sizeClass == .regular {' "$PAD_LAYOUT"
has "P22 大屏内容宽度 1040" 'maxWidth: CGFloat = 1040' "$PAD_LAYOUT"
has "P23 TabPage 大屏宽度 1040" 'return 1040' "$ROOT_SHELL"
has "P24 TabPage iPhone/窄屏保持 700 规则" 'return sizeClass == .regular ? 700 : nil' "$ROOT_SHELL"
has "P25 发现页接入可读宽度" '.momPadReadableWidth(1040)' "$DISC"
has "P26 订阅页接入可读宽度" '.momPadReadableWidth(1040)' "$SUBSCRIPTION"

echo "── iPad 门禁 · 夹具自检 ──"
for f in "$PAD" "$ROOT_SHELL" "$PAD_LAYOUT" "$INFO"; do
  if [ -f "$f" ]; then ok "P27 夹具存在 $(basename "$f")"; else bad "P27 夹具存在 $(basename "$f")"; fi
done

echo "── iPad 门禁：$PASS 通过 / $FAIL 失败 ──"
if [ "$FAIL" -gt 0 ]; then
  printf '阻断发布：\n'
  for f in "${FAILED[@]}"; do printf '  - %s\n' "$f"; done
  exit 1
fi