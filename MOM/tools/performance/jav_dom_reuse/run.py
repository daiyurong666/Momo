#!/usr/bin/env python3
"""同源编译并验证 JavHTMLParser 的 DOM 复用优化。

用法：
  python3 run.py characterize --baseline /path/to/baseline/JavHTMLParser.swift
  python3 run.py measure --baseline /path/to/baseline/JavHTMLParser.swift --candidate ../../Sources/MOMJav/JavHTMLParser.swift

所有产物写入 MOM/gates/performance/jav-dom-reuse/；编译目录位于 /tmp。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

MOM = Path(__file__).resolve().parents[3]
OUT = MOM / "gates" / "performance" / "jav-dom-reuse"
WORK = Path("/tmp/mom-jav-dom-reuse")
SWIFTC = Path.home() / ".local" / "bin" / "swiftc"
BOOTSTRAP_SEED = 20270102
PAIRS = 12
ITERATIONS = 8
THRESHOLD = 0.30
BOOTSTRAP_SAMPLES = 20_000
FIXED_ITERATIONS = 8
WORKLOADS = ("javday", "javranking")
SOURCE_FILES = (
    "Sources/MOMJav/JavModels.swift",
    "Sources/MOMJav/JavRankingModels.swift",
    "Sources/MOMJav/JavStreamFilter.swift",
    "Sources/MOMJav/JavRankingStills.swift",
    "Sources/MOMJav/JavRankingReviews.swift",
    "Sources/MOMJav/JavRankingParser.swift",
)


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def tree_digest(paths: list[Path]) -> str:
    h = hashlib.sha256()
    for path in sorted(paths):
        h.update(str(path.relative_to(MOM)).encode())
        h.update(bytes.fromhex(digest(path)))
    return h.hexdigest()


def execute(command: list[str], *, timeout: int = 300, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    result = subprocess.run(command, text=True, capture_output=True, timeout=timeout, env=env)
    if result.returncode != 0:
        raise RuntimeError(f"command failed ({result.returncode}): {' '.join(command)}\nstdout={result.stdout}\nstderr={result.stderr}")
    return result


def prepare_dependency() -> None:
    WORK.mkdir(parents=True, exist_ok=True)
    module = WORK / "SwiftSoup.swiftmodule"
    library = WORK / "libSwiftSoup.so"
    dependency_files = sorted((MOM / "Vendor/SwiftSoup/Sources").glob("*.swift"))
    fingerprint = tree_digest(dependency_files)
    stamp = WORK / "dependency.sha256"
    if module.exists() and library.exists() and stamp.exists() and stamp.read_text().strip() == fingerprint:
        return
    execute([
        str(SWIFTC), "-swift-version", "5", "-O", "-emit-module", "-emit-library",
        "-module-name", "SwiftSoup", *map(str, dependency_files),
        "-emit-module-path", str(module), "-o", str(library),
    ])
    stamp.write_text(fingerprint + "\n")


def build_variant(name: str, parser: Path) -> Path:
    binary = WORK / name
    sources = [MOM / relative for relative in SOURCE_FILES]
    execute([
        str(SWIFTC), "-swift-version", "5", "-O", "-parse-as-library",
        "-I", str(WORK), "-L", str(WORK), "-lSwiftSoup",
        *map(str, sources), str(parser), str(MOM / "tools/performance/jav_dom_reuse/main.swift"),
        "-o", str(binary),
    ])
    return binary


def run_binary(binary: Path, arguments: list[str], *, timeout: int = 120) -> dict:
    env = os.environ.copy()
    env["LD_LIBRARY_PATH"] = str(WORK)
    # 正式比较不继承性能诊断开关。
    for key in list(env):
        if key in {"SWIFT_DEBUG_RUNTIME", "MallocStackLogging", "MallocStackLoggingNoCompact"}:
            env.pop(key, None)
    result = execute([str(binary), *arguments], timeout=timeout, env=env)
    lines = [line for line in result.stdout.splitlines() if line.strip()]
    if not lines:
        raise RuntimeError(f"empty output from {binary}")
    return json.loads(lines[-1])


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n")


def characterize(baseline: Path) -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    prepare_dependency()
    binary = build_variant("baseline", baseline)
    oracle = run_binary(binary, ["oracle"])
    write_json(OUT / "baseline-oracle.json", oracle)
    variants = {
        "baseline": {
            "parser": str(baseline),
            "parser_sha256": digest(baseline),
            "source_files_sha256": tree_digest([MOM / relative for relative in SOURCE_FILES]),
            "swift_soup_sha256": tree_digest(sorted((MOM / "Vendor/SwiftSoup/Sources").glob("*.swift"))),
            "swiftc": execute([str(SWIFTC), "--version"]).stdout.strip(),
            "platform": platform.platform(),
            "machine": platform.machine(),
        },
        "oracle": {"fixture_count": len(oracle), "status": "PASS"},
    }
    write_json(OUT / "baseline-characterization.json", variants)
    print(json.dumps({"characterization": "PASS", "fixtures": len(oracle), "baseline_sha256": digest(baseline)}, ensure_ascii=False))
    return 0


def median(values: list[float]) -> float:
    return float(statistics.median(values))


def bootstrap_reduction(old: list[float], new: list[float]) -> dict:
    rng = random.Random(BOOTSTRAP_SEED)
    old_median = median(old)
    new_median = median(new)
    point = (old_median - new_median) / old_median
    reductions = []
    for _ in range(BOOTSTRAP_SAMPLES):
        old_sample = [old[rng.randrange(len(old))] for _ in old]
        new_sample = [new[rng.randrange(len(new))] for _ in new]
        resampled_old = median(old_sample)
        if resampled_old <= 0:
            raise RuntimeError("non-positive bootstrap baseline")
        reductions.append((resampled_old - median(new_sample)) / resampled_old)
    reductions.sort()

    def quantile(p: float) -> float:
        position = (len(reductions) - 1) * p
        lower = math.floor(position)
        upper = math.ceil(position)
        if lower == upper:
            return reductions[lower]
        fraction = position - lower
        return reductions[lower] * (1 - fraction) + reductions[upper] * fraction

    return {
        "method": "independent nonparametric bootstrap of median relative reduction",
        "confidence": 0.95,
        "samples": BOOTSTRAP_SAMPLES,
        "seed": BOOTSTRAP_SEED,
        "point": point,
        "lower": quantile(0.025),
        "upper": quantile(0.975),
        "threshold_exclusive": THRESHOLD,
        "accepted": quantile(0.025) > THRESHOLD,
    }


def measure(baseline: Path, candidate: Path) -> int:
    if digest(baseline) == digest(candidate):
        raise RuntimeError("candidate is byte-identical to baseline; no comparison axis")
    OUT.mkdir(parents=True, exist_ok=True)
    prepare_dependency()
    baseline_binary = build_variant("baseline", baseline)
    candidate_binary = build_variant("candidate", candidate)

    # 同一 oracle：基线通过、等价候选通过、错误 mutant 必须失败。
    baseline_oracle = run_binary(baseline_binary, ["oracle"])
    candidate_oracle = run_binary(candidate_binary, ["oracle"])
    equivalent_pass = baseline_oracle == candidate_oracle
    mutant_text = candidate.read_text()
    original = 'for attr in ["property", "name"]'
    if original not in mutant_text:
        raise RuntimeError("cannot derive representative mutant: property/name priority anchor missing")
    mutant_text = mutant_text.replace(original, 'for attr in ["name", "property"]', 1)
    mutant_parser = WORK / "JavHTMLParser.mutant.swift"
    mutant_parser.write_text(mutant_text)
    mutant_binary = build_variant("mutant", mutant_parser)
    mutant_oracle = run_binary(mutant_binary, ["oracle"])
    mutant_failed = mutant_oracle != baseline_oracle
    write_json(OUT / "baseline-oracle.json", baseline_oracle)
    write_json(OUT / "candidate-oracle.json", candidate_oracle)
    write_json(OUT / "mutant-oracle.json", mutant_oracle)
    if not equivalent_pass or not mutant_failed:
        verdict = {
            "verdict": "REJECT",
            "equivalent_candidate_pass": equivalent_pass,
            "incorrect_mutant_failed": mutant_failed,
        }
        write_json(OUT / "verdict.json", verdict)
        print(json.dumps(verdict, ensure_ascii=False))
        return 1

    # 先预热；随后每个样本均为独立进程，顺序 AB/BA 交错。
    for kind in WORKLOADS:
        run_binary(baseline_binary, ["bench", "--kind", kind, "--iterations", str(ITERATIONS)])
        run_binary(candidate_binary, ["bench", "--kind", kind, "--iterations", str(ITERATIONS)])

    raw: dict[str, list[dict]] = {kind: [] for kind in WORKLOADS}
    checksums: dict[str, dict[str, set[int]]] = {kind: {"baseline": set(), "candidate": set()} for kind in WORKLOADS}
    for pair in range(PAIRS):
        order = (("baseline", baseline_binary), ("candidate", candidate_binary))
        if pair % 2:
            order = tuple(reversed(order))
        for kind in WORKLOADS:
            for side, binary in order:
                value = run_binary(binary, ["bench", "--kind", kind, "--iterations", str(ITERATIONS)])
                elapsed = float(value["elapsed_ms"])
                checksum = int(value["checksum"])
                if not math.isfinite(elapsed) or elapsed <= 0:
                    raise RuntimeError(f"invalid sample: {kind}/{side} {value}")
                checksums[kind][side].add(checksum)
                raw[kind].append({
                    "pair": pair,
                    "side": side,
                    "order": len(raw[kind]),
                    "elapsed_ms": elapsed,
                    "checksum": checksum,
                    "html_utf8_bytes": int(value["html_utf8_bytes"]),
                    "iterations": int(value["iterations"]),
                })

    summary: dict[str, dict] = {}
    all_accepted = True
    for kind in WORKLOADS:
        if len(checksums[kind]["baseline"]) != 1 or checksums[kind]["baseline"] != checksums[kind]["candidate"]:
            raise RuntimeError(f"bench checksum mismatch: {kind} {checksums[kind]}")
        old = [row["elapsed_ms"] for row in raw[kind] if row["side"] == "baseline"]
        new = [row["elapsed_ms"] for row in raw[kind] if row["side"] == "candidate"]
        result = bootstrap_reduction(old, new)
        first_half_old = median(old[:len(old)//2])
        second_half_old = median(old[len(old)//2:])
        result.update({
            "baseline_samples_ms": old,
            "candidate_samples_ms": new,
            "baseline_median_ms": median(old),
            "candidate_median_ms": median(new),
            "baseline_min_max_ms": [min(old), max(old)],
            "candidate_min_max_ms": [min(new), max(new)],
            "baseline_first_half_median_ms": first_half_old,
            "baseline_second_half_median_ms": second_half_old,
            "drift_ratio_second_over_first": second_half_old / first_half_old,
        })
        summary[kind] = result
        all_accepted = all_accepted and result["accepted"]

    variants = {
        "baseline": {"parser_sha256": digest(baseline), "comparison_axis": "repeated full DOM parsing"},
        "candidate": {"parser_sha256": digest(candidate), "comparison_axis": "reuse existing parsed DOM"},
        "mutant": {"derivation": "reverse meta attribute priority property/name -> name/property", "parser_sha256": digest(mutant_parser)},
    }
    controlled = {
        "swiftc": execute([str(SWIFTC), "--version"]).stdout.strip(),
        "platform": platform.platform(),
        "machine": platform.machine(),
        "logical_cpu_count": os.cpu_count(),
        "source_files_sha256": tree_digest([MOM / relative for relative in SOURCE_FILES]),
        "swift_soup_sha256": tree_digest(sorted((MOM / "Vendor/SwiftSoup/Sources").glob("*.swift"))),
        "main_swift_sha256": digest(MOM / "tools/performance/jav_dom_reuse/main.swift"),
        "optimization_flags": ["-O", "-swift-version", "5", "-parse-as-library"],
        "workload": "deterministic synthetic JavDay/JavRanking detail HTML with 700 noise blocks",
        "iterations_per_process": ITERATIONS,
        "pairs_per_workload": PAIRS,
        "order": "AB on even pairs, BA on odd pairs; independent process per sample",
        "warmup": "one unrecorded process per side and workload",
        "timing_boundary": "Date before and after parser loop; fixture construction and JSON output excluded",
        "diagnostics": "off; no profiler attached",
        "target": "95% bootstrap CI lower bound of median wall-time reduction > 30% for each workload",
        "correctness_oracle": "exact sorted-key JSON equality of complete JavItem across 8 edge/fixture cases",
        "invalid_policy": "crash, timeout, nonfinite/nonpositive elapsed, checksum mismatch abort comparison",
    }
    write_json(OUT / "raw-samples.json", raw)
    write_json(OUT / "experiment.json", {"variants": variants, "controlled_context": controlled})
    verdict = {
        "verdict": "ACCEPT" if all_accepted else "REJECT",
        "scope": "Linux Swift 6.4.2 host parser microbenchmark only; not an iPhone UI/network claim",
        "oracle": {"baseline_pass": True, "equivalent_candidate_pass": equivalent_pass, "incorrect_mutant_failed": mutant_failed},
        "workloads": summary,
    }
    write_json(OUT / "verdict.json", verdict)
    print(json.dumps(verdict, ensure_ascii=False, indent=2))
    return 0 if all_accepted else 1


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("phase", choices=("characterize", "measure"))
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path)
    args = parser.parse_args()
    baseline = args.baseline.resolve()
    if not baseline.is_file():
        parser.error("baseline source does not exist")
    if args.phase == "characterize":
        return characterize(baseline)
    if not args.candidate:
        parser.error("measure requires --candidate")
    return measure(baseline, args.candidate.resolve())


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"PERF_BENCH_ERROR {error}", file=sys.stderr)
        raise
