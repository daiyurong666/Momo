#!/usr/bin/env python3
"""垃圾文件识别：执行真实 Swift 规则夹具，并检查设置入口与 115 删除副作用合同。"""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RULES = ROOT / "Sources/MOMPeach/PeachJunkFileRules.swift"
VIEW = ROOT / "Sources/MOMPeach/PeachJunkFileView.swift"
SETTINGS = ROOT / "Sources/MOM/Features/Settings/SettingsSection.swift"
CLIENT = ROOT / "Sources/MOMPeach/Peach115Client.swift"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mom-junk-gate-") as directory:
        executable = Path(directory) / "junk-fixtures"
        subprocess.run(
            ["swiftc", str(RULES), str(ROOT / "tools/junk_file_gate/main.swift"), "-o", str(executable)],
            check=True,
        )
        subprocess.run([str(executable)], check=True)

    view = VIEW.read_text(encoding="utf-8")
    settings = SETTINGS.read_text(encoding="utf-8")
    rules = RULES.read_text(encoding="utf-8")
    client = CLIENT.read_text(encoding="utf-8")

    require('title: "垃圾文件识别"' in settings and "PeachJunkFileView()" in settings, "设置页缺少真实垃圾识别导航")
    require('id: "settings-junk-file-review"' in settings, "设置入口 zoom ID 缺失")
    require("PeachJunkFileRules.candidates(in: snapshots)" in view, "扫描结果未接入真实 Swift 规则")
    require("filter { !$0.isDirectory && $0.parentID == directory.id }" in view, "扫描必须只把文件列为候选")
    require("Peach115DirectoryPickerView" in view and "accounts.mounts(for: accountID)" in view, "必须复用现有目录选择器与挂载目录")
    require("@State private var selected = Set<String>()" in view, "候选必须默认不勾选")
    require("showDeleteConfirm = true" in view and 'Button("取消", role: .cancel)' in view, "删除必须二次确认且可取消")
    require("deleteItems(itemIDs: batch.map(\\.fileID), accountID: accountID)" in view, "必须复用现有 115 删除客户端")

    perform_delete = view.split("private func performDelete(", 1)[1].split("private func removeDeletedLibraryRecords", 1)[0]
    require(perform_delete.index("listDirectory(") < perform_delete.index("deleteItems("), "删除前必须重新核对远端文件")
    require("entry.name == item.name, entry.bytes == item.bytes" in perform_delete, "删除前必须核对文件名与大小")
    require("未执行任何删除" in perform_delete, "过期候选必须整批阻止首次删除")
    require("PeachError(message: error)" not in view, "不得构造不存在的 PeachError Error 初始化器")
    require("catch let validationError" in view and "error = validationError.localizedDescription" in view, "捕获错误不得与 @Published error 同名遮蔽")
    require("stride(from: 0, to: items.count, by: 60)" in perform_delete, "删除必须按父目录且每批最多 60 个")
    require("deletedIDs.count" in perform_delete and "其余文件未完成" in perform_delete, "部分成功必须披露真实数量并保留失败恢复路径")
    scan_body = view.split("private func performScan(", 1)[1].split("private func normalizedRootPath", 1)[0]
    require("deleteItems(" not in scan_body, "扫描阶段不得调用删除")
    require("scanTask?.cancel()" in view and "self.generation == generation" in view, "扫描必须支持取消与过期结果归属")
    require("public static let reviewThreshold = 40" in rules and "public static let highConfidenceThreshold = 60" in rules, "评分阈值合同缺失")
    require("result.score = min(result.score, highConfidenceThreshold - 1)" in rules, "弱证据必须封顶复核档")
    require("public func deleteItems(itemIDs: [String], accountID: String = \"\")" in client, "现有 115 删除入口缺失")
    require("webapi.115.com/rb/delete" in client, "115 删除端点缺失")
    require((ROOT / "JUNK_FILES.md").is_file(), "缺少垃圾识别规则、验证和真机边界文档")
    print("PASS junk-file integration contracts: entry/scan/selection/revalidation/delete/cancel/docs")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
