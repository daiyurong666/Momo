#!/usr/bin/env python3
"""从 500×500 透明底星形生成 iOS 全套 AppIcon（不透明底）。

用法: python3 tools/make_appicon.py <源图> <输出目录>

底衬色取设计规范画布色 #F7F4F1：透明图标直接进包会被系统涂黑，必须先合成不透明底。
"""
import os
import sys

from PIL import Image

CANVAS = (0xF7, 0xF4, 0xF1, 0xFF)  # 规范 §2 画布浅色档

# (文件名, 边长) —— iOS 认的是文件名后缀，不是 Contents.json
SPECS = [
    ("AppIcon60x60@2x.png", 120),
    ("AppIcon60x60@3x.png", 180),
    ("AppIcon40x40@2x.png", 80),
    ("AppIcon40x40@3x.png", 120),
    ("AppIcon29x29@2x.png", 58),
    ("AppIcon29x29@3x.png", 87),
    ("AppIcon20x20@2x.png", 40),
    ("AppIcon20x20@3x.png", 60),
    ("AppIcon76x76.png", 76),
    ("AppIcon76x76@2x~ipad.png", 152),
    ("AppIcon83.5x83.5@2x~ipad.png", 167),
    ("AppIcon40x40~ipad.png", 40),
    ("AppIcon29x29~ipad.png", 29),
    ("iTunesArtwork@2x.png", 1024),
]


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("用法: make_appicon.py <源图> <输出目录>")
    src, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)

    im = Image.open(src).convert("RGBA")
    # 等比居中到正方形后合成不透明底
    side = max(im.size)
    canvas = Image.new("RGBA", (side, side), CANVAS)
    canvas.paste(im, ((side - im.width) // 2, (side - im.height) // 2), im)
    master = canvas.convert("RGB")  # 去掉 alpha，保证不透明

    for name, size in SPECS:
        icon = master.resize((size, size), Image.LANCZOS)
        icon.save(os.path.join(out, name), format="PNG", optimize=True)
        print("  %-28s %d×%d" % (name, size, size))

    # 母版留档，便于复查
    master.resize((1024, 1024), Image.LANCZOS).save(
        os.path.join(out, "AppIcon-1024.png"), format="PNG", optimize=True
    )
    print("  共 %d 张" % (len(SPECS) + 1))


if __name__ == "__main__":
    main()