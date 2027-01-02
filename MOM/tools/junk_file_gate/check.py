#!/usr/bin/env python3
"""垃圾识别静态契约：规则无副作用、常规/独立扫描同源、共享结果、多账号安全删除。"""
from pathlib import Path
import subprocess
import tempfile

MOM = Path(__file__).resolve().parents[2]
SRC = MOM / "Sources" / "MOMPeach"
rules = (SRC / "PeachJunkFileRules.swift").read_text()
view = (SRC / "PeachJunkFileView.swift").read_text()
store = (SRC / "PeachJunkFileStore.swift").read_text()
scanner = (SRC / "PeachMediaScanner.swift").read_text()
pipeline = (SRC / "PeachPipelineService.swift").read_text()
aligned = (SRC / "PeachAlignedViews.swift").read_text()
settings = (MOM / "Sources" / "MOM" / "Features" / "Settings" / "SettingsSection.swift").read_text()
models = (SRC / "PeachModels.swift").read_text()

checks = 0

def expect(condition: bool, message: str) -> None:
    global checks
    checks += 1
    if not condition:
        raise AssertionError(message)

for protected in ("ass", "ssa", "srt", "vtt", "nfo", "strm", "poster", "fanart", "fans"):
    expect(protected in rules, f"缺作品资料保护：{protected}")
for required in ("internetShortcutExtensions", "pageArchiveExtensions", "installerExtensions", "protectedSidecarExtensions",
                 "hasSiblingOriginal", "artworkName", "isSoftwareFile", "promoClusterFiles", "repeatedCopyFolders",
                 "promoDirectory", "directoryPack", "file.code.isEmpty", "fact.isPart"):
    expect(required in rules, f"缺附件分类或保护机制：{required}")
expect("reviewThreshold = 40" in rules and "highConfidenceThreshold = 60" in rules, "缺 60 分候选阈值与 40 分复核边界")
expect("result.score >= reviewThreshold" in rules and "result.score = min(result.score, highConfidenceThreshold - 1)" in rules, "缺候选阈值与弱证据降档")
expect("videoStemsByDirectory" in rules and "repeatedCopyCounts" in rules and "promoNeighboursByDirectory" in rules, "缺正片兄弟/跨目录重复/推广集群保护")
expect("PeachJunkFileCandidate: Identifiable, Equatable, Sendable, Codable" in rules, "结果快照需要可持久化候选")
expect("public var accountID: String" in rules and "accountID: directory.accountID" in rules, "候选未保留 115 账号归属")
expect("public struct PeachJunkScanResult" in rules, "缺常规/独立扫描共享结果模型")
expect("import UIKit" not in rules and "Peach115Client" not in rules and "deleteItems" in view, "规则必须纯函数且删除只在页面确认流程")
expect("PeachJunkFileRules.candidates" not in rules.split("public enum PeachJunkFileRules", 1)[0], "规则头部存在异常调用")

expect("PeachJunkFileStore.shared" in view and "PeachJunkFileStore: ObservableObject" in store, "设置页未使用共享结果仓库")
expect("restoreIfNeeded" in view and "restoreIfNeeded" in store, "页面未恢复最近扫描结果")
expect("revision >= self.revision" in store and "requestRevision" in store, "旧扫描可能迟到覆盖新结果")
expect("newResult.startedAt >= latestStartedAt" in store and "latestStartedAt = Date()" in store, "扫描意图未按开始时间隔离")
expect("includedKeys" in scanner and "roots.isEmpty || pathByKey[key] != nil" in scanner, "垃圾结果未剔除不可达旧目录")
expect("PeachJunkFileResultsRepository" in store and "PeachJSON.save" in store, "共享结果未持久化")
expect("accountID: root.accountID" in view and "source: \"单独扫描\"" in view, "独立扫描未保留账号或结果来源")
expect("常规「扫描 / 扫描与入库 / 全量对账」" in view and "单独扫描" in view, "页面未说明常规自动识别与独立扫描并存")
expect("Text(\"已发现扫描结果\")" not in view, "设置列表仍显示假的已发现结果")

expect("onJunkResults: (@Sendable (PeachJunkScanResult) async -> Void)? = nil" in scanner, "扫描器缺垃圾结果回调")
expect("await onJunkResults?(junkResult)" in scanner, "常规 115 扫描未发布垃圾结果")
expect("identifyJunkFiles" in scanner and "PeachJunkFileRules.candidates(in: snapshots)" in scanner, "常规扫描未复用纯规则")
expect("strictMounts=v2-junk-full-entries" in scanner, "旧过滤快照不会自动完整对账")
snapshot_body = scanner.split("private nonisolated static func persistedSnapshotEntries", 1)[1].split("}", 1)[0]
expect("entries.filter" not in snapshot_body and "ext == \"strm\"" not in snapshot_body, "快照仍过滤垃圾线索")
expect("junkScanCompleted: true" in scanner and "junkCandidateCount: junkResult.candidates.count" in scanner, "最终进度未区分 0 候选与未识别")
expect("onJunkResults: junkHandler" in pipeline and "PeachJunkFileStore.shared.replace(with: result)" in pipeline, "管线未把常规扫描结果写入共享仓库")
expect("scanJunkCandidates" in models and "scanJunkCompleted" in models, "任务卡缺垃圾结果状态")
expect("displayCountText" in aligned and "垃圾候选" in aligned, "扫描任务卡未展示垃圾候选数")

# 默认不选择、二次确认与分批上限不可退化。
expect("@State private var selected: Set<String> = []" in view or "@State private var selected = Set<String>()" in view, "候选默认选中")
expect("selected.contains(candidate.id)" in view, "勾选框未绑定显式选择")
expect("private var orderedBatches" not in view and "by: 60" in view, "删除未保持每批最多 60")
for required in ("删除前会再次核对", "移入 115 回收站", "名称或大小已变化", "已不在原目录", "deleteItems(itemIDs:"):
    expect(required in view, f"缺删除保护文案/动作：{required}")
perform_delete = view.split("private func performDelete", 1)[1].split("private func removeDeletedLibraryRecords", 1)[0]
expect("\"\\($0.accountID)|\\($0.parentID)\"" in perform_delete, "删除前未按账号+目录分组复核")
expect("first.accountID" in perform_delete and "batch.first?.accountID" in perform_delete, "多账号候选仍混用单一账号")
expect("copy.accountID = accountID" not in view, "账号缺失时不得猜测并回填当前账号")
expect("results.removeDeleted(candidateIDs: deletedIDs)" in perform_delete, "成功后未同步共享候选")
expect("$0.record.accountID == accountID" in view, "本机媒体记录删除未校验账号")
expect("try await Peach115Client.shared.deleteItems" in view, "删除未走现有 115 客户端")
expect("ignore_warn=1" in (SRC / "Peach115Client.swift").read_text(), "删除请求未沿用显式警告确认参数")
expect("deleteItems" not in scanner and "deleteItems" not in store, "常规扫描/结果仓库不得自动删除")

expect("PeachJunkFileView()" in settings, "设置入口尚未接入")
expect("设置 → 数据" in (MOM / "JUNK_FILES.md").read_text(), "缺用户路径文档")
print(f"PASS junk-file static checks: {checks}")
with tempfile.TemporaryDirectory(prefix="mom-junk-gate-") as directory:
    binary = Path(directory) / "junk_gate"
    subprocess.run([
        "swiftc", "-O", "-o", str(binary),
        str(SRC / "PeachJunkFileRules.swift"),
        str(MOM / "tools" / "junk_file_gate" / "main.swift"),
    ], check=True)
    completed = subprocess.run([str(binary)], check=True, text=True, capture_output=True)
    print(completed.stdout.strip())
print("PASS junk-file complete gate")

