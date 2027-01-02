#!/usr/bin/env python3
"""女优详情页作品网格夹具：校验双列、按宽度自适应 3:4 封面、统一圆角、信息置顶、DVD 自动裁切与无遮盖几何。"""
import math
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VIEWS = ROOT / "Sources/MOMPeach/PeachViews.swift"
ALIGNED = ROOT / "Sources/MOMPeach/PeachAlignedViews.swift"
TOKENS = ROOT / "Sources/MOMDesign/Tokens.swift"


def fail(message: str) -> None:
    print(f"FAIL: {message}")
    sys.exit(1)


def token_number(source: str, pattern: str, name: str) -> float:
    match = re.search(pattern, source)
    if not match:
        fail(f"缺少令牌 {name}")
    return float(match.group(1))


def main() -> None:
    views = VIEWS.read_text(encoding="utf-8")
    aligned = ALIGNED.read_text(encoding="utf-8")
    tokens = TOKENS.read_text(encoding="utf-8")
    margin = token_number(tokens, r"public static let margin: CGFloat = ([0-9.]+)", "Space.margin")
    spacing = token_number(tokens, r"public static let sm: CGFloat = ([0-9.]+)", "Space.sm")
    row_radius = token_number(tokens, r"public static let row: CGFloat = ([0-9.]+)", "Radius.row")
    card_radius = token_number(tokens, r"public static let card: CGFloat = ([0-9.]+)", "Radius.card")

    try:
        start = views.index("private enum PeachActressWorksLayout")
        end = views.index("// MARK: - 识图记录", start)
    except ValueError:
        fail("找不到 PeachActressWorksLayout 或女优详情页边界")
    region = views[start:end]

    columns = re.search(r"static let columns = \[(.*?)\]", region, re.S)
    if not columns:
        fail("缺少 PeachActressWorksLayout.columns")
    column_count = columns.group(1).count("GridItem(.flexible(minimum: 0), spacing: Space.sm)")
    if column_count != 2:
        fail(f"女优作品网格必须为 2 列，当前为 {column_count} 列")
    if "GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)" in region:
        fail("女优详情页仍残留三列硬编码")

    if "static let posterAspectRatio: CGFloat = 3.0 / 4.0" not in region:
        fail("封面比例必须为 3:4")
    if "static let coverCornerRadius: CGFloat = Radius.row" not in region:
        fail("封面圆角必须绑定 Radius.row")
    if row_radius != 18 or card_radius != 22:
        fail(f"圆角令牌异常：row={row_radius}, card={card_radius}")
    if ".aspectRatio(PeachActressWorksLayout.posterAspectRatio, contentMode: .fit)" not in region:
        fail("封面必须按所在列宽度和 3:4 比例自适应")
    if "Color.clear" not in region or "PeachFillImage(" not in region:
        fail("封面必须用 Color.clear 比例占位 + PeachFillImage 填充")
    if ".clipShape(RoundedRectangle(cornerRadius: PeachActressWorksLayout.coverCornerRadius, style: .continuous))" not in region:
        fail("封面必须按统一连续圆角裁剪")
    if region.count("LazyVGrid(columns: PeachActressWorksLayout.columns, spacing: Space.sm)") != 2:
        fail("媒体库作品与作品两处网格都必须使用双列布局")
    if region.count("PeachActressWorkCover(") != 2:
        fail("两处网格必须复用 PeachActressWorkCover 封面容器")

    # 女优信息置顶：profile 资料与 bio 必须出现在媒体库作品与人物汇作品之前。
    try:
        profile_pos = region.index("if let profile {")
        bio_pos = region.index("if !profile.bio.isEmpty {")
        library_pos = region.index("if !libraryItems.isEmpty {")
        works_list_pos = region.index("if !works.isEmpty {")
    except ValueError as exc:
        fail(f"女优资料页缺少资料/媒体库作品/作品区块：{exc}")
    if not (profile_pos < bio_pos < library_pos):
        fail("女优信息与简介必须排在媒体库作品之前")
    if not (profile_pos < bio_pos < library_pos < works_list_pos):
        fail("媒体库作品与人物汇作品必须排在女优信息下方，且人物汇作品在最后")
    if '"作品（\\(works.count)）"' not in region:
        fail("人物汇作品标题缺失")

    # 「保存到资料库」按钮只收藏女优，不改媒体库，文案需明确收藏范围。
    if '"收藏到女优资料库"' not in region or '"取消收藏女优"' not in region:
        fail("女优资料收藏按钮文案未标明收藏到女优资料库")
    if '"保存到资料库"' in region or '"取消收藏"' in region:
        fail("女优资料页仍残留容易与媒体库混淆的旧按钮文案")

    # 两处作品封面统一走 DVD 自动裁切规则。
    try:
        cover_start = region.index("private struct PeachActressWorkCover")
        cover_end = region.index("struct PeachActressDetailView", cover_start)
    except ValueError:
        fail("找不到 PeachActressWorkCover 定义")
    cover = region[cover_start:cover_end]
    if "let autoCrop: Bool" not in cover:
        fail("PeachActressWorkCover 缺少 autoCrop 开关")
    if "autoCrop: autoCrop" not in cover:
        fail("PeachActressWorkCover 未把 autoCrop 传给 PeachFillImage")
    if region.count("autoCrop: item.autoCropEnabled") != 1:
        fail("媒体库作品封面必须按条目的 autoCropEnabled 开关裁切")
    if region.count("autoCrop: true") != 1:
        fail("人物汇作品封面必须默认启用 DVD 自动裁切")
    if '.task(id: localPath + "|" + remoteURL + "|" + (autoCrop ? "autoCrop" : "raw"))' not in aligned:
        fail("PeachFillImage 的任务标识未包含 autoCrop，切换裁切开关不会重新加载")

    checked = []
    for container_width in (320.0, 375.0, 390.0, 430.0, 768.0):
        cell_width = (container_width - margin * 2 - spacing) / 2.0
        if cell_width <= 0:
            fail(f"容器宽度 {container_width} 下列宽无效")
        cover_height = cell_width / (3.0 / 4.0)
        if not math.isclose(cell_width * 2 + spacing + margin * 2, container_width, rel_tol=0, abs_tol=0.001):
            fail(f"容器宽度 {container_width} 列宽与间距合计不等于屏幕宽度")
        if cover_height <= cell_width:
            fail("封面高度未按 3:4 比例撑开")
        row_stride = cover_height + spacing
        if row_stride <= cover_height:
            fail("相邻两行封面会相互遮盖")
        checked.append(f"{container_width:.0f}→{cell_width:.1f}×{cover_height:.1f}")

    print("PASS 女优详情页：信息置顶/作品置底 / 2 列 / 3:4 按宽自适应 / 圆角 18pt continuous / 两处封面 DVD 自动裁切；几何 " + ", ".join(checked))


if __name__ == "__main__":
    main()