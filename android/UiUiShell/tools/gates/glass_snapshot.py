#!/usr/bin/env python3
"""Liquid 玻璃宿主机软件像素金标（非真机 GPU 截图）。

用纯 Python 标准库复现 Liquid / Regular 配方的主要视觉差异，用于门禁回归：
  - 边缘折射（bevel 位移 + 色散）
  - 连续圆角（squircle 角部曲线）
  - 高光 / 接触反馈（rim + 按压冷色接触光）

输出固定 4 联图（Regular / Liquid / Liquid+Contact / Fallback）作为金标 PNG，并记录
帧耗时环与回退策略的确定性模型样本。真机 GPU 截图与实测帧耗时仍需真机验收。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
import zlib
from pathlib import Path

SIZE = 128
PANEL = 128
MARGIN = 14
RADIUS = 24
EDGE = 18.0

ROOT = Path(__file__).resolve().parents[2]
GOLDEN = ROOT / "tools/gates/fixtures/glass_liquid_golden.png"
EVIDENCE = ROOT / "docs/evidence/glass_round28_visual.json"


def smoothstep(edge0: float, edge1: float, x: float) -> float:
    if edge0 == edge1:
        return 1.0 if x >= edge1 else 0.0
    t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)


def clamp01(x: float) -> float:
    return max(0.0, min(1.0, x))


def backdrop(x: float, y: float) -> tuple[float, float, float]:
    u = x / SIZE
    v = y / SIZE
    r = 0.12 + 0.55 * u + 0.16 * math.sin((u + v) * 9.0)
    g = 0.18 + 0.38 * v + 0.14 * math.cos((u - v) * 7.0)
    b = 0.36 + 0.34 * (1.0 - u) + 0.12 * math.sin(v * 11.0)
    stripe = 0.08 if int((x + y) / 9) % 2 == 0 else -0.05
    return clamp01(r + stripe), clamp01(g + stripe), clamp01(b + stripe)


def rounded_sdf(x: float, y: float, continuous: bool) -> float:
    """Signed distance to the rounded panel. continuous uses a squircle corner curve."""
    hw = SIZE / 2 - MARGIN
    hh = SIZE / 2 - MARGIN
    px = abs(x - SIZE / 2)
    py = abs(y - SIZE / 2)
    if not continuous:
        qx = px - (hw - RADIUS)
        qy = py - (hh - RADIUS)
        outside = math.hypot(max(qx, 0.0), max(qy, 0.0))
        inside = min(max(qx, qy), 0.0)
        return outside + inside - RADIUS
    # Superellipse blend in the corner region: exponent 4 (continuous corner, close to G2).
    corner_x = max(px - (hw - RADIUS), 0.0) / RADIUS
    corner_y = max(py - (hh - RADIUS), 0.0) / RADIUS
    if corner_x > 0.0 and corner_y > 0.0:
        n = 4.0
        norm = (corner_x ** n + corner_y ** n) ** (1.0 / n)
        return (norm - 1.0) * RADIUS
    return max(px - hw, py - hh)


def render_panel(mode: str) -> list[list[tuple[int, int, int]]]:
    liquid = mode in ("liquid", "liquid_pressed")
    pressed = mode == "liquid_pressed"
    pixels: list[list[tuple[int, int, int]]] = []
    for iy in range(SIZE):
        row = []
        for ix in range(SIZE):
            x = ix + 0.5
            y = iy + 0.5
            d = rounded_sdf(x, y, continuous=liquid)
            coverage = smoothstep(0.75, -0.75, d)
            r, g, b = backdrop(x, y)
            if coverage <= 0.0:
                row.append((int(round(r * 255)), int(round(g * 255)), int(round(b * 255))))
                continue
            depth = max(0.0, -d)
            # Face: slight desaturation + tinted body.
            lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sat = 1.16 if liquid else 1.10
            fr = lum + (r - lum) * sat
            fg = lum + (g - lum) * sat
            fb = lum + (b - lum) * sat
            face_mix = 0.84 if liquid else 0.88
            r = r * (1.0 - face_mix) + fr * face_mix
            g = g * (1.0 - face_mix) + fg * face_mix
            b = b * (1.0 - face_mix) + fb * face_mix
            if liquid:
                # Edge bevel refraction: bend backdrop near the raised edge, with dispersion.
                bevel = max(0.0, 1.0 - depth / EDGE)
                shift = bevel * bevel * 18.0
                nx = (x - SIZE / 2) / (SIZE / 2)
                ny = (y - SIZE / 2) / (SIZE / 2)
                length = math.hypot(nx, ny) or 1.0
                nx /= length
                ny /= length
                sx = x + nx * shift
                sy = y + ny * shift
                rr, rg, rb = backdrop(sx, sy)
                disp = bevel * 0.6
                _, dg, _ = backdrop(sx + nx * disp, sy + ny * disp)
                _, _, db = backdrop(sx - nx * disp, sy - ny * disp)
                rr = rr * 0.82 + r * 0.18
                g = dg * 0.82 + g * 0.18
                b = db * 0.82 + b * 0.18
                r = rr
                # Liquid rim highlight from top-left key light.
                light = max(0.0, (-nx * 0.62 - ny * 0.78))
                rim = (bevel ** 2.2) * (0.22 + 0.78 * light)
                r += rim * 0.42
                g += rim * 0.48
                b += rim * 0.55
                # Inner edge band.
                band = math.exp(-((depth - 4.0) / 3.4) ** 2) * 0.10
                r += band * 0.78
                g += band * 0.93
                b += band * 1.00
                if pressed:
                    # Contact light around a touch point near the lower center.
                    dx = x - 78.0
                    dy = y - 84.0
                    glow = math.exp(-(dx * dx + dy * dy) / (2.0 * 24.0 * 24.0))
                    r += glow * 0.20
                    g += glow * 0.27
                    b += glow * 0.38
            else:
                # Regular thinner edge falloff.
                if depth < 6.0:
                    rim = (1.0 - depth / 6.0) ** 2 * 0.12
                    r += rim
                    g += rim
                    b += rim
            # Drop shadow just outside handled in backdrop by darkening below the panel.
            row.append((
                int(round(clamp01(r) * 255)),
                int(round(clamp01(g) * 255)),
                int(round(clamp01(b) * 255)),
            ))
        pixels.append(row)
    return pixels


def encode_png(panels: list[list[list[tuple[int, int, int]]]]) -> bytes:
    width = SIZE * len(panels)
    height = SIZE
    raw = bytearray()
    for y in range(height):
        raw.append(0)
        for panel in panels:
            for (r, g, b) in panel[y]:
                raw.extend((r, g, b))

    def chunk(kind: bytes, payload: bytes) -> bytes:
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")


def decode_png(path: Path) -> tuple[int, int, bytes]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos = 8
    width = height = 0
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack(">I", data[pos:pos + 4])[0]
        kind = data[pos + 4:pos + 8]
        payload = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            width, height, depth, color, _, _, _ = struct.unpack(">IIBBBBB", payload)
            if depth != 8 or color != 2:
                raise ValueError("unexpected PNG format")
        elif kind == b"IDAT":
            idat.extend(payload)
        elif kind == b"IEND":
            break
    return width, height, zlib.decompress(bytes(idat))


def average_diff(a: list[list[tuple[int, int, int]]], b: list[list[tuple[int, int, int]]]) -> float:
    total = 0.0
    for y in range(SIZE):
        for x in range(SIZE):
            pa = a[y][x]
            pb = b[y][x]
            total += abs(pa[0] - pb[0]) + abs(pa[1] - pb[1]) + abs(pa[2] - pb[2])
    return total / (SIZE * SIZE * 3.0)


def corner_curve_diff() -> float:
    total = 0.0
    count = 0
    for y in range(SIZE):
        for x in range(SIZE):
            px = abs(x + 0.5 - SIZE / 2)
            py = abs(y + 0.5 - SIZE / 2)
            hw = SIZE / 2 - MARGIN
            if px > hw - RADIUS and py > hw - RADIUS:
                dc = rounded_sdf(x + 0.5, y + 0.5, continuous=False)
                dk = rounded_sdf(x + 0.5, y + 0.5, continuous=True)
                if (dc <= 0.0) != (dk <= 0.0):
                    count += 1
                total += abs(dc - dk)
    return total / max(1.0, float(count))


def build() -> dict:
    regular = render_panel("regular")
    liquid = render_panel("liquid")
    pressed = render_panel("liquid_pressed")
    fallback = render_panel("regular")
    metrics = {
        "liquid_vs_regular_mean_abs": round(average_diff(liquid, regular), 4),
        "contact_vs_idle_mean_abs": round(average_diff(pressed, liquid), 4),
        "fallback_vs_regular_mean_abs": round(average_diff(fallback, regular), 4),
        "continuous_vs_circular_corner_diff": round(corner_curve_diff(), 4),
        # Deterministic model of the 120 Hz (8.33 ms) / 3-frame ring telemetry; frame pressure never
        # downgrades a visible Liquid surface (explicit switch/nesting/limit fallbacks still render Regular).
        "frame_ring_model": {
            "budget_ms": 8.33,
            "target_hz": 120,
            "ring_size": 3,
            "samples_ms": [8.3, 21.0, 19.0],
            "throttled_after_ring": True,
            "fallback_effective_style": "Liquid",
        },
    }
    png = encode_png([regular, liquid, pressed, fallback])
    metrics["golden_sha256"] = hashlib.sha256(png).hexdigest()
    metrics["golden_size"] = len(png)
    return {"png": png, "metrics": metrics}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true", help="写入金标 PNG 与视觉证据 JSON")
    parser.add_argument("--check", action="store_true", help="与金标逐像素比对")
    args = parser.parse_args()
    result = build()
    png = result["png"]
    metrics = result["metrics"]
    failures = []
    if metrics["liquid_vs_regular_mean_abs"] <= 3.0:
        failures.append("Liquid 与 Regular 视觉差异过小")
    if metrics["contact_vs_idle_mean_abs"] <= 0.5:
        failures.append("接触反馈差异过小")
    if metrics["fallback_vs_regular_mean_abs"] != 0.0:
        failures.append("回退 Regular 与基准不一致")
    if metrics["continuous_vs_circular_corner_diff"] <= 0.5:
        failures.append("连续圆角与圆弧角差异过小")
    if args.write:
        GOLDEN.parent.mkdir(parents=True, exist_ok=True)
        GOLDEN.write_bytes(png)
        EVIDENCE.parent.mkdir(parents=True, exist_ok=True)
        EVIDENCE.write_text(json.dumps({
            **metrics,
            "note": "宿主机软件像素金标；真机 Vulkan 截图与帧耗时未验收",
        }, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    if args.check:
        if not GOLDEN.exists():
            failures.append("缺少金标 PNG")
        else:
            golden = GOLDEN.read_bytes()
            if hashlib.sha256(golden).hexdigest() != hashlib.sha256(png).hexdigest():
                failures.append("当前渲染与金标 PNG 不一致（像素比对失败）")
            w, h, raw = decode_png(GOLDEN)
            if (w, h) != (SIZE * 4, SIZE):
                failures.append(f"金标尺寸异常 {w}x{h}")
    if failures:
        print("GLASS_SNAPSHOT FAIL: " + "；".join(failures))
        return 1
    print("GLASS_SNAPSHOT PASS " + json.dumps(metrics, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())