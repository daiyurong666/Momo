#!/usr/bin/env python3
"""MOM Android Phase 0 glass performance baseline / budget checker.

Parses `Perf: GLASS ...` lines emitted by UiUiShell.cpp (GlassPerfMonitor::formatSummary
plus the Round 75 `scroll=` and `budget=` fields), writes a machine-readable baseline JSON and
checks the page budget. The tool never invents measurements: without a real render.log and at
least one parsed GLASS line it exits 2 and reports that the baseline is missing.

Usage:
  python3 tools/perf/glass_baseline.py --input /path/to/render.log --json out.json
  python3 tools/perf/glass_baseline.py --selftest
"""
from __future__ import annotations

import argparse
import json
import re
import statistics
import sys
from pathlib import Path

BUDGETS = {
    "maxBackdropCaptureMpx": 8.0,
    "maxBackdropCaptures": 10,
    "maxPoolPeakBytes": 256 * 1024 * 1024,
    "maxGlassLayers": 30,
    "maxLateFrameRatio": 0.01,
}

GLASS_RE = re.compile(r"GLASS\s+(.*)$")

# Fields printed by GlassPerfMonitor::formatSummary.
TOKEN_RES = {
    "samples": re.compile(r"^samples=(\d+)$"),
    "frameAvg": re.compile(r"^frameAvg=([0-9.]+)ms$"),
    "frameP95": re.compile(r"^frameP95=([0-9.]+)ms$"),
    "encodeAvg": re.compile(r"^encodeAvg=([0-9.]+)ms$"),
    "encodeP95": re.compile(r"^encodeP95=([0-9.]+)ms$"),
    "captureAvg": re.compile(r"^captureAvg=([0-9.]+)/([0-9.]+)Mpx$"),
    "captureMax": re.compile(r"^captureMax=(\d+)/([0-9.]+)Mpx$"),
    "late": re.compile(r"^late=(\d+)\(([0-9.]+)%\)$"),
    "poolPeak": re.compile(r"^poolPeak=([0-9.]+)MiB$"),
    "glassAvg": re.compile(r"^glassAvg=([0-9.]+)$"),
    "skipped": re.compile(r"^skipped=(\d+)$"),
    "scroll": re.compile(r"^scroll=([01])$"),
    "budget": re.compile(r"^budget=(PASS|FAIL)$"),
}


def parse_line(line: str) -> dict | None:
    match = GLASS_RE.search(line)
    if not match:
        return None
    tokens = match.group(1).strip().split()
    row: dict = {}
    for token in tokens:
        for key, pattern in TOKEN_RES.items():
            found = pattern.match(token)
            if not found:
                continue
            if key in ("captureAvg",):
                row["avgBackdropCaptures"] = float(found.group(1))
                row["avgBackdropCaptureMpx"] = float(found.group(2))
            elif key == "captureMax":
                row["maxBackdropCaptures"] = int(found.group(1))
                row["maxBackdropCaptureMpx"] = float(found.group(2))
            elif key == "late":
                row["lateFrameCount"] = int(found.group(1))
                row["lateFrameRatio"] = float(found.group(2)) / 100.0
            elif key == "poolPeak":
                row["maxPoolPeakMiB"] = float(found.group(1))
                row["maxPoolPeakInUseBytes"] = int(float(found.group(1)) * 1024 * 1024)
            elif key == "glassAvg":
                row["avgGlassLayers"] = float(found.group(1))
            elif key == "skipped":
                row["totalOffscreenGlassSkipped"] = int(found.group(1))
            else:
                row[key] = found.group(1)
            break
    return row if "frameP95" in row else None


def summarize(rows: list[dict]) -> dict:
    """Use the last diagnostic summary row; keep raw rows for auditability."""
    last = rows[-1]
    return {
        "source": "render.log Perf: GLASS summary",
        "samples": int(last.get("samples", 0)),
        "frameAvgMS": float(last.get("frameAvg", 0.0)),
        "frameP95MS": float(last.get("frameP95", 0.0)),
        "encodeAvgMS": float(last.get("encodeAvg", 0.0)),
        "encodeP95MS": float(last.get("encodeP95", 0.0)),
        "avgBackdropCaptures": float(last.get("avgBackdropCaptures", 0.0)),
        "avgBackdropCaptureMpx": float(last.get("avgBackdropCaptureMpx", 0.0)),
        "maxBackdropCaptures": int(last.get("maxBackdropCaptures", 0)),
        "maxBackdropCaptureMpx": float(last.get("maxBackdropCaptureMpx", 0.0)),
        "lateFrameCount": int(last.get("lateFrameCount", 0)),
        "lateFrameRatio": float(last.get("lateFrameRatio", 0.0)),
        "maxPoolPeakInUseBytes": int(last.get("maxPoolPeakInUseBytes", 0)),
        "avgGlassLayers": float(last.get("avgGlassLayers", 0.0)),
        "totalOffscreenGlassSkipped": int(last.get("totalOffscreenGlassSkipped", 0)),
        "scrollActive": bool(int(last.get("scroll", 0))),
        "reportedBudget": last.get("budget", "UNKNOWN"),
        "rows": len(rows),
    }


def evaluate_budget(summary: dict, budget: dict | None = None) -> list[str]:
    limits = dict(BUDGETS)
    if budget:
        limits.update(budget)
    issues: list[str] = []
    if summary["maxBackdropCaptureMpx"] > limits["maxBackdropCaptureMpx"]:
        issues.append(f"maxBackdropCaptureMpx {summary['maxBackdropCaptureMpx']} > {limits['maxBackdropCaptureMpx']}")
    if summary["maxBackdropCaptures"] > limits["maxBackdropCaptures"]:
        issues.append(f"maxBackdropCaptures {summary['maxBackdropCaptures']} > {limits['maxBackdropCaptures']}")
    if summary["maxPoolPeakInUseBytes"] > limits["maxPoolPeakBytes"]:
        issues.append("poolPeakBytes exceeded")
    if summary["avgGlassLayers"] > limits["maxGlassLayers"]:
        issues.append(f"avgGlassLayers {summary['avgGlassLayers']} > {limits['maxGlassLayers']}")
    if summary["lateFrameRatio"] > limits["maxLateFrameRatio"]:
        issues.append(f"lateFrameRatio {summary['lateFrameRatio']} > {limits['maxLateFrameRatio']}")
    return issues


def ab_compare(baseline: dict, candidate: dict) -> dict:
    """Per plan: >=12 rounds, median + MAD, require 3*MAD and >=5% delta."""
    result = {"rounds": 0, "metrics": {}, "passed": False}
    base_rounds = baseline.get("rounds")
    cand_rounds = candidate.get("rounds")
    if not isinstance(base_rounds, list) or not isinstance(cand_rounds, list):
        result["error"] = "A/B input requires JSON objects with a rounds array"
        return result
    if len(base_rounds) < 12 or len(cand_rounds) < 12:
        result["error"] = "A/B requires at least 12 rounds on both sides"
        result["rounds"] = min(len(base_rounds), len(cand_rounds))
        return result
    result["rounds"] = min(len(base_rounds), len(cand_rounds))
    metrics = ("frameP95MS", "lateFrameRatio", "maxBackdropCaptureMpx", "avgBackdropCaptures")
    any_sig = False
    for metric in metrics:
        bvals = [float(r[metric]) for r in base_rounds if metric in r]
        cvals = [float(r[metric]) for r in cand_rounds if metric in r]
        if len(bvals) < 12 or len(cvals) < 12:
            continue
        bmed = statistics.median(bvals)
        cmed = statistics.median(cvals)
        bmad = statistics.median([abs(x - bmed) for x in bvals])
        cmad = statistics.median([abs(x - cmed) for x in cvals])
        delta = cmed - bmed
        rel = abs(delta) / bmed if bmed else 0.0
        threshold = max(3.0 * max(bmad, cmad), 0.05 * abs(bmed))
        significant = abs(delta) > threshold and rel >= 0.05
        any_sig = any_sig or significant
        result["metrics"][metric] = {
            "baselineMedian": bmed,
            "candidateMedian": cmed,
            "baselineMAD": bmad,
            "candidateMAD": cmad,
            "delta": delta,
            "relative": rel,
            "threshold": threshold,
            "significant": significant,
        }
    result["passed"] = any_sig
    return result


def run_selftest() -> int:
    sample = (
        "I IPR/Perf: GLASS samples=120 frameAvg=7.80ms frameP95=12.40ms "
        "encodeAvg=1.10ms encodeP95=1.90ms captureAvg=2.50/1.10Mpx "
        "captureMax=4/2.20Mpx late=1(0.50%) poolPeak=32.00MiB glassAvg=8.50 skipped=3 "
        "scroll=0 budget=PASS\n"
    )
    rows = [r for r in (parse_line(line) for line in sample.splitlines()) if r]
    if len(rows) != 1:
        print("glass_baseline selftest FAIL: parse", file=sys.stderr)
        return 1
    summary = summarize(rows)
    issues = evaluate_budget(summary)
    if issues:
        print("glass_baseline selftest FAIL: budget", issues, file=sys.stderr)
        return 1
    bad = dict(summary)
    bad["maxBackdropCaptureMpx"] = 99.0
    if not evaluate_budget(bad):
        print("glass_baseline selftest FAIL: over-budget not caught", file=sys.stderr)
        return 1
    base = {"rounds": [{"frameP95MS": 10.0 + i * 0.1, "lateFrameRatio": 0.02, "maxBackdropCaptureMpx": 2.0, "avgBackdropCaptures": 3.0} for i in range(12)]}
    cand = {"rounds": [{"frameP95MS": 8.0 + i * 0.1, "lateFrameRatio": 0.005, "maxBackdropCaptureMpx": 2.0, "avgBackdropCaptures": 3.0} for i in range(12)]}
    ab = ab_compare(base, cand)
    if not ab["passed"]:
        print("glass_baseline selftest FAIL: A/B significance", file=sys.stderr)
        return 1
    print("glass_baseline selftest PASS (synthetic fixture; not a device baseline)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", help="render.log containing Perf: GLASS lines")
    parser.add_argument("--json", help="write baseline JSON path")
    parser.add_argument("--budget-json", help="optional budget override JSON")
    parser.add_argument("--ab-baseline", help="baseline A/B JSON")
    parser.add_argument("--ab-candidate", help="candidate A/B JSON")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        return run_selftest()
    if args.ab_baseline or args.ab_candidate:
        if not (args.ab_baseline and args.ab_candidate):
            print("A/B compare requires both --ab-baseline and --ab-candidate", file=sys.stderr)
            return 2
        baseline = json.loads(Path(args.ab_baseline).read_text(encoding="utf-8"))
        candidate = json.loads(Path(args.ab_candidate).read_text(encoding="utf-8"))
        result = ab_compare(baseline, candidate)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0 if result.get("passed") else 1
    if not args.input:
        print("missing --input render.log: no real device baseline is available", file=sys.stderr)
        return 2
    path = Path(args.input)
    if not path.is_file():
        print(f"render.log not found: {path}", file=sys.stderr)
        return 2
    rows = [r for r in (parse_line(line) for line in path.read_text(encoding="utf-8", errors="replace").splitlines()) if r]
    if not rows:
        print("no Perf: GLASS lines in render.log: baseline missing (no numbers invented)", file=sys.stderr)
        return 2
    summary = summarize(rows)
    budget = json.loads(Path(args.budget_json).read_text(encoding="utf-8")) if args.budget_json else None
    issues = evaluate_budget(summary, budget)
    summary["budgetIssues"] = issues
    summary["budgetPassed"] = not issues
    output = json.dumps(summary, ensure_ascii=False, indent=2)
    if args.json:
        Path(args.json).write_text(output + "\n", encoding="utf-8")
    print(output)
    return 0 if not issues else 1


if __name__ == "__main__":
    raise SystemExit(main())
