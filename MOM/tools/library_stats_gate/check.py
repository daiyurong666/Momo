#!/usr/bin/env python3
"""媒体库「已入库」统计口径夹具：扫描候选与待读 115 产物不得计入已入库。"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STORE = ROOT / "Sources/MOMPeach/PeachLibraryStore.swift"
ALIGNED = ROOT / "Sources/MOMPeach/PeachAlignedViews.swift"
SETTINGS = ROOT / "Sources/MOM/Features/Settings/SettingsSection.swift"
SETTINGS_SCREENS = ROOT / "Sources/MOMPeach/PeachSettingsScreens.swift"
VIEWS = ROOT / "Sources/MOMPeach/PeachViews.swift"
PIPELINE = ROOT / "Sources/MOMPeach/PeachPipelineService.swift"
SCAN_SIM = ROOT / "tools/scan_sim/main.swift"


def fail(message: str) -> None:
    print(f"FAIL: {message}")
    sys.exit(1)


def body(text: str, start_marker: str, end_marker: str | None = None) -> str:
    i = text.index(start_marker)
    chunk = text[i:]
    if end_marker:
        j = chunk.find(end_marker)
        if j > 0:
            chunk = chunk[:j]
    return chunk


def main() -> None:
    store = STORE.read_text(encoding="utf-8")
    aligned = ALIGNED.read_text(encoding="utf-8")
    settings = SETTINGS.read_text(encoding="utf-8")
    screens = SETTINGS_SCREENS.read_text(encoding="utf-8")
    views = VIEWS.read_text(encoding="utf-8")
    pipeline = PIPELINE.read_text(encoding="utf-8")
    scan_sim = SCAN_SIM.read_text(encoding="utf-8")

    # 1) 真实「已入库」口径：已刮削且已完成 115 产物读取（不再待读）。
    if not re.search(r"public var importedItems: \[PeachLibraryItem\]\s*\{\s*items\.filter\s*\{\s*\$0\.status == \.scraped && !\$0\.needsMetadataHydration\s*\}\s*\}", store):
        fail("PeachLibraryStore 缺少 importedItems = scraped && !needsMetadataHydration 口径")

    # 2) 设置入口只显示真正已入库数量，不再把全部扫描候选当已入库。
    count_text = body(settings, "private struct SettingsLibraryCountValueText", "private struct SettingsHalfSheet")
    if "peachLibrary.importedItems.count" not in count_text:
        fail("设置页「媒体库统计」入口未改用 importedItems")
    if "peachLibrary.items.count" in count_text:
        fail("设置页「媒体库统计」入口仍用 items.count 标已入库")

    # 3) 统计弹层分列总条目/已入库/待读/待刮削并写明口径说明。
    stats = body(aligned, "public struct PeachLibraryStatsView", "public struct PeachMemory")
    for needle in [
        'statRow("媒体库总条目（含候选）", "\\(library.items.count)")',
        'statRow("已入库", "\\(library.importedItems.count)")',
        'statRow("待读 115 产物", "\\(library.hydrationItems.count)")',
        'statRow("待刮削 / 失败", "\\(library.unscrapedItems.count)")',
        '已入库只统计完成 115 产物读取的条目；扫描候选、待读产物与待刮削单独列出，重新扫描不会重复计入已入库。',
    ]:
        if needle not in stats:
            fail(f"媒体库统计弹层缺少：{needle}")
    if 'statRow("已入库", "\\(library.scrapedItems.count)")' in stats:
        fail("媒体库统计弹层仍用 scrapedItems 统计已入库")
    if 'statRow("已入库", "\\(library.items.count)")' in stats:
        fail("媒体库统计弹层仍用 items.count 统计已入库")

    # 4) 概览、备份说明、扫描任务行与流水线进度统一使用 importedItems。
    if '已入库 \\(library.importedItems.count) 条' not in views:
        fail("媒体库概览未用 importedItems 统计已入库")
    if '已入库 \\(library.scrapedItems.count)' in views:
        fail("媒体库概览仍用 scrapedItems 统计已入库")
    if '已入库 \\(library.items.count) 条记录' in screens:
        fail("账本备份说明仍把 items.count 标成已入库")
    if '已入库 \\(library.importedItems.count) 条' not in screens:
        fail("账本备份说明未展示 importedItems 已入库数")
    if aligned.count("已入库 \\(library.importedItems.count) 条") < 1:
        fail("扫描任务行未用 importedItems 统计已入库")
    if pipeline.count("next.importedCount = store.importedItems.count") != 2:
        fail("入库/扫描进度 importedCount 未全部改用 importedItems（当前 %d 处）" % pipeline.count("next.importedCount = store.importedItems.count"))
    if "importedCount = store.scrapedItems.count" in pipeline:
        fail("流水线进度仍把 scrapedItems 当已入库")
    for needle in [
        "已入库 \\(store.importedItems.count) 条",
        "imported=\\(store.importedItems.count)",
    ]:
        if needle not in pipeline:
            fail(f"流水线日志未统一 importedItems：{needle}")
    if "已入库 \\(scrapedItems.count)" in store or "已入库 \\(store.scrapedItems.count)" in pipeline:
        fail("日志仍把 scrapedItems 标为已入库")

    # 5) 扫描模拟器实际断言：首轮待读不计已入库、重扫不增长、读取成功后计入、失败不计入、重试成功计入。
    for needle in [
        "首轮扫描预标已入库待读不计入真正已入库",
        "再次扫描合并不增长已入库统计",
        "入库读取完成后已入库统计为 1",
        "已入库后再次扫描已入库统计不增长",
        "入库读取失败/暂停时不计入真正已入库统计",
        "重试成功后已入库统计为 1",
        "store.importedItems.isEmpty",
        "store.importedItems.count == 1",
    ]:
        if needle not in scan_sim:
            fail(f"扫描模拟器缺少口径断言：{needle}")

    print("PASS 媒体库统计口径：importedItems 仅统计完成 115 产物读取；设置/统计弹层/概览/备份/进度统一；模拟器 6 条口径断言已登记")


if __name__ == "__main__":
    main()
