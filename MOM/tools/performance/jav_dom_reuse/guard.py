#!/usr/bin/env python3
"""JavHTMLParser DOM 复用的轻量发布守卫。

结构门禁负责阻止重新引入整页重复解析；本夹具负责完整输出等价与 oracle 敏感性。
修改解析规则时必须重跑 run.py measure，不得用本快速夹具替代性能 A/B。
"""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("jav_dom_reuse_bench", HERE / "run.py")
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("无法载入 DOM 基准运行器")
BENCH = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BENCH)


def main() -> int:
    candidate = BENCH.MOM / "Sources/MOMJav/JavHTMLParser.swift"
    out = BENCH.OUT
    expected_path = out / "baseline-oracle.json"
    accepted_path = out / "verdict.json"
    if not expected_path.is_file() or not accepted_path.is_file():
        raise RuntimeError("缺少已冻结的 baseline-oracle.json 或 ACCEPT verdict.json")
    accepted = json.loads(accepted_path.read_text(encoding="utf-8"))
    experiment = json.loads((out / "experiment.json").read_text(encoding="utf-8"))
    if accepted.get("verdict") != "ACCEPT":
        raise RuntimeError("DOM 复用性能实验不是 ACCEPT")
    expected = json.loads(expected_path.read_text(encoding="utf-8"))

    BENCH.prepare_dependency()
    binary = BENCH.build_variant("guard", candidate)
    actual = BENCH.run_binary(binary, ["oracle"])
    equivalent = actual == expected

    mutant_text = candidate.read_text(encoding="utf-8")
    anchor = 'for attr in ["property", "name"]'
    if anchor not in mutant_text:
        raise RuntimeError("缺少 property/name 优先级锚点")
    mutant_path = BENCH.WORK / "JavHTMLParser.guard-mutant.swift"
    mutant_path.write_text(mutant_text.replace(anchor, 'for attr in ["name", "property"]', 1), encoding="utf-8")
    mutant_binary = BENCH.build_variant("guard-mutant", mutant_path)
    mutant = BENCH.run_binary(mutant_binary, ["oracle"])
    mutant_rejected = mutant != expected

    result = {
        "status": "PASS" if equivalent and mutant_rejected else "FAIL",
        "candidate_sha256": BENCH.digest(candidate),
        "performance_evidence_bound": experiment["variants"]["candidate"]["parser_sha256"] == BENCH.digest(candidate),
        "fixture_count": len(expected),
        "equivalent_candidate_pass": equivalent,
        "incorrect_mutant_failed": mutant_rejected,
        "scope": "correctness guard and oracle sensitivity; performance ACCEPT is in verdict.json",
        "structural_proxy": {
            "reused_day_document": "metaContent(doc, property:" in mutant_text,
            "reused_ranking_magnet_document": "parseJavRankingMagnetEntries(html, document: doc)" in mutant_text,
            "legacy_whole_page_meta_helper_absent": "metaContent(_ html: String, property: String)" not in mutant_text,
        },
    }
    if not all(result["structural_proxy"].values()) or not result["performance_evidence_bound"]:
        result["status"] = "FAIL"
    BENCH.write_json(out / "guard-result.json", result)
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["status"] == "PASS" else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"JAV_DOM_GUARD_ERROR {error}", file=sys.stderr)
        raise
