#!/usr/bin/env python3
"""图标资源门禁：尺寸逐张核对、必须不透明、必须被 Info.plist 登记，且深浅方案必须可区分。

主图标 AppIcon* 与深色备用 MOMDark* 使用同一套深色方案（默认安装即深色模式，不触发首启备用图标切换）；
浅色备用 MOMLight* 与深色备用 MOMDark* 互相切换。
注意：iOS 26/27 上备用图标名不能以 AppIcon 开头，否则 setAlternateIconName 回调成功但桌面不渲染；
且备用图标必须编进 Assets.car 并在 Info.plist 用 CFBundleIconName 登记，仅有散装 PNG 时切换会静默失败。
因此备用图标名与文件名统一为 MOMDark / MOMLight，禁止再使用 AppIconDark / AppIconLight。
透明底图标直接进包会被系统涂黑，所以这里强制 mode == RGB。
用法: python3 gates/check_icons.py <工程根>
"""
import hashlib
import json
import os
import plistlib
import sys

from PIL import Image, ImageStat

PRIMARY = {
    "AppIcon60x60@2x.png": 120,
    "AppIcon60x60@3x.png": 180,
    "AppIcon40x40@2x.png": 80,
    "AppIcon40x40@3x.png": 120,
    "AppIcon29x29@2x.png": 58,
    "AppIcon29x29@3x.png": 87,
    "AppIcon20x20@2x.png": 40,
    "AppIcon20x20@3x.png": 60,
    "AppIcon76x76.png": 76,
    "AppIcon76x76@2x~ipad.png": 152,
    "AppIcon83.5x83.5@2x~ipad.png": 167,
    "AppIcon40x40~ipad.png": 40,
    "AppIcon29x29~ipad.png": 29,
}

LIGHT_ALT_NAME = "MOMLight"
DARK_ALT_NAME = "MOMDark"
LIGHT_ALT = {name.replace("AppIcon", LIGHT_ALT_NAME, 1): size for name, size in PRIMARY.items()}
DARK_ALT = {name.replace("AppIcon", DARK_ALT_NAME, 1): size for name, size in PRIMARY.items()}


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> None:
    root = sys.argv[1]
    icon_dir = os.path.join(root, "Resources", "AppIcon")
    assets_dir = os.path.join(root, "Resources", "Assets.xcassets")
    info = plistlib.load(open(os.path.join(root, "Info.plist"), "rb"))

    icons = info.get("CFBundleIconFiles") or []
    if not icons:
        sys.exit("Info.plist 未登记 CFBundleIconFiles")
    if "AppIcon60x60" not in icons:
        sys.exit("CFBundleIconFiles 缺少 AppIcon60x60")

    for name, size in {**PRIMARY, **LIGHT_ALT, **DARK_ALT}.items():
        path = os.path.join(icon_dir, name)
        if not os.path.exists(path):
            sys.exit("缺少 %s" % name)
        im = Image.open(path)
        if im.size != (size, size):
            sys.exit("%s 尺寸 %s，应为 %d×%d" % (name, im.size, size, size))
        if im.mode != "RGB":
            sys.exit("%s 模式 %s，必须无 alpha" % (name, im.mode))

    # 主图标必须是深色方案，与显式深色备用逐字节一致；浅色备用必须确实更亮。
    primary_1024 = os.path.join(icon_dir, "AppIcon-1024.png")
    dark_1024 = os.path.join(icon_dir, "%s-1024.png" % DARK_ALT_NAME)
    light_1024 = os.path.join(icon_dir, "%s-1024.png" % LIGHT_ALT_NAME)
    for path in (primary_1024, dark_1024, light_1024):
        if not os.path.exists(path):
            sys.exit("缺少母版 %s" % os.path.basename(path))
    if digest(primary_1024) != digest(dark_1024):
        sys.exit("主图标 AppIcon-1024 与深色备用 %s-1024 不一致" % DARK_ALT_NAME)
    if digest(primary_1024) == digest(light_1024):
        sys.exit("浅色与深色图标母版完全相同")
    light_luma = sum(ImageStat.Stat(Image.open(light_1024).convert("RGB")).mean) / 3.0
    dark_luma = sum(ImageStat.Stat(Image.open(dark_1024).convert("RGB")).mean) / 3.0
    if light_luma - dark_luma < 18:
        sys.exit("浅色/深色图标亮度差不足（light %.1f / dark %.1f）" % (light_luma, dark_luma))

    # 安装器图标保留 1024 主图；设置页深/浅预览图只做 300×300，禁止回存 1.2MB 大图。
    artwork = os.path.join(icon_dir, "iTunesArtwork@2x.png")
    if not os.path.exists(artwork):
        sys.exit("缺少安装器图标 iTunesArtwork@2x.png")
    art_im = Image.open(artwork)
    if art_im.size != (1024, 1024) or art_im.mode != "RGB":
        sys.exit("iTunesArtwork@2x.png 必须为 1024×1024 RGB")
    for name in ("iTunesArtworkDark@2x.png", "iTunesArtworkLight@2x.png"):
        path = os.path.join(icon_dir, name)
        if not os.path.exists(path):
            sys.exit("缺少预览图 %s" % name)
        prev = Image.open(path)
        if prev.size != (300, 300) or prev.mode != "RGB":
            sys.exit("%s 必须为 300×300 RGB（打包策略：设置页 86pt 预览）" % name)

    # Asset Catalog 必须包含三套完整 appiconset，供打包脚本编译成 Assets.car。
    expected_sets = {
        "AppIcon": "AppIcon-1024.png",
        DARK_ALT_NAME: "%s-1024.png" % DARK_ALT_NAME,
        LIGHT_ALT_NAME: "%s-1024.png" % LIGHT_ALT_NAME,
    }
    for set_name, master_name in expected_sets.items():
        set_dir = os.path.join(assets_dir, "%s.appiconset" % set_name)
        contents_path = os.path.join(set_dir, "Contents.json")
        if not os.path.exists(contents_path):
            sys.exit("Assets.xcassets 缺少 %s.appiconset/Contents.json" % set_name)
        try:
            contents = json.load(open(contents_path))
        except Exception as exc:
            sys.exit("%s Contents.json 解析失败: %s" % (set_name, exc))
        images = contents.get("images") or []
        if len(images) < 10:
            sys.exit("%s.appiconset 尺寸不全（%d 项），无法编译完整 Assets.car" % (set_name, len(images)))
        for item in images:
            filename = item.get("filename")
            if not filename:
                continue
            path = os.path.join(set_dir, filename)
            if not os.path.exists(path):
                sys.exit("%s.appiconset 缺少图片 %s" % (set_name, filename))
            im = Image.open(path)
            if im.mode != "RGB":
                sys.exit("%s/%s 模式 %s，必须无 alpha" % (set_name, filename, im.mode))
        if not os.path.exists(os.path.join(set_dir, master_name)):
            sys.exit("%s.appiconset 缺少 1024 母版 %s" % (set_name, master_name))

    for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
        block = info.get(key, {})
        alt = block.get("CFBundleAlternateIcons", {})
        primary_icon = block.get("CFBundlePrimaryIcon", {})
        if primary_icon.get("CFBundleIconName") != "AppIcon":
            sys.exit("%s CFBundlePrimaryIcon 缺少 CFBundleIconName=AppIcon（Assets.car 主图标未登记）" % key)
        for bad in ("AppIconDark", "AppIconLight"):
            if bad in alt:
                sys.exit("%s 仍含 AppIcon 前缀备用名 %s（iOS 26/27 桌面不渲染）" % (key, bad))
        for alt_name in alt:
            if alt_name.lower().startswith("appicon"):
                sys.exit("%s 备用图标名 %s 不能以 AppIcon 开头（iOS 26/27 限制）" % (key, alt_name))
        for alt_name in (LIGHT_ALT_NAME, DARK_ALT_NAME):
            item = alt.get(alt_name, {})
            if item.get("CFBundleIconName") != alt_name:
                sys.exit("%s 缺少 %s.CFBundleIconName（Assets.car 备用图标未登记）" % (key, alt_name))
            files = item.get("CFBundleIconFiles") or []
            if "%s60x60" % alt_name not in files:
                sys.exit("%s 缺少 %s60x60 回退图标登记" % (key, alt_name))

    print("OK %d 张 + 3 套 Assets.xcassets（主深色 + MOMLight + MOMDark；CFBundleIconName 已登记；luma light %.1f / dark %.1f）" % (
        len(PRIMARY) + len(LIGHT_ALT) + len(DARK_ALT), light_luma, dark_luma))


if __name__ == "__main__":
    main()