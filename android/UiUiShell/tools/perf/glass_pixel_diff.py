#!/usr/bin/env python3
"""Frozen-frame pixel regression for MOM Android glass surfaces.

Compares a baseline screenshot with a candidate screenshot (PNG) and reports changed pixel
ratio, max channel delta and bounding box. Requires Pillow; exits 2 when no input images are
provided so a missing device capture can never be mistaken for a passing regression.

Usage:
  python3 tools/perf/glass_pixel_diff.py --baseline a.png --candidate b.png \
      --max-ratio 0.005 --max-delta 24
  python3 tools/perf/glass_pixel_diff.py --selftest
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

try:
    from PIL import Image, ImageChops
except Exception as exc:  # pragma: no cover - environment dependent
    Image = None
    ImageChops = None
    _PIL_IMPORT_ERROR = exc
else:
    _PIL_IMPORT_ERROR = None


def compare(path_a: Path, path_b: Path, max_ratio: float, max_delta: int) -> dict:
    if Image is None:
        raise RuntimeError(f"Pillow unavailable: {_PIL_IMPORT_ERROR}")
    a = Image.open(path_a).convert("RGBA")
    b = Image.open(path_b).convert("RGBA")
    if a.size != b.size:
        return {
            "passed": False,
            "reason": "size_mismatch",
            "baselineSize": list(a.size),
            "candidateSize": list(b.size),
        }
    diff = ImageChops.difference(a, b)
    rgb = diff.convert("RGB")
    # Per-pixel max channel delta.
    extrema = rgb.getextrema()
    max_delta_seen = max(hi for _, hi in extrema) if extrema else 0
    changed = sum(1 for px in rgb.getdata() if max(px) > max_delta)
    total = a.size[0] * a.size[1]
    ratio = changed / total if total else 0.0
    bbox = rgb.getbbox() if changed else None
    passed = ratio <= max_ratio and max_delta_seen <= max_delta
    # Note: if individual pixels exceed max_delta, passed requires ratio <= max_ratio and
    # max_delta_seen <= max_delta; a strict max_delta failure is reported explicitly.
    return {
        "passed": passed,
        "size": list(a.size),
        "changedPixels": changed,
        "totalPixels": total,
        "changedRatio": ratio,
        "maxChannelDelta": max_delta_seen,
        "bbox": list(bbox) if bbox else None,
        "limits": {"maxRatio": max_ratio, "maxDelta": max_delta},
    }


def run_selftest() -> int:
    if Image is None:
        print(f"glass_pixel_diff selftest FAIL: Pillow unavailable: {_PIL_IMPORT_ERROR}", file=sys.stderr)
        return 1
    import tempfile

    with tempfile.TemporaryDirectory(prefix="mom-pixel-selftest-") as tmp:
        tmp_path = Path(tmp)
        base = Image.new("RGBA", (32, 32), (20, 30, 40, 255))
        same = base.copy()
        changed = base.copy()
        changed.putpixel((5, 5), (250, 250, 250, 255))
        a = tmp_path / "a.png"
        b = tmp_path / "b.png"
        c = tmp_path / "c.png"
        base.save(a)
        same.save(b)
        changed.save(c)
        identical = compare(a, b, 0.0, 0)
        if not identical["passed"] or identical["changedPixels"] != 0:
            print("glass_pixel_diff selftest FAIL: identical images differ", file=sys.stderr)
            return 1
        diff = compare(a, c, 0.001, 10)
        if diff["passed"] or diff["changedPixels"] != 1 or diff["bbox"] != [5, 5, 6, 6]:
            print("glass_pixel_diff selftest FAIL: changed image not detected", file=sys.stderr)
            return 1
    print("glass_pixel_diff selftest PASS (synthetic 32x32 fixtures)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline")
    parser.add_argument("--candidate")
    parser.add_argument("--max-ratio", type=float, default=0.005)
    parser.add_argument("--max-delta", type=int, default=24)
    parser.add_argument("--json")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        return run_selftest()
    if not args.baseline or not args.candidate:
        print("missing --baseline/--candidate screenshots: frozen-frame comparison not run", file=sys.stderr)
        return 2
    base = Path(args.baseline)
    cand = Path(args.candidate)
    if not base.is_file() or not cand.is_file():
        print("baseline or candidate screenshot not found", file=sys.stderr)
        return 2
    result = compare(base, cand, args.max_ratio, args.max_delta)
    text = json.dumps(result, ensure_ascii=False, indent=2)
    if args.json:
        Path(args.json).write_text(text + "\n", encoding="utf-8")
    print(text)
    return 0 if result.get("passed") else 1


if __name__ == "__main__":
    raise SystemExit(main())
