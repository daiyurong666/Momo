#!/usr/bin/env python3
"""从透明底标志生成 iOS 浅色 / 深色两套 AppIcon（不透明底）。

用法:
  python3 tools/make_theme_appicon.py <源图> <输出目录> light
  python3 tools/make_theme_appicon.py <源图> <输出目录> dark

light 写入 AppIcon*.png，作为 CFBundlePrimaryIcon；
dark 写入 AppIconDark*.png，作为 CFBundleAlternateIcons[AppIconDark]。
iOS 图标不能带 alpha，脚本最终统一转成 RGB。
"""
import os
import sys

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter

# (基础文件名, 边长)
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


def lerp(a, b, t):
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def gradient(size, top, bottom):
    image = Image.new("RGB", (size, size))
    draw = ImageDraw.Draw(image)
    for y in range(size):
        draw.line([(0, y), (size, y)], fill=lerp(top, bottom, y / (size - 1)))
    return image.convert("RGBA")


def radial_glow(size, color, center, radius, alpha):
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    cx, cy = center
    draw.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=alpha)
    mask = mask.filter(ImageFilter.GaussianBlur(radius * 0.34))
    layer = Image.new("RGBA", (size, size), color + (0,))
    layer.putalpha(mask)
    return layer


def master(source, dark):
    size = 1024
    if dark:
        background = gradient(size, (13, 8, 13), (43, 13, 29))
        glow = radial_glow(size, (255, 56, 138), (512, 530), 420, 120)
    else:
        background = gradient(size, (255, 251, 252), (255, 228, 238))
        glow = radial_glow(size, (255, 130, 174), (512, 520), 430, 70)
    canvas = Image.alpha_composite(background, glow)

    logo = Image.open(source).convert("RGBA")
    bbox = logo.getchannel("A").getbbox()
    if bbox:
        logo = logo.crop(bbox)
    if dark:
        # 深色底上稍微提亮主体，避免粉色发灰。
        rgb = logo.convert("RGB")
        rgb = ImageEnhance.Brightness(rgb).enhance(1.08)
        rgb = ImageEnhance.Color(rgb).enhance(1.08)
        logo = Image.merge("RGBA", (*rgb.split(), logo.getchannel("A")))

    # 78% 宽度，给 iOS 圆角遮罩留安全边距。
    target = int(size * 0.78)
    scale = min(target / logo.width, target / logo.height)
    logo = logo.resize(
        (max(1, round(logo.width * scale)), max(1, round(logo.height * scale))),
        Image.LANCZOS,
    )

    # 柔和的投影/辉光，让标志和背景分层。
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow_mask = Image.new("L", (size, size), 0)
    shadow_mask.paste(
        logo.getchannel("A"),
        ((size - logo.width) // 2, (size - logo.height) // 2 + 14),
    )
    shadow_mask = shadow_mask.filter(ImageFilter.GaussianBlur(22))
    shadow_color = (255, 50, 130, 120) if dark else (180, 30, 90, 64)
    shadow_layer = Image.new("RGBA", (size, size), shadow_color)
    shadow_layer.putalpha(shadow_mask)
    shadow = Image.alpha_composite(shadow, shadow_layer)
    canvas = Image.alpha_composite(canvas, shadow)

    canvas.alpha_composite(
        logo,
        ((size - logo.width) // 2, (size - logo.height) // 2),
    )
    return canvas.convert("RGB")


def main():
    if len(sys.argv) != 4 or sys.argv[3] not in ("light", "dark"):
        sys.exit("用法: make_theme_appicon.py <源图> <输出目录> light|dark")
    source, out, mode = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(out, exist_ok=True)
    dark = mode == "dark"
    im = master(source, dark)

    prefix = "AppIconDark" if dark else "AppIcon"
    for base, size in SPECS:
        if dark:
            name = base.replace("AppIcon", "AppIconDark", 1)
            if base.startswith("iTunesArtwork"):
                name = "iTunesArtworkDark@2x.png"
        else:
            name = base
        icon = im.resize((size, size), Image.LANCZOS)
        icon.save(os.path.join(out, name), format="PNG", optimize=True)
        print("  %-32s %d×%d" % (name, size, size))

    master_name = "AppIconDark-1024.png" if dark else "AppIcon-1024.png"
    im.resize((1024, 1024), Image.LANCZOS).save(
        os.path.join(out, master_name), format="PNG", optimize=True
    )
    print("  母版 %s" % master_name)


if __name__ == "__main__":
    main()