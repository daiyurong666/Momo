#!/usr/bin/env python3
"""MOM 全项目性能调查清单生成器。

该工具遍历全部第一方源码、vendored 源码和性能/构建工具，记录可复算的静态调查线索。
命中不是缺陷或收益；只有另外完成 correctness oracle 与同合同 A/B 的候选项才能标为修复。
"""
from __future__ import annotations

from collections import Counter, defaultdict
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "gates/performance/project-audit.json"
CODE_SUFFIXES = {".swift", ".m", ".mm", ".h", ".c", ".cc", ".cpp", ".py", ".sh"}
PATTERNS = {
    "swiftsoup_parse": re.compile(r"SwiftSoup\.parse\("),
    "regex_construction": re.compile(r"NSRegularExpression\(|NSRegularExpression\.escapedPattern|try! NSRegularExpression"),
    "date_formatter_creation": re.compile(r"(?:DateFormatter|ISO8601DateFormatter)\(\)"),
    "synchronous_file_io": re.compile(r"Data\(contentsOf:|String\(contentsOf|contentsOfDirectory|FileManager\.default\.(?:copyItem|moveItem|removeItem)"),
    "timers_and_polling": re.compile(r"Timer\.scheduledTimer|DispatchSource\.makeTimerSource|Task\.sleep\("),
    "collection_transforms": re.compile(r"\.(?:sorted|filter|map|flatMap|compactMap|reduce)\s*[({]"),
    "swiftui_containers": re.compile(r"\b(?:List|LazyVStack|LazyHStack|ForEach|ScrollView)\s*[({]"),
    "main_actor_work": re.compile(r"@MainActor|MainActor\.run|DispatchQueue\.main\.(?:async|sync)"),
}


def files_under(path: Path):
    if not path.is_dir():
        return []
    return sorted(p for p in path.rglob("*") if p.is_file() and p.suffix in CODE_SUFFIXES and "__pycache__" not in p.parts)


def module_for(path: Path) -> str:
    try:
        relative = path.relative_to(ROOT / "Sources")
        return relative.parts[0]
    except ValueError:
        return path.relative_to(ROOT).parts[0]


def main() -> int:
    files = files_under(ROOT / "Sources") + files_under(ROOT / "tools")
    for extra in [ROOT / "Package.swift", ROOT / "build_unsigned_ipa.sh"]:
        if extra.is_file() and extra not in files:
            files.append(extra)
    files = sorted(set(files))
    modules = defaultdict(lambda: {"files": 0, "lines": 0})
    hits = defaultdict(list)
    totals = Counter()
    source_hashes = hashlib.sha256()
    for path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        line_count = len(text.splitlines())
        rel = path.relative_to(ROOT).as_posix()
        module = module_for(path)
        modules[module]["files"] += 1
        modules[module]["lines"] += line_count
        source_hashes.update(rel.encode())
        source_hashes.update(b"\0")
        source_hashes.update(hashlib.sha256(text.encode()).digest())
        for name, pattern in PATTERNS.items():
            count = len(pattern.findall(text))
            if count:
                totals[name] += count
                hits[name].append({"path": rel, "count": count})
    result = {
        "schema": 1,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "scope": {
            "root": ROOT.name,
            "files": len(files),
            "lines": sum(m["lines"] for m in modules.values()),
            "source_inventory_sha256": source_hashes.hexdigest(),
            "includes": ["Sources", "tools", "Package.swift", "build_unsigned_ipa.sh"],
            "excludes": ["build artifacts", "IPA", "ZIP", "__pycache__"],
            "coverage_claim": "all matching files scanned; selected real entry points reviewed manually; static hits are not defects",
        },
        "modules": dict(sorted(modules.items())),
        "pattern_totals": dict(sorted(totals.items())),
        "pattern_files": {name: sorted(rows, key=lambda row: (-row["count"], row["path"])) for name, rows in sorted(hits.items())},
        "candidate_dispositions": [
            {
                "id": "PERF-001",
                "entry": "Sources/MOMJav/JavHTMLParser.swift",
                "mechanism": "JavDay/JavRanking 详情的 title/meta/magnet 重复构建整页 SwiftSoup DOM",
                "status": "ACCEPT_LIMITED_MICROBENCHMARK",
                "evidence": "gates/performance/jav-dom-reuse/verdict.json",
                "guard": "B915 + tools/performance/jav_dom_reuse/guard.py",
            },
            {
                "id": "AUDIT-UI-NETWORK",
                "entry": "SwiftUI lists, dynamic backgrounds, playback, upload and network paths",
                "status": "EVIDENCE_REQUIRED_NO_BLIND_REWRITE",
                "reason": "Linux 主机无法建立 iPhone 帧时间、内存、真实 115 吞吐或源站网络的可比 A/B；静态命中不换算收益",
            },
            {
                "id": "AUDIT-ONE-SHOT-HELPERS",
                "entry": "DateFormatter, regex and synchronous file I/O call sites",
                "status": "REVIEW_REQUIRED_BEFORE_CHANGE",
                "reason": "部分调用位于登录、导入导出或失败恢复等一次性路径；需要调用频率、所有权、线程和等价输出证据",
            },
        ],
        "limitations": [
            "静态扫描不能保证发现所有性能问题，也不证明未命中代码已经达到最优。",
            "当前 ACCEPT 只覆盖固定合成 HTML 的 Linux/Swift 解析计时区间。",
            "真实源站 HTML、iPhone CPU/内存、页面打开耗时、UI 帧时间和真实上传吞吐未测量。",
        ],
    }
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"output": str(OUT), "files": len(files), "lines": result["scope"]["lines"], "patterns": result["pattern_totals"]}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
