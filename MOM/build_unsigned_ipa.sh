#!/usr/bin/env bash
# 产出未签名 ipa：质量门禁 → 构建 → 告警门禁 → 注入图标 → patch sdk → 产物校验 → 行为门禁 → 打包 → 记版本
#
# 两道门禁任一失败即中断，不出包，不覆盖已有 ipa。
#
# 为什么要 patch sdk：xtool 用 `-target arm64-apple-ios15.0` 编译，swiftc 会把 target
# 里的版本同时写进 minos 和 sdk。iOS 26 判断"是否启用 Liquid Glass"只看 sdk 字段，
# sdk < 26 会把整个 App 当老 App 按兼容外观渲染（旧 tab bar、旧开关、无玻璃）。
# 因此这里把 sdk 改写成真实 SDK 版本 27.1，minos 保持 15.0 不动。
#
# 为什么图标要单独编译：xtool/SwiftPM 不跑 actool，Assets.xcassets 不会被编译成
# Assets.car。这里调用本地 Linux actool 把 AppIcon / MOMDark / MOMLight 三套
# appiconset 编成真正的 Assets.car（Info.plist 登记 CFBundleIconName），同时保留
# 散装 PNG 作为旧系统回退，确保 iOS 26/27 的 setAlternateIconName 能命中资源。
#
# 体积策略（后续固定执行）：
# 1) 可压缩资源一律先 raw DEFLATE 压缩再 AES-GCM 加密（prepare_build.py 的 MOM2）。
# 2) Assets.car 只编设备尺寸，ios-marketing 1024 在打包副本中剔除；主 iTunesArtwork
#    保留 1024 给安装器，深/浅预览图在打包时由母版生成 300×300。
set -euo pipefail
cd "$(dirname "$0")"

export PATH="$HOME/.local/bin:$PATH"

APP_NAME="MOM"
OUT_IPA="MOM-unsigned.ipa"
EXPECTED_MINOS="15.0"
EXPECTED_SDK="27.1"
EXPECTED_BUNDLE_ID="com.hzs.mom"
LOG="gates/build.log"
ICON_DIR="Resources/AppIcon"
ROOT="$(pwd)"
STAGE="$ROOT/.hardening/stage"
WORK="$ROOT/.hardening/work"

mkdir -p gates
chmod +x gates/*.sh

echo "[0/10] 质量门禁（源码）"
./gates/quality_gate.sh source

echo "[1/10] 安全准备（加密配置、资源预加密、Swift 标识符混淆、源文件名扰动）"
rm -rf .hardening
mkdir -p .hardening
python3 tools/security/prepare_build.py --root "$ROOT" --stage "$STAGE" --work "$WORK"

echo "[2/10] 构建（release，未签名，混淆源码副本）"
rm -rf "$STAGE/xtool"
set -o pipefail
(cd "$STAGE" && xtool dev build -c release 2>&1) | tee "$ROOT/$LOG"
set +o pipefail

echo "[3/10] 质量门禁（构建告警）"
./gates/quality_gate.sh build

APP_DIR="$STAGE/xtool/${APP_NAME}.app"
BIN="$APP_DIR/$APP_NAME"
[ -d "$APP_DIR" ] || { echo "构建产物不存在: $APP_DIR"; exit 1; }

echo "[3b/10] 注入更新检查指纹（构建时间 + 源码哈希）"
python3 - "$APP_DIR/Info.plist" <<'PYFINGERPRINT'
import datetime, hashlib, os, plistlib, sys
plist_path = sys.argv[1]
root = os.getcwd()
h = hashlib.sha256()
paths = []
for base in ("Sources", "Resources", "tools/security"):
    for dirpath, dirnames, filenames in os.walk(os.path.join(root, base)):
        dirnames[:] = sorted(d for d in dirnames if d not in ("__pycache__", "build_cache"))
        for name in sorted(filenames):
            if name == ".DS_Store":
                continue
            paths.append(os.path.join(dirpath, name))
paths.append(os.path.join(root, "Package.swift"))
paths.append(os.path.join(root, "Info.plist"))
for path in sorted(paths):
    rel = os.path.relpath(path, root)
    h.update(rel.encode("utf-8") + b"\0")
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
source_hash = h.hexdigest()
info = plistlib.load(open(plist_path, "rb"))
info["MOMBuildTimestamp"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
info["MOMSourceHash"] = source_hash
plistlib.dump(info, open(plist_path, "wb"))
print("  MOMSourceHash=%s…  MOMBuildTimestamp=%s" % (source_hash[:12], info["MOMBuildTimestamp"]))
PYFINGERPRINT

echo "[4/10] 编译 Assets.xcassets → Assets.car 并注入 AppIcon 与模块品牌图标"
ACTOOL_BIN="${ACTOOL:-}"
if [ -z "$ACTOOL_BIN" ]; then
  for candidate in "tools/actool" ".build-actool/out/release/actool"; do
    if [ -x "$candidate" ]; then ACTOOL_BIN="$candidate"; break; fi
  done
fi
[ -n "$ACTOOL_BIN" ] || { echo "缺少本地 actool：请设置 ACTOOL 或先构建 tools/actool"; exit 1; }
ASSET_WORK="xtool/AssetsCompile"
ASSET_SOURCE="xtool/AssetsSource"
rm -rf "$ASSET_WORK" "$ASSET_SOURCE" && mkdir -p "$ASSET_WORK"
# 打包策略：工作副本剔除 ios-marketing 1024 图标再编译 Assets.car，源码母版保持不动。
python3 tools/security/prune_asset_catalog.py Resources/Assets.xcassets "$ASSET_SOURCE"
"$ACTOOL_BIN" \
  --output-format human-readable-text --notices --warnings --errors --compress-pngs \
  --include-all-app-icons --app-icon AppIcon --alternate-app-icon MOMDark --alternate-app-icon MOMLight \
  --enable-on-demand-resources NO --development-region zh-Hans \
  --target-device iphone --target-device ipad --minimum-deployment-target 15.0 --platform iphoneos \
  --output-partial-info-plist "$ASSET_WORK/partial-info.plist" \
  --compile "$ASSET_WORK" "$ASSET_SOURCE"
[ -f "$ASSET_WORK/Assets.car" ] || { echo "actool 未生成 Assets.car"; exit 1; }
cp "$ASSET_WORK/Assets.car" "$APP_DIR/Assets.car"
echo "  Assets.car 已注入（$(wc -c < "$APP_DIR/Assets.car" | tr -d ' ') 字节）"

count=0
for f in "$ICON_DIR"/AppIcon*.png "$ICON_DIR"/MOM*.png "$ICON_DIR"/iTunesArtwork*.png; do
  case "$(basename "$f")" in
    AppIcon-1024.png|MOMLight-1024.png|MOMDark-1024.png|AppIcon-source.png|iTunesArtworkDark@2x.png|iTunesArtworkLight@2x.png) continue ;;
  esac
  cp "$f" "$APP_DIR/"
  count=$((count + 1))
done
echo "  已拷入 ${count} 张图标回退 PNG（不含母版/源图）"
# 深/浅预览图只用于设置页 86pt 缩略图，由 1024 母版现场生成 300×300，避免再带两张 1.2MB 大图。
python3 - "$ICON_DIR" "$APP_DIR" <<'PYPREVIEW'
from PIL import Image
import os, sys
icon_dir, app_dir = sys.argv[1:3]
for master, name in [("MOMDark-1024.png", "iTunesArtworkDark@2x.png"),
                     ("MOMLight-1024.png", "iTunesArtworkLight@2x.png")]:
    src = os.path.join(icon_dir, master)
    if not os.path.exists(src):
        sys.exit("缺少预览母版: " + src)
    im = Image.open(src).convert("RGB").resize((300, 300), Image.LANCZOS)
    dst = os.path.join(app_dir, name)
    im.save(dst, format="PNG", optimize=True)
    print("  预览图 %s 300×300 / %d 字节" % (name, os.path.getsize(dst)))
PYPREVIEW
cp "Resources/OneMark.png" "$APP_DIR/"
echo "  OneMark.png 已拷入"
cp "Resources/HuangguoMark.png" "$APP_DIR/"
echo "  HuangguoMark.png 已拷入"
cp "Resources/BuyGuaMark.png" "$APP_DIR/"
cp "Resources/BuyGuaMarkLight.png" "$APP_DIR/"
echo "  BuyGuaMark.png + BuyGuaMarkLight.png 已拷入（深/浅模式自适应）"
cp "Resources/JavMark.png" "$APP_DIR/"
cp "Resources/JavMarkLight.png" "$APP_DIR/"
echo "  JavMark.png + JavMarkLight.png 已拷入（深/浅模式自适应）"
mkdir -p "$APP_DIR/SeedSources"
cp Resources/SeedSources/*.json "$APP_DIR/SeedSources/"
echo "  内置订阅示例 $(ls Resources/SeedSources/*.json | wc -l | tr -d ' ') 份已拷入"
for f in Resources/renwuhb-index.json Resources/PeachGenreTaxonomy.json Resources/PeachScrapeAdDomains.json Resources/LTXCatalog.json; do
  if [ -f "$f" ]; then
    cp "$f" "$APP_DIR/"
    echo "  $(basename "$f") 已拷入"
  else
    echo "  缺少资源: $f"; exit 1
  fi
done

echo "[5/10] patch LC_BUILD_VERSION.sdk → ${EXPECTED_SDK} + iOS 16/17 SwiftUICore 兼容"
python3 tools/patch_ios16_swiftuicore.py "$BIN"
python3 - "$BIN" "$EXPECTED_SDK" <<'PY'
import struct, sys

binary, sdk_str = sys.argv[1], sys.argv[2]
major, minor = (sdk_str.split(".") + ["0"])[:2]
sdk_value = (int(major) << 16) | (int(minor) << 8)

d = bytearray(open(binary, "rb").read())
if struct.unpack("<I", d[:4])[0] != 0xfeedfacf:
    sys.exit("不是 MH_MAGIC_64 二进制")

ncmds = struct.unpack("<I", d[16:20])[0]
off = 32
hit = 0
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack("<II", d[off:off + 8])
    if cmd == 0x32:                      # LC_BUILD_VERSION
        old = struct.unpack("<I", d[off + 16:off + 20])[0]
        struct.pack_into("<I", d, off + 16, sdk_value)
        print("  LC_BUILD_VERSION.sdk %#x → %#x" % (old, sdk_value))
        hit += 1
    elif cmd == 0x25:                    # LC_VERSION_MIN_IPHONEOS
        old = struct.unpack("<I", d[off + 12:off + 16])[0]
        struct.pack_into("<I", d, off + 12, sdk_value)
        print("  LC_VERSION_MIN_IPHONEOS.sdk %#x → %#x" % (old, sdk_value))
        hit += 1
    off += cmdsize

if hit == 0:
    sys.exit("未找到可 patch 的 build version 命令")

open(binary, "wb").write(d)
PY

echo "[6/10] 校验构建产物"
python3 - "$BIN" "$APP_DIR/Info.plist" "$EXPECTED_MINOS" "$EXPECTED_SDK" "$EXPECTED_BUNDLE_ID" "$APP_DIR" <<'PY'
import struct, plistlib, sys, os

binary, plist_path, expected_minos, expected_sdk, expected_id, app_dir = sys.argv[1:7]

d = open(binary, "rb").read()
ncmds = struct.unpack("<I", d[16:20])[0]
off = 32
minos = sdk = None
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack("<II", d[off:off + 8])
    if cmd == 0x32:
        _, m, s, _n = struct.unpack("<IIII", d[off + 8:off + 24])
        minos = "%d.%d" % (m >> 16, (m >> 8) & 0xFF)
        sdk = "%d.%d" % (s >> 16, (s >> 8) & 0xFF)
    off += cmdsize

info = plistlib.load(open(plist_path, "rb"))
print("  minos: %s  sdk: %s  MinimumOSVersion: %s  BundleID: %s  Name: %s"
      % (minos, sdk, info.get("MinimumOSVersion"),
         info.get("CFBundleIdentifier"), info.get("CFBundleDisplayName")))

if minos != expected_minos:
    sys.exit("minos 不符预期 %s" % expected_minos)
if sdk != expected_sdk:
    sys.exit("sdk 不符预期 %s（Liquid Glass 不会启用）" % expected_sdk)
if info.get("MinimumOSVersion") != expected_minos:
    sys.exit("Info.plist MinimumOSVersion 不符预期")
if info.get("CFBundleIdentifier") != expected_id:
    sys.exit("Bundle ID 不符预期")
if info.get("CFBundleDisplayName") != "MOM":
    sys.exit("显示名不符预期")

icons = info.get("CFBundleIconFiles") or []
if not icons:
    sys.exit("Info.plist 未登记 CFBundleIconFiles（系统会显示默认白图标）")
car_path = os.path.join(app_dir, "Assets.car")
if not os.path.exists(car_path) or os.path.getsize(car_path) < 1024:
    sys.exit("缺少 Assets.car（iOS 26/27 备用图标不会生效）")
for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
    block = info.get(key) or {}
    primary = block.get("CFBundlePrimaryIcon") or {}
    if primary.get("CFBundleIconName") != "AppIcon":
        sys.exit("%s CFBundlePrimaryIcon.CFBundleIconName 必须为 AppIcon" % key)
    alts = block.get("CFBundleAlternateIcons") or {}
    for name in ("MOMDark", "MOMLight"):
        item = alts.get(name) or {}
        if item.get("CFBundleIconName") != name:
            sys.exit("%s 缺少 CFBundleAlternateIcons.%s.CFBundleIconName" % (key, name))
        if not item.get("CFBundleIconFiles"):
            sys.exit("%s 缺少 %s 回退 CFBundleIconFiles" % (key, name))
import glob
missing = [n for n in icons
           if not glob.glob(os.path.join(app_dir, n + "*.png"))]
if missing:
    sys.exit("图标文件缺失: %s" % ", ".join(missing))
for mark in ("BuyGuaMark.png", "BuyGuaMarkLight.png", "OneMark.png", "HuangguoMark.png"):
    if not os.path.exists(os.path.join(app_dir, mark)):
        sys.exit("品牌图标缺失: %s" % mark)
print("  CFBundleIconFiles: %s（Assets.car + 回退 PNG 齐全；MOMDark/MOMLight CFBundleIconName 已登记）" % ", ".join(icons))
PY

echo "[6b/10] 校验 iOS 16/17 兼容补丁"
python3 - "$BIN" <<'PY'
import struct, sys
binary = sys.argv[1]
d = open(binary, "rb").read()
ncmds = struct.unpack_from("<I", d, 16)[0]
off = 32
libs = []
fix = None
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack_from("<II", d, off)
    if cmd in (0x0C, 0x80000018, 0x8000001F, 0x20, 0x23):
        no = struct.unpack_from("<I", d, off + 8)[0]
        end = d.find(b"\0", off + no)
        libs.append((cmd, d[off + no:end].decode()))
    elif cmd == 0x80000034:
        fix = struct.unpack_from("<II", d, off + 8)
    off += cmdsize
names = [n for _, n in libs]
core = [i + 1 for i, n in enumerate(names) if n.endswith("/SwiftUICore.framework/SwiftUICore")]
ui = [i + 1 for i, n in enumerate(names) if n.endswith("/SwiftUI.framework/SwiftUI")]
assert len(core) <= 1 and len(ui) == 1, (core, ui)
ui_ord = ui[0]
assert fix is not None
fx = d[fix[0]:fix[0] + fix[1]]
ver, starts, imp_off, sym_off, cnt, fmt, _ = struct.unpack_from("<7I", fx, 0)
assert fmt == 1, fmt
left = 0
never_ui = False
for i in range(cnt):
    v = struct.unpack_from("<I", fx, imp_off + i * 4)[0]
    lib = v & 0xFF
    no = v >> 9
    end = fx.find(b"\0", sym_off + no)
    name = fx[sym_off + no:end].decode()
    if name == "_$ss5NeverO7SwiftUI4ViewACMc" and lib == ui_ord:
        never_ui = True
if core:
    core_ord = core[0]
    core_cmd = libs[core_ord - 1][0]
    assert core_cmd == 0x80000018, "SwiftUICore 必须为 LC_LOAD_WEAK_DYLIB"
    for i in range(cnt):
        v = struct.unpack_from("<I", fx, imp_off + i * 4)[0]
        if (v & 0xFF) == core_ord:
            left += 1
    assert left == 0, "仍有 %d 个导入绑定 SwiftUICore" % left
    print("  SwiftUICore 弱链接；0 个导入指向 SwiftUICore；Never:View → SwiftUI (ordinal %d)" % ui_ord)
else:
    assert never_ui, "Never:View 未绑定 SwiftUI"
    print("  无 SwiftUICore 依赖（直接绑定 SwiftUI）；Never:View → SwiftUI (ordinal %d)" % ui_ord)
PY

echo "[6c/10] 符号裁剪（去掉清晰符号表、调试段、重定位）"
OBJCOPY_BIN="${OBJCOPY:-}"
if [ -z "$OBJCOPY_BIN" ]; then
  for candidate in "/home/user/opt/swift/usr/bin/llvm-objcopy" "$HOME/opt/swift/usr/bin/llvm-objcopy"; do
    if [ -x "$candidate" ]; then OBJCOPY_BIN="$candidate"; break; fi
  done
fi
[ -n "$OBJCOPY_BIN" ] || { echo "缺少 llvm-objcopy，无法执行符号裁剪"; exit 1; }
BEFORE_SIZE=$(wc -c < "$BIN" | tr -d ' ')
"$OBJCOPY_BIN" --strip-all "$BIN" "$BIN.stripped"
mv "$BIN.stripped" "$BIN"
chmod +x "$BIN"
AFTER_SIZE=$(wc -c < "$BIN" | tr -d ' ')
echo "  符号裁剪：${BEFORE_SIZE} → ${AFTER_SIZE} 字节"
python3 tools/security/sanitize_binary_paths.py --binary "$BIN" --size 1

echo "[6d/10] 资源改名/目录扰动/加密/JS 混淆 + 全包封印"
python3 tools/security/apply_bundle_hardening.py --root "$ROOT" --app "$APP_DIR" --work "$WORK"
python3 tools/security/patch_seals.py --app "$APP_DIR" --work "$WORK"

echo "[7/10] 行为门禁"
./gates/behavior_gate.sh
./gates/ipad_gate.sh

echo "[8/10] 打包为未签名 ipa（最高压缩级别）"
rm -rf Payload "$OUT_IPA"
mkdir -p Payload
cp -R "$APP_DIR" Payload/
zip -qry -9 "$OUT_IPA" Payload
rm -rf Payload

echo "[9/10] 安全加固门禁（IPA 明文泄露 / 资源封印 / 符号裁剪 / 完整性指纹）"
./gates/hardening_gate.sh "$OUT_IPA" "$WORK"

echo "[10/10] 记录发布版本"
python3 - "$APP_DIR/Info.plist" ".last_release_version" <<'PY'
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
v = (d.get("CFBundleShortVersionString", "0"), d.get("CFBundleVersion", "0"))
open(sys.argv[2], "w").write("%s %s\n" % v)
print("  版本 %s（构建 %s）" % v)
PY

echo "完成"
echo "  产物: $(pwd)/${OUT_IPA}  ($(du -h "$OUT_IPA" | cut -f1))"