#!/usr/bin/env python3
"""从上传的 ONE 字标图扣出文字，生成透明 alpha 模板。

背景是灰色棋盘格，不是真正透明；这里用亮度差把近黑文字转成 alpha，
输出不带 RGB 杂边的黑色文字模板。SwiftUI 侧使用 .renderingMode(.template)
配合 .foregroundStyle(.primary)，深浅模式会自动取可读色。

用法: python3 tools/make_one_mark.py <源图> <输出 PNG>
"""
import sys
from PIL import Image, ImageChops

MAX_WIDTH = 1024
PADDING = 24


def main():
    src, dst = sys.argv[1], sys.argv[2]
    im = Image.open(src).convert("RGB")
    r, g, b = im.split()
    # 近黑文字 -> 高 alpha；浅色棋盘格 -> 0。保留边缘抗锯齿。
    darkest = ImageChops.darker(ImageChops.darker(r, g), b)
    alpha = darkest.point(lambda v: max(0, min(255, round((200 - v) * 255 / 200))))
    bbox = alpha.getbbox()
    if bbox is None:
        raise SystemExit("没有找到文字")
    alpha = alpha.crop(bbox)
    black = Image.new("RGB", alpha.size, (0, 0, 0))
    mark = Image.merge("RGBA", (*black.split(), alpha))

    # 紧贴字标裁切，保留少量内边距；输出横向长图，避免方形画布把字标缩小。
    canvas = Image.new("RGBA", (mark.width + PADDING * 2, mark.height + PADDING * 2), (0, 0, 0, 0))
    canvas.alpha_composite(mark, (PADDING, PADDING))
    if canvas.width > MAX_WIDTH:
        scale = MAX_WIDTH / canvas.width
        canvas = canvas.resize(
            (MAX_WIDTH, max(1, round(canvas.height * scale))),
            Image.LANCZOS,
        )
    canvas.save(dst, format="PNG", optimize=True)
    print("  %s  %d×%d  bbox=%s" % (dst, canvas.width, canvas.height, bbox))


if __name__ == "__main__":
    main()
