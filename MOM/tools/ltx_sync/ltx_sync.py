#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""LTX 全量目录抓取 / 增量监控同步工具。

数据来源全部为 ltxlib.dpdns.org 公开 SSR 页面：
  * https://ltxlib.dpdns.org/                    首页 __LTX_INIT__（含 235 个 genres 字典）
  * https://ltxlib.dpdns.org/sitemap.xml         全部 /movie/{code} URL
  * https://ltxlib.dpdns.org/movie/{code}        详情页 __LTX_INIT__（完整元数据，SSR 不含直链）

用法：
  python3 ltx_sync.py --full            增量补齐全部缺失条目（可断点续抓）
  python3 ltx_sync.py --sync            仅抓 sitemap 新增条目（监控一轮）
  python3 ltx_sync.py --watch --interval 300   常驻监控资源增加并同步写盘
  python3 ltx_sync.py --check           输出本地目录统计
"""
from __future__ import annotations

import argparse
import concurrent.futures
import html as html_lib
import json
import os
import random
import re
import signal
import sys
import threading
import time
import urllib.parse
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import requests

BASE_URL = "https://ltxlib.dpdns.org"
SITEMAP_URL = f"{BASE_URL}/sitemap.xml"
DEFAULT_PROXY = os.environ.get("LTX_PROXY", "http://127.0.0.1:17890")
DEFAULT_CATALOG = Path(__file__).resolve().parents[2] / "Resources" / "LTXCatalog.json"
DEFAULT_REPORT = Path(__file__).resolve().parent / "last_sync_report.json"
USER_AGENT = (
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
)
INIT_RE = re.compile(r'id="__LTX_INIT__"[^>]*>([\s\S]*?)</script>')
MOVIE_LOC_RE = re.compile(r"<loc>\s*https?://ltxlib\.dpdns\.org/movie/([^<\s]+)\s*</loc>", re.I)
PRINT_LOCK = threading.Lock()
STOP_FLAG = threading.Event()
SERIES_ONE = set("AEGE AKDL DANDY DLDSS DRPT DVDES FNS FSDSS FSET FTAV HAWA HBAD HNAMH IENF INDI KIRE MSFH MTALL NAMH NAMHVR NHDTA NHDTB NHDTC NOSKN PFT PIH RCTD SDAB SDAM SDDE SDEN SDJS SDMT SDMU SDNM SDSI SGKI STAR STARS START SUN SVDVD SVFLA SVMGM SVVRT SW SYBI".split())
SERIES_118 = set("ABP ABS BGN CHN DOCP EDD EIKR EVO FRD GNAB INU JBS JOB MAS MEK PXH SGA SRS TEM WAT YRZ".split())
DMM_CODE_RE = re.compile(r"^([A-Za-z0-9]+)-?(\d+)$")


def dmm_cover_candidates(code: str) -> List[str]:
    """与 ltxlib 前端 Zb() 一致；保留数字前缀（如 3DSVR → 13dsvr01912）。"""
    match = DMM_CODE_RE.match(code.strip())
    if not match:
        return []
    prefix = match.group(1).upper()
    number = match.group(2)
    padded = number.zfill(5)
    lower = (match.group(1) + padded).lower()
    if prefix in SERIES_ONE:
        ids = ["1" + lower]
    elif prefix in SERIES_118:
        ids = ["118" + lower]
    else:
        ids = [lower, "1" + lower, "118" + lower]
    return [f"https://pics.dmm.co.jp/digital/video/{cid}/{cid}pl.jpg" for cid in ids]


def resolve_dmm_cover(fetcher: "LTXFetcher", code: str) -> str:
    """只接受 DMM 真实封面；过滤 NOW PRINTING 占位图（约 19KB 的 590×800 图）。"""
    probes = [code]
    match = DMM_CODE_RE.match(code.strip())
    if match and match.group(1) != "".join(ch for ch in match.group(1) if ch.isalpha()):
        probes.append("".join(ch for ch in match.group(1) if ch.isalpha()) + match.group(2))
    seen = set()
    for probe in probes:
        for url in dmm_cover_candidates(probe):
            if url in seen:
                continue
            seen.add(url)
            try:
                sess, _ = fetcher._session()
                resp = sess.get(url, timeout=12.0, stream=True)
                length = int(resp.headers.get("content-length") or 0)
                ctype = (resp.headers.get("content-type") or "").lower()
                resp.close()
                if resp.status_code == 200 and "image" in ctype and length > 50000:
                    return url
            except requests.RequestException:
                continue
    return ""


def log(message: str) -> None:
    stamp = datetime.now().strftime("%H:%M:%S")
    with PRINT_LOCK:
        print(f"[{stamp}] {message}", flush=True)


def now_iso() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def as_str(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    if isinstance(value, (int, float)):
        return str(value)
    return ""


def as_list(value: Any) -> List[Any]:
    if isinstance(value, list):
        return value
    return []


def as_int(value: Any) -> int:
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, (int, float)):
        return int(value)
    if isinstance(value, str):
        try:
            return int(float(value))
        except ValueError:
            return 0
    return 0


def as_float(value: Any) -> float:
    if isinstance(value, bool):
        return float(value)
    if isinstance(value, (int, float)):
        return float(value)
    if isinstance(value, str):
        try:
            return float(value)
        except ValueError:
            return 0.0
    return 0.0


class ProxyRotator:
    """通过 mihomo external-controller 轮换出口节点，避免单出口 429 拖慢全量抓取。"""

    def __init__(self, controller: str, group: str, rotate_every: int) -> None:
        self.controller = controller.rstrip("/")
        self.group = group
        self._group_resolved = False
        self.rotate_every = max(0, rotate_every)
        self.lock = threading.Lock()
        self.nodes: List[str] = []
        self.index = -1
        self.original: Optional[str] = None
        self.generation = 0
        self.enabled = False

    def initialize(self) -> None:
        if self.rotate_every <= 0 or not self.controller:
            return
        try:
            groups = requests.get(f"{self.controller}/proxies", timeout=5).json().get("proxies", {})
            group_name = self.group
            if group_name not in groups or groups.get(group_name, {}).get("type") != "Selector":
                # 自动挑选实际出站使用的 Selector（优先 良心云）
                if groups.get("良心云", {}).get("type") == "Selector":
                    group_name = "良心云"
                else:
                    selectors = [k for k, v in groups.items() if isinstance(v, dict) and v.get("type") == "Selector" and k != "GLOBAL"]
                    if selectors:
                        group_name = selectors[0]
            resp = requests.get(f"{self.controller}/proxies/{urllib.parse.quote(group_name, safe='')}", timeout=4)
            resp.raise_for_status()
            payload = resp.json()
            self.group = group_name
            candidates = []
            for name in as_list(payload.get("all")):
                if not isinstance(name, str):
                    continue
                low = name.lower()
                if name in ("DIRECT", "REJECT", "REJECT-DROP", "PASS"):
                    continue
                if low in ("direct", "reject"):
                    continue
                if any(bad in name for bad in ("剩余流量", "套餐到期", "过期", "官网", "故障转移", "自动选择")):
                    continue
                candidates.append(name)
            if not candidates:
                log("代理组无可用节点，退化为单出口限速模式")
                return
            now = payload.get("now")
            self.original = now

            # 并行测速，仅保留访问 LTX 在 2 秒内响应的节点，剔除超时/失效节点
            def probe(name: str) -> Tuple[str, int]:
                try:
                    r = requests.get(
                        f"{self.controller}/proxies/{urllib.parse.quote(name, safe='')}/delay",
                        params={"timeout": 2000, "url": BASE_URL + "/"},
                        timeout=3.5,
                    )
                    if r.status_code == 200:
                        delay = int(r.json().get("delay") or 0)
                        return name, delay
                except Exception:  # noqa: BLE001
                    pass
                return name, 0

            fast: List[Tuple[str, int]] = []
            with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
                for name, delay in pool.map(probe, candidates):
                    if 0 < delay <= 2000:
                        fast.append((name, delay))
            if fast:
                fast.sort(key=lambda pair: pair[1])
                # 保留 10 个低延迟节点，避免把明显慢节点加入轮换
                self.nodes = [name for name, _ in fast[:10]]
            else:
                self.nodes = candidates[:10]
            if now in self.nodes:
                self.index = self.nodes.index(now)
            else:
                self.index = -1
                if self._apply(self.nodes[0]):
                    self.index = 0
                    self.generation += 1
            self.enabled = True
            log(f"代理轮换已启用：{len(self.nodes)} 个快速节点，每 {self.rotate_every} 页切换一次，初始={self.nodes[self.index] if self.index >= 0 else now}")
        except Exception as exc:  # noqa: BLE001
            log(f"代理控制接口不可用（{exc}），退化为单出口限速模式")
            self.enabled = False

    def _apply(self, name: str) -> bool:
        try:
            resp = requests.put(
                f"{self.controller}/proxies/{urllib.parse.quote(self.group, safe='')}",
                json={"name": name},
                timeout=5,
            )
            return resp.status_code in (200, 204)
        except Exception as exc:  # noqa: BLE001
            log(f"切换代理节点异常 {exc} node={name}")
            return False

    def rotate(self) -> bool:
        if not self.enabled or not self.nodes:
            return False
        with self.lock:
            for _ in range(len(self.nodes)):
                self.index = (self.index + 1) % len(self.nodes)
                name = self.nodes[self.index]
                if not self._apply(name):
                    continue
                self.generation += 1
                time.sleep(0.25)
                return True
            return False

    def restore(self) -> None:
        if not self.enabled or not self.original:
            return
        try:
            requests.put(
                f"{self.controller}/proxies/{urllib.parse.quote(self.group, safe='')}",
                json={"name": self.original},
                timeout=4,
            )
        except Exception:  # noqa: BLE001
            pass


class LTXFetcher:
    def __init__(self, proxy: str, workers: int, rotate_every: int, controller: str,
                 min_interval: float = 0.0, proxy_group: str = "良心云") -> None:
        self.proxy = proxy
        self.workers = max(1, workers)
        self.min_interval = max(0.0, min_interval)
        self.thread_local = threading.local()
        self.rate_lock = threading.Lock()
        self.last_request_at = 0.0
        self.global_cooldown_until = 0.0
        self.rotator = ProxyRotator(controller, proxy_group, rotate_every)
        self.success_counter = 0
        self.counter_lock = threading.Lock()

    def initialize(self) -> None:
        self.rotator.initialize()

    def close(self) -> None:
        self.rotator.restore()

    def _new_session(self) -> requests.Session:
        session = requests.Session()
        session.headers.update({
            "User-Agent": USER_AGENT,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.7",
        })
        if self.proxy:
            session.proxies = {"http": self.proxy, "https": self.proxy}
        adapter = requests.adapters.HTTPAdapter(pool_connections=4, pool_maxsize=4, max_retries=0)
        session.mount("https://", adapter)
        session.mount("http://", adapter)
        return session

    def _session(self) -> Tuple[requests.Session, int]:
        gen = self.rotator.generation
        sess = getattr(self.thread_local, "session", None)
        sess_gen = getattr(self.thread_local, "session_gen", -1)
        if sess is None or sess_gen != gen:
            if sess is not None:
                try:
                    sess.close()
                except Exception:  # noqa: BLE001
                    pass
            sess = self._new_session()
            self.thread_local.session = sess
            self.thread_local.session_gen = gen
        return sess, gen

    def _pace(self) -> None:
        if self.min_interval <= 0:
            return
        with self.rate_lock:
            now = time.monotonic()
            wait_until = max(self.last_request_at + self.min_interval, self.global_cooldown_until)
            if wait_until > now:
                time.sleep(wait_until - now)
            self.last_request_at = time.monotonic()

    def fetch_text(self, url: str, timeout: float = 25.0, retries: int = 4) -> Tuple[Optional[str], int, str]:
        last_error = ""
        last_status = 0
        for attempt in range(retries):
            if STOP_FLAG.is_set():
                return None, 0, "cancelled"
            self._pace()
            sess, gen = self._session()
            try:
                resp = sess.get(url, timeout=timeout)
                last_status = resp.status_code
                if resp.status_code == 200:
                    with self.counter_lock:
                        self.success_counter += 1
                    return resp.text, 200, ""
                if resp.status_code in (429, 502, 503, 504, 520, 521, 522, 524):
                    last_error = f"http={resp.status_code}"
                    sleep_for = 2.0 + attempt * 1.8 + random.uniform(0, 0.8)
                    if resp.status_code == 429 and self.rotator.enabled and attempt == 0:
                        # 当前出口被限流：记录冷却，交由批次层在失败后换节点重试
                        time.sleep(0.6)
                        return None, 429, "rate_limited"
                    time.sleep(sleep_for)
                    continue
                return None, resp.status_code, f"http={resp.status_code}"
            except requests.RequestException as exc:
                last_error = str(exc)[:120]
                time.sleep(1.0 + attempt * 1.2)
        return None, last_status, last_error


def parse_init_json(page_html: str) -> Optional[Dict[str, Any]]:
    match = INIT_RE.search(page_html)
    if not match:
        return None
    raw = html_lib.unescape(match.group(1)).strip()
    try:
        parsed = json.loads(raw)
        return parsed if isinstance(parsed, dict) else None
    except json.JSONDecodeError:
        return None


def normalize_genre_map(raw: Any) -> Dict[str, str]:
    result: Dict[str, str] = {}
    if not isinstance(raw, dict):
        return result
    for key, value in raw.items():
        if not isinstance(key, str) or not key.startswith("c"):
            continue
        if isinstance(value, list):
            label = ""
            for item in value:
                if isinstance(item, str) and item.strip():
                    label = item.strip()
                    break
            result[key] = label or key
        elif isinstance(value, str) and value.strip():
            result[key] = value.strip()
        else:
            result[key] = key
    return result


def normalize_item(raw: Dict[str, Any], genre_map: Dict[str, str]) -> Optional[Dict[str, Any]]:
    code = as_str(raw.get("code")).strip()
    if not code:
        return None
    title = as_str(raw.get("title")).strip()
    title_zh = as_str(raw.get("title_zh")).strip()
    actors = [as_str(x).strip() for x in as_list(raw.get("actors")) if as_str(x).strip()]
    genre_codes = [as_str(x).strip() for x in as_list(raw.get("genres")) if as_str(x).strip()]
    genres: List[str] = []
    seen = set()
    for g in genre_codes:
        label = genre_map.get(g, g)
        if label and label not in seen:
            seen.add(label)
            genres.append(label)
    link = as_str(raw.get("link")).strip()
    link_type = as_str(raw.get("linkType")).strip()
    if link.lower().startswith("magnet:"):
        link_type = "magnet"
    elif link.lower().startswith("ed2k:"):
        link_type = "ed2k"
    return {
        "code": code,
        "title": title,
        "title_zh": title_zh or title,
        "actors": actors,
        "date": as_str(raw.get("date")).strip(),
        "maker": as_str(raw.get("maker")).strip(),
        "cover": as_str(raw.get("cover")).strip(),
        "shot": as_str(raw.get("shot")).strip(),
        "url": as_str(raw.get("url")).strip(),
        "score": round(as_float(raw.get("score")), 4),
        "size": as_int(raw.get("size")),
        "link": link,
        "linkType": link_type,
        "genres": genres,
        "subtitle": as_str(raw.get("subtitle")).strip(),
        "added_at": as_int(raw.get("added_at")),
        "pending": bool(raw.get("pending", False)),
    }


def fetch_home(fetcher: LTXFetcher) -> Tuple[Dict[str, str], List[Dict[str, Any]], Dict[str, Any]]:
    text, status, err = fetcher.fetch_text(BASE_URL + "/")
    if not text:
        raise RuntimeError(f"首页抓取失败 status={status} err={err}")
    payload = parse_init_json(text)
    if not payload:
        raise RuntimeError("首页未找到 __LTX_INIT__")
    first = payload.get("firstPage") or {}
    genre_map = normalize_genre_map(first.get("genres"))
    items = [x for x in as_list(first.get("items")) if isinstance(x, dict)]
    meta = {
        "sourceUpdatedAt": as_int(first.get("updated_at")),
        "catalogTotal": as_int(first.get("catalogTotal")),
        "total": as_int(first.get("total")),
        "statusCounts": first.get("statusCounts") if isinstance(first.get("statusCounts"), dict) else {},
        "typeCounts": first.get("typeCounts") if isinstance(first.get("typeCounts"), list) else [],
        "genreCount": len(genre_map),
    }
    return genre_map, items, meta


def fetch_sitemap_codes(fetcher: LTXFetcher) -> List[str]:
    text, status, err = fetcher.fetch_text(SITEMAP_URL, timeout=45.0, retries=5)
    if not text:
        # sitemap 可能较大，失败时直接报错避免误删
        raise RuntimeError(f"sitemap 抓取失败 status={status} err={err}")
    raw_codes = MOVIE_LOC_RE.findall(text)
    codes: List[str] = []
    seen = set()
    for raw in raw_codes:
        code = urllib.parse.unquote(html_lib.unescape(raw)).strip()
        if code and code not in seen:
            seen.add(code)
            codes.append(code)
    if not codes:
        raise RuntimeError("sitemap 未解析到 /movie/ URL")
    return codes


def fetch_movie_item(fetcher: LTXFetcher, code: str, genre_map: Dict[str, str]) -> Tuple[str, Optional[Dict[str, Any]], str]:
    url = f"{BASE_URL}/movie/{urllib.parse.quote(code, safe='-_.')}"
    for outer in range(3):
        if STOP_FLAG.is_set():
            return code, None, "cancelled"
        text, status, err = fetcher.fetch_text(url, timeout=12.0, retries=3)
        if status == 200 and text:
            payload = parse_init_json(text)
            if payload:
                page_genres = normalize_genre_map((payload.get("firstPage") or {}).get("genres"))
                merged_map = dict(genre_map)
                merged_map.update(page_genres)
                items = as_list((payload.get("firstPage") or {}).get("items"))
                raw_item = next((x for x in items if isinstance(x, dict)), None)
                if raw_item is None:
                    return code, None, "empty_items"
                normalized = normalize_item(raw_item, merged_map)
                if normalized is None:
                    return code, None, "invalid_item"
                if not normalized.get("cover"):
                    derived = resolve_dmm_cover(fetcher, code)
                    if derived:
                        normalized["cover"] = derived
                return code, normalized, ""
            return code, None, "no_init_json"
        if status in (404, 410):
            return code, None, f"http={status}"
        if status == 429:
            time.sleep(1.0)
            continue
        err = err or f"http={status}"
    return code, None, err or "failed"


def load_catalog(path: Path) -> Dict[str, Any]:
    if not path.exists():
        return {"schema": 1, "source": BASE_URL, "generatedAt": now_iso(), "items": []}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("items"), list):
            return data
    except Exception as exc:  # noqa: BLE001
        log(f"本地目录读取失败，将重建：{exc}")
    return {"schema": 1, "source": BASE_URL, "generatedAt": now_iso(), "items": []}


def save_catalog(path: Path, catalog: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + f".tmp.{os.getpid()}")
    text = json.dumps(catalog, ensure_ascii=False, separators=(",", ":"))
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def build_index(items: List[Dict[str, Any]]) -> Dict[str, Dict[str, Any]]:
    index: Dict[str, Dict[str, Any]] = {}
    for item in items:
        if isinstance(item, dict):
            code = as_str(item.get("code")).strip()
            if code:
                index[code] = item
    return index


def merge_catalog(catalog: Dict[str, Any], items_by_code: Dict[str, Dict[str, Any]],
                  sitemap_codes: List[str], home_meta: Dict[str, Any], fetched_new: int,
                  failed: List[Tuple[str, str]]) -> Dict[str, Any]:
    # 保留旧条目（含可能存在的历史直链），新数据覆盖同 code 元数据但保留非空直链
    old_links = {}
    for old in as_list(catalog.get("items")):
        if isinstance(old, dict) and as_str(old.get("code")):
            link = as_str(old.get("link")).strip()
            if link:
                old_links[as_str(old.get("code"))] = (link, as_str(old.get("linkType")))
    merged: Dict[str, Dict[str, Any]] = {}
    for code, item in items_by_code.items():
        copy = dict(item)
        if not as_str(copy.get("link")) and code in old_links:
            copy["link"], copy["linkType"] = old_links[code]
        merged[code] = copy
    ordered = sorted(merged.values(), key=lambda x: (-as_int(x.get("added_at")), as_str(x.get("code"))))
    links = sum(1 for x in ordered if as_str(x.get("link")).lower().startswith(("magnet:", "ed2k:")))
    titles = sum(1 for x in ordered if as_str(x.get("title")).strip())
    covers = sum(1 for x in ordered if as_str(x.get("cover")).strip())
    updated_at_ms = max([as_int(home_meta.get("sourceUpdatedAt"))] + [as_int(x.get("added_at")) for x in ordered] or [0])
    return {
        "schema": 1,
        "source": BASE_URL,
        "generatedAt": now_iso(),
        "sourceUpdatedAt": updated_at_ms,
        "sitemapTotal": len(sitemap_codes),
        "total": len(ordered),
        "linksIncluded": links,
        "titleCount": titles,
        "coverCount": covers,
        "failedCount": len(failed),
        "failedCodes": [{"code": c, "reason": r} for c, r in failed[:50]],
        "genreCount": as_int(home_meta.get("genreCount")),
        "items": ordered,
    }


def run_sync(args: argparse.Namespace) -> Dict[str, Any]:
    catalog_path = Path(args.catalog).resolve()
    report_path = Path(args.report).resolve() if args.report else None
    catalog = load_catalog(catalog_path)
    index = build_index(as_list(catalog.get("items")))
    before_count = len(index)

    fetcher = LTXFetcher(
        proxy="" if args.direct else (args.proxy or ""),
        workers=args.workers,
        rotate_every=0 if args.no_rotate else args.rotate_every,
        controller=args.proxy_controller,
        min_interval=args.min_interval,
        proxy_group=args.proxy_group,
    )
    fetcher.initialize()
    started = time.time()
    new_count = 0
    covers_repaired = 0
    failed: List[Tuple[str, str]] = []
    old_items_snapshot = json.dumps(as_list(catalog.get("items")), ensure_ascii=False, sort_keys=True)
    try:
        if getattr(args, "repair_covers", False):
            for code, item in list(index.items()):
                if as_str(item.get("cover")).strip():
                    continue
                derived = resolve_dmm_cover(fetcher, code)
                if derived:
                    item["cover"] = derived
                    index[code] = item
                    covers_repaired += 1
                    log(f"补封面 {code} → {derived}")
        genre_map, home_items, home_meta = fetch_home(fetcher)
        sitemap_codes = fetch_sitemap_codes(fetcher)
        sitemap_set = set(sitemap_codes)
        # 首页新增条目先缓存；若 sitemap 已收录则交给详情页抓取完整元数据
        new_home: List[Dict[str, Any]] = []
        for raw in home_items:
            item = normalize_item(raw, genre_map)
            if item and item["code"] not in index:
                new_home.append(item)
        missing = [c for c in sitemap_codes if c not in index]
        for item in new_home:
            if item["code"] not in sitemap_set and item["code"] not in index:
                if not item.get("cover"):
                    derived = resolve_dmm_cover(fetcher, item["code"])
                    if derived:
                        item["cover"] = derived
                index[item["code"]] = item
                new_count += 1
                log(f"首页新增（sitemap 尚未收录）{item['code']}")
        if args.limit and args.limit > 0:
            missing = missing[:args.limit]
        total_target = len(missing)
        log(f"本地已有 {before_count} 条，sitemap={len(sitemap_codes)}，本轮待抓={total_target}，workers={args.workers}")

        if total_target > 0:
            batch_size = max(1, args.rotate_every if (fetcher.rotator.enabled and not args.no_rotate) else (args.workers * 4))
            processed = 0
            batch_no = 0
            while processed < total_target and not STOP_FLAG.is_set():
                batch_no += 1
                batch = missing[processed:processed + batch_size]
                processed += len(batch)
                if fetcher.rotator.enabled and batch_no > 1:
                    fetcher.rotator.rotate()
                results: List[Tuple[str, Optional[Dict[str, Any]], str]] = []
                with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
                    future_map = {pool.submit(fetch_movie_item, fetcher, code, genre_map): code for code in batch}
                    for fut in concurrent.futures.as_completed(future_map):
                        code = future_map[fut]
                        try:
                            results.append(fut.result())
                        except Exception as exc:  # noqa: BLE001
                            results.append((code, None, f"exception:{str(exc)[:80]}"))
                rate_limited = 0
                for code, item, reason in results:
                    if item:
                        if code not in index:
                            new_count += 1
                        index[code] = item
                    else:
                        if reason == "rate_limited":
                            rate_limited += 1
                        failed.append((code, reason))
                # 当前批次若有 429，降低节奏后重试失败项（稍后单独追加）
                if rate_limited > 0 and not STOP_FLAG.is_set():
                    retry_codes = [c for c, item, reason in results if not item and reason == "rate_limited"]
                    time.sleep(2.5)
                    for c in retry_codes:
                        _, it, why = fetch_movie_item(fetcher, c, genre_map)
                        if it:
                            if c not in index:
                                new_count += 1
                            index[c] = it
                        else:
                            failed.append((c, f"retry:{why}"))
                # 清理本轮失败记录中已成功的
                failed = [(c, r) for c, r in failed if c not in index]
                snapshot = merge_catalog(catalog, index, sitemap_codes, home_meta, new_count, failed)
                save_catalog(catalog_path, snapshot)
                done_now = len(index)
                elapsed = max(time.time() - started, 0.01)
                rate = processed / elapsed
                remain = max(total_target - processed, 0)
                eta_min = (remain / rate / 60.0) if rate > 0 else 0
                log(f"进度 {processed}/{total_target} 已入库={done_now}/{len(sitemap_codes)} 新增={new_count} "
                    f"失败={len(failed)} 速度={rate:.1f}页/s 预计剩余={eta_min:.1f}min")
                if args.stop_after and done_now >= args.stop_after:
                    break

        failed = [(c, r) for c, r in failed if c not in index]
        snapshot = merge_catalog(catalog, index, sitemap_codes, home_meta, new_count, failed)
        new_items_snapshot = json.dumps(as_list(snapshot.get("items")), ensure_ascii=False, sort_keys=True)
        items_changed = new_items_snapshot != old_items_snapshot
        if not items_changed and as_list(catalog.get("items")):
            # 无新增/变更时保持原文件字节不变，避免监控周期空转导致内置包哈希漂移
            snapshot = catalog
        else:
            save_catalog(catalog_path, snapshot)
        elapsed = max(time.time() - started, 0.01)
        report = {
            "at": now_iso(),
            "mode": "full" if args.full else "sync",
            "before": before_count,
            "after": len(index),
            "added": len(index) - before_count,
            "itemsChanged": items_changed,
            "coversRepaired": covers_repaired,
            "sitemapTotal": len(sitemap_codes),
            "failed": len(failed),
            "failedSamples": [{"code": c, "reason": r} for c, r in failed[:20]],
            "linksIncluded": snapshot["linksIncluded"],
            "titleCount": snapshot["titleCount"],
            "coverCount": snapshot["coverCount"],
            "elapsedSec": round(elapsed, 2),
            "catalogPath": str(catalog_path),
        }
        if report_path:
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        log(f"本轮完成：{before_count} → {len(index)}（新增 {len(index)-before_count}），失败 {len(failed)}，"
            f"直链={snapshot['linksIncluded']}，耗时 {elapsed:.1f}s")
        return report
    finally:
        fetcher.close()


def catalog_stats(path: Path) -> Dict[str, Any]:
    data = load_catalog(path)
    items = [x for x in as_list(data.get("items")) if isinstance(x, dict)]
    links = [x for x in items if as_str(x.get("link")).lower().startswith(("magnet:", "ed2k:"))]
    return {
        "path": str(path),
        "total": len(items),
        "titles": sum(1 for x in items if as_str(x.get("title")).strip()),
        "covers": sum(1 for x in items if as_str(x.get("cover")).strip()),
        "actors": sum(1 for x in items if as_list(x.get("actors"))),
        "genres": sum(1 for x in items if as_list(x.get("genres"))),
        "links": len(links),
        "generatedAt": data.get("generatedAt"),
        "sourceUpdatedAt": data.get("sourceUpdatedAt"),
        "sizeBytes": path.stat().st_size if path.exists() else 0,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="LTX 全量内置目录抓取与监控同步")
    parser.add_argument("--catalog", default=str(DEFAULT_CATALOG), help="目标 LTXCatalog.json 路径")
    parser.add_argument("--report", default=str(DEFAULT_REPORT), help="同步报告输出路径")
    parser.add_argument("--full", action="store_true", help="补齐全部缺失条目")
    parser.add_argument("--sync", action="store_true", help="增量同步 sitemap 新增条目（默认）")
    parser.add_argument("--watch", action="store_true", help="常驻监控并周期同步")
    parser.add_argument("--interval", type=int, default=300, help="watch 轮询间隔秒数")
    parser.add_argument("--check", action="store_true", help="打印本地目录统计后退出")
    parser.add_argument("--repair-covers", action="store_true", help="用 DMM 规则修复缺封面条目（仅真封面）")
    parser.add_argument("--limit", type=int, default=0, help="本轮最多抓取条数（测试用）")
    parser.add_argument("--stop-after", type=int, default=0, help="本地总条数达到该值后停止（测试/分批用）")
    parser.add_argument("--workers", type=int, default=8)
    parser.add_argument("--rotate-every", type=int, default=35, help="每批次页数，批次间切换代理节点")
    parser.add_argument("--no-rotate", action="store_true", help="禁用代理轮换，仅单出口限速")
    parser.add_argument("--proxy", default=DEFAULT_PROXY)
    parser.add_argument("--proxy-controller", default=os.environ.get("LTX_PROXY_CONTROLLER", "http://127.0.0.1:9092"))
    parser.add_argument("--proxy-group", default=os.environ.get("LTX_PROXY_GROUP", "良心云"), help="mihomo 实际出站 Selector 组名")
    parser.add_argument("--direct", action="store_true", help="不使用代理")
    parser.add_argument("--min-interval", type=float, default=0.0, help="单出口最小请求间隔秒")
    args = parser.parse_args()

    catalog_path = Path(args.catalog).resolve()

    if args.check:
        print(json.dumps(catalog_stats(catalog_path), ensure_ascii=False, indent=2))
        return 0

    def _handle_signal(_signum: int, _frame: Any) -> None:
        STOP_FLAG.set()
        log("收到停止信号，保存进度后退出…")

    signal.signal(signal.SIGINT, _handle_signal)
    signal.signal(signal.SIGTERM, _handle_signal)

    if args.watch:
        cycle = 0
        while not STOP_FLAG.is_set():
            cycle += 1
            try:
                log(f"=== 监控周期 #{cycle} ===")
                run_sync(args)
            except Exception as exc:  # noqa: BLE001
                log(f"同步周期异常（将继续下一轮）：{exc}")
            deadline = time.time() + max(10, args.interval)
            while time.time() < deadline and not STOP_FLAG.is_set():
                time.sleep(1.0)
        return 0

    if not args.full and not args.sync:
        args.sync = True
    try:
        run_sync(args)
        return 0
    except Exception as exc:  # noqa: BLE001
        log(f"同步失败：{exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main())