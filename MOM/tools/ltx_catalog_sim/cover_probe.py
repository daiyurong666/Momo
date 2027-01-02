#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""使用真实内置目录随机抽取 50 条资源，验证：
1) 详情/分类字段可从内置目录直接读取（不触发过门）；
2) 封面 URL 真实网络加载成功且可被解码为图片；
3) 区分“站点源数据缺失（empty_url）”与“封面网络加载失败”，记录直链覆盖缺口（公开 SSR 不提供直链时不编造）。
"""
from __future__ import annotations

import concurrent.futures
import io
import json
import os
import random
import time
from pathlib import Path

import requests
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "Resources" / "LTXCatalog.json"
REPORT = Path(__file__).resolve().parent / "cover_probe_report.json"
PROXY = os.environ.get("LTX_PROXY", "http://127.0.0.1:17890")
UA = (
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
)


def load_items():
    data = json.loads(CATALOG.read_text(encoding="utf-8"))
    return data, data.get("items", [])


def fetch_cover(item, use_proxy=True):
    url = item.get("cover") or item.get("shot") or ""
    if not url:
        return {"code": item.get("code"), "ok": False, "reason": "empty_url", "sourceGap": True}
    sess = requests.Session()
    sess.headers.update({"User-Agent": UA, "Referer": "https://ltxlib.dpdns.org/"})
    if use_proxy:
        sess.proxies = {"http": PROXY, "https": PROXY}
    t0 = time.time()
    last_status = 0
    last_reason = ""
    for attempt in range(4):
        try:
            r = sess.get(url, timeout=25)
            elapsed = int((time.time() - t0) * 1000)
            last_status = r.status_code
            if r.status_code in (403, 429, 500, 502, 503, 504) and attempt < 3:
                time.sleep(1.2 + attempt * 1.3)
                continue
            if r.status_code != 200:
                return {"code": item.get("code"), "url": url, "ok": False, "status": r.status_code, "ms": elapsed, "sourceGap": False}
            img = Image.open(io.BytesIO(r.content))
            img.load()
            return {
                "code": item.get("code"),
                "url": url,
                "ok": True,
                "status": 200,
                "bytes": len(r.content),
                "width": img.width,
                "height": img.height,
                "format": img.format,
                "ms": elapsed,
            }
        except Exception as exc:  # noqa: BLE001
            last_reason = str(exc)[:120]
            if attempt < 3:
                time.sleep(1.0 + attempt * 1.0)
    return {"code": item.get("code"), "url": url, "ok": False, "status": last_status, "reason": last_reason,
            "ms": int((time.time() - t0) * 1000), "sourceGap": False}


def catalog_coverage(items):
    total = len(items)
    return {
        "total": total,
        "rawTitle": sum(1 for x in items if (x.get("title") or "").strip()),
        "effectiveTitle": sum(1 for x in items if (x.get("title") or x.get("title_zh") or "").strip()),
        "rawCover": sum(1 for x in items if (x.get("cover") or "").strip()),
        "effectiveCover": sum(1 for x in items if (x.get("cover") or x.get("shot") or "").strip()),
        "actors": sum(1 for x in items if x.get("actors")),
        "genres": sum(1 for x in items if x.get("genres")),
        "playableLink": sum(1 for x in items if (x.get("link") or "").lower().startswith(("magnet:", "ed2k:"))),
    }


def main():
    meta, items = load_items()
    rng = random.SystemRandom()
    sample = rng.sample(items, min(50, len(items)))

    field_ok = 0
    title_ok = 0
    code_ok = 0
    genres_ok = 0
    actor_ok = 0
    link_ok = 0
    for it in sample:
        if it.get("code"):
            code_ok += 1
        if (it.get("title") or it.get("title_zh") or "").strip():
            title_ok += 1
        if isinstance(it.get("genres"), list) and len(it["genres"]) > 0:
            genres_ok += 1
        if isinstance(it.get("actors"), list) and len(it["actors"]) > 0:
            actor_ok += 1
        if (it.get("link") or "").lower().startswith(("magnet:", "ed2k:")):
            link_ok += 1
        if (it.get("code") and (it.get("title") or it.get("title_zh"))) or it.get("cover"):
            field_ok += 1

    t0 = time.time()
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        cover_results = list(pool.map(fetch_cover, sample))
    cover_ok = sum(1 for x in cover_results if x.get("ok"))
    source_gaps = [x for x in cover_results if not x.get("ok") and x.get("reason") == "empty_url"]
    load_failures = [x for x in cover_results if not x.get("ok") and x.get("reason") != "empty_url"]
    total_ms = int((time.time() - t0) * 1000)

    report = {
        "catalogTotal": len(items),
        "catalogMeta": {
            "generatedAt": meta.get("generatedAt"),
            "sourceUpdatedAt": meta.get("sourceUpdatedAt"),
            "sitemapTotal": meta.get("sitemapTotal"),
            "linksIncluded": meta.get("linksIncluded"),
        },
        "catalogCoverage": catalog_coverage(items),
        "sampleCount": len(sample),
        "sampleCodes": [x.get("code") for x in sample],
        "catalogDetailFields": {
            "code": code_ok,
            "title": title_ok,
            "genres": genres_ok,
            "actors": actor_ok,
            "playableLink": link_ok,
            "usableRecord": field_ok,
        },
        "coverLoad": {
            "requested": len(sample),
            "ok": cover_ok,
            "sourceGap": len(source_gaps),
            "loadFailed": len(load_failures),
            "failed": len(sample) - cover_ok,
            "wallMs": total_ms,
            "p95Ms": sorted([x.get("ms", 0) for x in cover_results])[int(len(cover_results) * 0.95) - 1] if cover_results else 0,
            "failures": [x for x in cover_results if not x.get("ok")][:10],
            "sourceGapSamples": source_gaps[:10],
            "loadFailureSamples": load_failures[:10],
            "samples": cover_results[:5],
        },
    }
    REPORT.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({k: v for k, v in report.items() if k not in ("sampleCodes",)}, ensure_ascii=False, indent=2))
    return 0 if code_ok == len(sample) and not load_failures else 1


if __name__ == "__main__":
    raise SystemExit(main())