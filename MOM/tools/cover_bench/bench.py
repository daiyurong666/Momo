#!/usr/bin/env python3
"""MOM 封面 100 张真网冷/热测速（本机 CLI）。

按项目各模块同一套接口、候选域名顺序、并发与持久化语义执行：
  One          : OneClient bootstrap/discovery（model 6 + model 3，当月）
  One 专区 LTX  : OneClient search(model_id=0, keyword=ltx)
  One 专区 FC2  : OneClient search(model_id=0, keyword=fc2)
  Huangguo     : /newest/ SSR 卡片 data-src，镜像线路 + HTTP 封面域降级 + AES 兼容
  JavRanking   : javranking.cc/zh-hans/?page=N 卡片封面 + Referer/浏览器 UA
每类随机抽 100 张，8 路并发冷拉（每张按项目顺序最多 2 候选并发），
落盘 900px JPEG 模拟 Application Support 持久缓存；随后测 100 张内存命中与磁盘解码命中。
"""
import base64, hashlib, io, json, os, random, re, sys, time, uuid, urllib.parse, urllib.request, ssl, statistics
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

from PIL import Image
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives import padding

ROOT = Path(__file__).resolve().parents[2]
CACHE_ROOT = ROOT / "gates" / "cover_bench_cache"
RESULTS = ROOT / "gates" / "cover_bench.json"
random.seed(20261219)
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
UA_ONE = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

# ---------- One 协议（与 OneCrypto.swift / OneClient.swift 对齐） ----------
ONE_SIGN_KEY = "m4n2hjPeYWkD6tFpqKF^3HO^h24P@idT"
ONE_AES_KEY = b"l*bv%Ziq000Biaog"
ONE_IV = b"8597506002939249"
ONE_BUILTIN_HOSTS = ["https://api.em1oifd0.com"]
ONE_BUILTIN_IMAGE_HOSTS = [
    "http://imgpw807.s7n7ue8.com",
    "http://imgpw807.2u7qzt7.com",
    "https://8bgg5z92803jp.gdliren123.com",
    "https://9gveb3ty1130jp.kzjyh.com",
    "https://hjrx692m1130jp.kzjyh.com",
    "https://enimg0203.u3wwetf.com",
    "https://enimg807.m6qzbb4.com",
]

def one_md5(s): return hashlib.md5(s.encode()).hexdigest()
def one_enc(s):
    p = padding.PKCS7(128).padder(); d = p.update(s.encode()) + p.finalize()
    c = Cipher(algorithms.AES(ONE_AES_KEY), modes.CBC(ONE_IV)).encryptor()
    return base64.b64encode(c.update(d) + c.finalize()).decode()
def one_dec(b):
    c = Cipher(algorithms.AES(ONE_AES_KEY), modes.CBC(ONE_IV)).decryptor()
    d = c.update(b) + c.finalize(); u = padding.PKCS7(128).unpadder(); return u.update(d) + u.finalize()
def one_request(host, path, fields, ukey="", token="", uid="", timeout=10):
    ts = str(int(time.time()))
    sign = one_md5(one_md5("0.0.0.0.3." + ts + "." + ukey + "." + uid) + ONE_SIGN_KEY)
    form = "&".join(f"{k}={urllib.parse.quote(str(v), safe='-._~')}" for k, v in sorted(fields.items()))
    req = urllib.request.Request(host.rstrip("/") + "/v2.5/" + path, data=one_enc(form).encode(), method="POST", headers={
        "Content-Type": "application/x-www-form-urlencoded", "app-version": "1.6.0", "ip": "0.0.0.0",
        "platform": "3", "uuid": uid, "user-key": ukey, "timestamp": ts, "sign": sign,
        "User-Agent": UA_ONE, "token": token,
    })
    with urllib.request.urlopen(req, timeout=timeout) as r: text = r.read().decode()
    t = text.strip()
    if t[:1] in "{[":
        return json.loads(t)
    raw = base64.b64decode(t.strip('"'))
    for _ in range(3):
        if raw[:1] in b"{[":
            return json.loads(raw)
        try:
            nxt = base64.b64decode(raw.decode().strip())
            if len(nxt) < len(raw): raw = nxt; continue
        except Exception:
            pass
        break
    if raw[:1] not in b"{[":
        raw = one_dec(raw)
    return json.loads(raw)

def one_article_candidates(article):
    paths = []
    for key in ("thumb", "thumbnail", "video_cover", "cover", "cover_path"):
        val = (article.get(key) or "").strip()
        if not val: continue
        orig = re.sub(r"_thumbnail(\.[A-Za-z0-9]+)(?=$|[?#])", r"\1", val)
        for v in ([orig, val] if orig != val else [val]):
            if v not in paths: paths.append(v)
    return paths

def one_resolve_urls(path, hosts):
    raw = (path or "").strip()
    if not raw: return []
    out = []
    if raw.startswith("http://") or raw.startswith("https://"):
        u = urllib.parse.urlsplit(raw)
        known = {urllib.parse.urlsplit(h).netloc.lower() for h in hosts}
        if u.scheme == "https" and u.netloc.lower() in known:
            http = urllib.parse.urlunsplit(("http", u.netloc, u.path, u.query, u.fragment))
            out.append(http)
        out.append(raw)
        if u.path:
            suffix = u.path if u.path.startswith("/") else "/" + u.path
            q = ("?" + u.query) if u.query else ""
            for h in hosts:
                cand = h.rstrip("/") + suffix + q
                if cand not in out: out.append(cand)
        return out
    suffix = raw if raw.startswith("/") else "/" + raw
    for h in hosts:
        cand = h.rstrip("/") + suffix
        if cand not in out: out.append(cand)
    return out

def one_urls_for(article, image_hosts):
    paths = one_article_candidates(article)
    per_path = [one_resolve_urls(p, image_hosts) for p in paths]
    longest = max((len(x) for x in per_path), default=0)
    out = []
    for idx in range(longest):
        for urls in per_path:
            if idx < len(urls) and urls[idx] not in out:
                out.append(urls[idx])
    # 与 OneImageLoader.image(for:) 一致：HTTP 镜像优先
    out.sort(key=lambda u: 0 if u.startswith("http://") else 1)
    return out[:8]

def fetch_one_bootstrap():
    uid = str(uuid.uuid4()).lower()
    data = one_request("https://api.em1oifd0.com", "bootstrap", {
        "channel_code": "00", "device": "iPhone", "language": "zh",
        "source": "Apple Computer, Inc.", "user-agent": "CocoaCurveNx/2",
    }, uid=uid)["data"]
    tok = (data.get("user") or {}).get("token") or ""
    uk = (data.get("user") or {}).get("user_key") or ""
    hosts = ONE_BUILTIN_HOSTS + [h for h in ((data.get("domain") or {}).get("api") or []) if h not in ONE_BUILTIN_HOSTS]
    image_hosts = ONE_BUILTIN_IMAGE_HOSTS + [h for h in ((data.get("domain") or {}).get("image") or []) if h not in ONE_BUILTIN_IMAGE_HOSTS]
    return uid, tok, uk, hosts, image_hosts

def one_search_with_retry(hosts, kw, page, uid, tok, uk):
    for attempt in range(3):
        for h in hosts[:6]:
            try:
                r = one_request(h, "article/search", {
                    "keyword": kw, "model_id": "0", "page": str(page), "series_category": "0",
                    "size": "24", "sort": "published_at",
                }, ukey=uk, token=tok, uid=uid)
                items = r.get("data") or []
                if items: return items
            except Exception:
                continue
    return []

# ---------- HTTP / 缓存工具 ----------
def http_get(url, headers=None, timeout=12):
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read(), r.status

def validate_and_downsample(data, jpeg_quality=82, max_px=900):
    img = Image.open(io.BytesIO(data)); img.load()
    if img.mode not in ("RGB", "L"):
        bg = Image.new("RGB", img.size, (0, 0, 0))
        if img.mode in ("RGBA", "LA"):
            bg.paste(img.convert("RGBA"), mask=img.convert("RGBA").split()[-1])
            img = bg
        else:
            img = img.convert("RGB")
    img.thumbnail((max_px, max_px), Image.Resampling.LANCZOS)
    buf = io.BytesIO(); img.save(buf, "JPEG", quality=jpeg_quality)
    return buf.getvalue()

def canonical_path(url):
    return Path(urllib.parse.urlsplit(url).path or hashlib.md5(url.encode()).hexdigest())

def cache_file(cache_dir, url):
    return cache_dir / (hashlib.sha256(str(canonical_path(url)).encode()).hexdigest() + ".jpg")

def cached_attempt(cache_dir, url):
    f = cache_file(cache_dir, url)
    if f.exists():
        data = f.read_bytes()
        try:
            Image.open(io.BytesIO(data)).load()
            return data
        except Exception:
            pass
    return None

HG_KEY = b"f5d965df75336270"
HG_IV = b"97b60394abc2fbe1"

def hg_decrypt_cover(data):
    if not data: return None
    if data[:2] == b"\xff\xd8" or data[:3] == b"\x89PNG" or data[:3] == b"GIF" or data[:4] == b"RIFF":
        return data
    if len(data) % 16 != 0: return data
    try:
        c = Cipher(algorithms.AES(HG_KEY), modes.CBC(HG_IV)).decryptor()
        plain = c.update(data) + c.finalize()
        if plain and 1 <= plain[-1] <= 16 and plain.endswith(bytes([plain[-1]]) * plain[-1]):
            plain = plain[:-plain[-1]]
        return plain or None
    except Exception:
        return None

def fetch_candidates(cands, headers, cache_dir, decrypt_fn=None):
    """按项目顺序取前 8 个候选，每 2 个并发，命中即返回（不等待失败候选超时）。"""
    start = time.perf_counter()
    cands = cands[:8]
    cursor = 0
    last_err = None
    while cursor < len(cands):
        batch = cands[cursor:cursor+2]; cursor += 2
        if len(batch) == 1:
            try:
                c = cached_attempt(cache_dir, batch[0])
                if c is not None: return c, batch[0], None
                data, _ = http_get(batch[0], headers)
                if decrypt_fn: data = decrypt_fn(data)
                small = validate_and_downsample(data)
                cache_file(cache_dir, batch[0]).write_bytes(small)
                return small, batch[0], None
            except Exception as e:
                last_err = e; continue
        results = {}
        with ThreadPoolExecutor(max_workers=2) as ex:
            futs = {}
            for u in batch:
                def job(uu):
                    c = cached_attempt(cache_dir, uu)
                    if c is not None: return c
                    data, _ = http_get(uu, headers)
                    if decrypt_fn: data = decrypt_fn(data)
                    small = validate_and_downsample(data)
                    cache_file(cache_dir, uu).write_bytes(small)
                    return small
                futs[ex.submit(job, u)] = u
            for fut in as_completed(futs):
                try:
                    data = fut.result()
                    results[futs[fut]] = data
                    break
                except Exception as e:
                    last_err = e
            for fut in futs:
                fut.cancel()
        if results:
            u, data = next(iter(results.items()))
            return data, u, None
    return None, None, str(last_err)

def pct(vals, p):
    if not vals: return 0.0
    vals = sorted(vals); k = max(0, min(len(vals)-1, int(round((len(vals)-1)*p))))
    return vals[k]

def run_batch(label, items, cand_fn, headers_fn, cache_dir, decrypt_fn=None):
    # items: list of (id, ...) already sampled 100
    cache_dir.mkdir(parents=True, exist_ok=True)
    for f in cache_dir.glob("*.jpg"): f.unlink()
    latencies = []; ok_urls = {}; errors = []
    def job(item):
        t0 = time.perf_counter()
        cands = cand_fn(item); headers = headers_fn()
        data, url, err = fetch_candidates(cands, headers, cache_dir, decrypt_fn=decrypt_fn)
        dt = (time.perf_counter() - t0) * 1000
        return item, data, url, err, dt
    wall0 = time.perf_counter()
    first20 = None; done_count = 0
    workers = int(os.environ.get("BENCH_WORKERS", "8"))
    with ThreadPoolExecutor(max_workers=workers) as ex:
        futs = [ex.submit(job, it) for it in items]
        for fut in as_completed(futs):
            item, data, url, err, dt = fut.result()
            done_count += 1
            if data is not None:
                latencies.append(dt); ok_urls[str(item)] = url
            else:
                errors.append(err[:160] if err else "no candidates")
            if done_count == 20 and first20 is None:
                first20 = (time.perf_counter() - wall0) * 1000
    wall_ms = (time.perf_counter() - wall0) * 1000
    # 预热后的“秒出”阶段：模拟内存缓存命中（直接返回已解码 UIImage）
    decoded = {k: Image.open(io.BytesIO(cache_file(cache_dir, u).read_bytes())).copy() for k, u in ok_urls.items()}
    t0 = time.perf_counter()
    hits = 0
    for k in ok_urls:
        if k in decoded: hits += 1
    mem_total_ms = (time.perf_counter() - t0) * 1000
    # 模拟 Application Support 冷盘命中：读 900px JPEG + 解码
    disk_ms = []
    for k, u in ok_urls.items():
        t1 = time.perf_counter()
        d = cache_file(cache_dir, u).read_bytes()
        img = Image.open(io.BytesIO(d)); img.load()
        disk_ms.append((time.perf_counter() - t1) * 1000)
    res = {
        "label": label, "sample": len(items), "ok": len(latencies), "failed": len(errors),
        "cold_wall_ms": round(wall_ms, 1), "first20_ms": round(first20 or 0, 1),
        "first_screen_sec": round((first20 or 0)/1000, 2),
        "cold_p50_ms": round(pct(latencies, .50), 1), "cold_p95_ms": round(pct(latencies, .95), 1),
        "cold_max_ms": round(max(latencies) if latencies else 0, 1),
        "cold_le_1s": sum(1 for x in latencies if x <= 1000),
        "warm_memory_hit_ms": round(mem_total_ms, 3), "warm_memory_hits": hits,
        "warm_disk_p50_ms": round(pct(disk_ms, .50), 2), "warm_disk_p95_ms": round(pct(disk_ms, .95), 2),
        "warm_disk_total_ms": round(sum(disk_ms), 1),
        "avg_kb": round(statistics.mean([cache_file(cache_dir, u).stat().st_size for u in ok_urls.values()]) / 1024, 1) if ok_urls else 0,
        "errors": errors[:5],
    }
    print(f"[{label}] {json.dumps(res, ensure_ascii=False)}", flush=True)
    return res

# ---------- 各来源取样 ----------
def sample_one():
    uid, tok, uk, hosts, image_hosts = fetch_one_bootstrap()
    pool = []
    for model in ("6", "3"):
        for date in ("2026-12-01", "2026-11-01"):
            for h in hosts[:3]:
                try:
                    r = one_request(h, "article/discovery", {
                        "model_id": model, "page": "1", "size": "100", "sort": "published_at", "published_at": date,
                    }, ukey=uk, token=tok, uid=uid)
                    items = r.get("data") or []
                    if items:
                        pool.extend(items); break
                except Exception as e:
                    print("one discovery err", h, e, file=sys.stderr)
    seen = set(); uniq = []
    for a in pool:
        if a.get("id") not in seen: seen.add(a.get("id")); uniq.append(a)
    random.shuffle(uniq)
    pick = uniq[:100]
    print(f"One discovery pool={len(uniq)} pick={len(pick)}", flush=True)
    def cands(a): return one_urls_for(a, image_hosts)
    def headers(): return {"User-Agent": UA_ONE, "Referer": "https://api.em1oifd0.com/", "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"}
    return pick, cands, headers

def sample_zone(kw):
    uid, tok, uk, hosts, image_hosts = fetch_one_bootstrap()
    pool = []; seen = set()
    # 项目 zoneArticles 4 页并发窗口；这里同样并发翻页拿 5 页 (120 条)
    with ThreadPoolExecutor(max_workers=4) as ex:
        futs = [ex.submit(one_search_with_retry, hosts, kw, p, uid, tok, uk) for p in range(1, 6)]
        for f in as_completed(futs):
            for a in f.result():
                title = (a.get("title") or "").lower()
                tags = " ".join(str(t) for t in (a.get("tags") or [])).lower()
                if kw.lower() not in title and kw.lower() not in tags: continue
                if a.get("id") not in seen: seen.add(a.get("id")); pool.append(a)
    random.shuffle(pool)
    pick = pool[:100]
    print(f"OneZone {kw} pool={len(pool)} pick={len(pick)}", flush=True)
    def cands(a): return one_urls_for(a, image_hosts)
    def headers(): return {"User-Agent": UA_ONE, "Referer": "https://api.em1oifd0.com/", "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"}
    return pick, cands, headers

def sample_javranking():
    pool = []; seen = set()
    headers = {"User-Agent": UA, "Referer": "https://javranking.cc/zh-hans/", "Accept": "text/html,application/xhtml+xml"}
    # 项目 JavSourceKind.javranking.defaultCategories 四个入口（首页 + 周榜 + 神作榜 + 探索）
    categories = [
        "https://javranking.cc/zh-hans/",
        "https://javranking.cc/zh-hans/rankings/javranking-hottest-top250-weekly/",
        "https://javranking.cc/zh-hans/most-awarded-videos/",
        "https://javranking.cc/zh-hans/explore/",
    ]
    for url in categories:
        try:
            html = http_get(url, headers, timeout=20)[0].decode("utf-8", "ignore")
        except Exception as e:
            print("jav page err", url, e, file=sys.stderr); continue
        # 项目 JavHTMLParser.parseJavRankingCards: a[data-video-card-cover] -> .cover-art img src
        for m in re.finditer(r'<a[^>]+data-video-card-cover[^>]*>[\s\S]*?<img[^>]+src="([^"]+)"', html):
            u = m.group(1)
            if u.startswith("//"): u = "https:" + u
            if u.startswith("/"): u = "https://javranking.cc" + u
            if u not in seen: seen.add(u); pool.append(u)
    # 四个入口去重后不足 100 时，用项目 JavRankingSearchStore 同款 search-index.json 前 160 条补足，
    # 保证抽测覆盖的是应用内真实可展示的 JavRanking 封面（不是站外或伪造 URL）。
    if len(pool) < 120:
        try:
            raw = http_get("https://javranking.cc/zh-hans/search-index.json", headers, timeout=45)[0]
            d = json.loads(raw)
            cols = d.get("cols") or []
            ci = cols.index("cover") if "cover" in cols else None
            for row in (d.get("videos") or [])[:160]:
                if not isinstance(row, list): continue
                if ci is None or ci >= len(row): continue
                u = row[ci]
                if u == 1:
                    # 项目 parseJavRankingIndex 同规则：cover=1 → static.javranking.cc/video/cover/<id>.webp
                    u = f"https://static.javranking.cc/video/cover/{row[0]}.webp"
                if not isinstance(u, str) or not u.startswith("http"): continue
                if u not in seen: seen.add(u); pool.append(u)
        except Exception as e:
            print("jav index err", e, file=sys.stderr)
    random.shuffle(pool)
    pick = pool[:100]
    print(f"JavRanking pool={len(pool)} pick={len(pick)}", flush=True)
    def cands(u): return [u]
    def h(): return {"User-Agent": UA, "Referer": "https://javranking.cc/zh-hans/", "Origin": "https://javranking.cc", "Accept": "image/webp,image/apng,image/*,*/*;q=0.8"}
    return pick, cands, h

def sample_huangguo():
    mirrors = ["https://fdu.zekpkeusp.cc", "https://pku.kplsifomz.cc", "https://d2f1636icqru0f.cloudfront.net", "https://hust.zekpkeusp.cc"]
    pool = []; seen = set()
    headers = {"User-Agent": UA, "Accept": "text/html"}
    import itertools
    combos = list(itertools.product(range(1, 12), range(len(mirrors))))
    combos.sort()
    for page, mi in combos:
        if len(pool) >= 110: break
        mirror = mirrors[mi]
        url = mirror + ("/newest/" if page == 1 else f"/newest/{page}/")
        try:
            h = dict(headers); h["Referer"] = mirror + "/"
            html = http_get(url, h, timeout=12)[0].decode("utf-8", "ignore")
        except Exception:
            continue
        # 只取卡片封面容器内的 data-src，避免把搜索/分页的 UI SVG（search.svg、pager-left.svg）当封面。
        for cover in re.findall(r'<div class="hg-drama-card__cover">(.*?)</div>', html, re.S):
            m = re.search(r'data-src="(https?://[^"]+)"', cover)
            if not m: continue
            u = m.group(1).replace("&amp;", "&")
            if "placeholder" in u or "/static/web/images/" in u: continue
            if "\\(&quot;|\\)" in u: continue
            if u not in seen: seen.add(u); pool.append(u)
    random.shuffle(pool)
    pick = pool[:100]
    print(f"Huangguo pool={len(pool)} pick={len(pick)}", flush=True)
    mirror_map = {"pic.qnlycc.cn": "pic.ksfwni.cn", "pic.ksfwni.cn": "pic.qnlycc.cn",
                  "pic.adjykj.com": "pic.ksfwni.cn", "pic.gwvoos.com": "pic.ksfwni.cn", "pic.hfdqcn.cn": "pic.ksfwni.cn"}
    def cands(u):
        out = []
        sp = urllib.parse.urlsplit(u)
        if sp.hostname in {"pic.hfdqcn.cn", "pic.qnlycc.cn", "pic.ksfwni.cn", "pic.adjykj.com", "pic.gwvoos.com"}:
            out.append(urllib.parse.urlunsplit(("http", sp.netloc, sp.path, sp.query, "")))
            out.append(u)
            mh = mirror_map.get(sp.hostname)
            if mh:
                out.append(urllib.parse.urlunsplit(("http", mh, sp.path, sp.query, "")))
                out.append(urllib.parse.urlunsplit(("https", mh, sp.path, sp.query, "")))
        else:
            out.append(u)
        # 去重保序
        r = []
        for x in out:
            if x not in r: r.append(x)
        return r
    def h(): return {"User-Agent": UA, "Referer": mirrors[0] + "/", "Accept": "*/*"}
    return pick, cands, h, hg_decrypt_cover

if __name__ == "__main__":
    CACHE_ROOT.mkdir(parents=True, exist_ok=True)
    out = []
    only = [x for x in os.environ.get("ONLY", "").split(",") if x]
    for label, sampler in [
        ("One 主列表", sample_one),
        ("One 专区 LTX", lambda: sample_zone("ltx")),
        ("One 专区 FC2", lambda: sample_zone("fc2")),
        ("黄果短剧", sample_huangguo),
        ("JavRanking", sample_javranking),
    ]:
        if only and not any(o in label for o in only): continue
        try:
            res = sampler()
            if len(res) == 4: items, cands, headers, dec = res
            else: items, cands, headers = res; dec = None
            safe = label.replace(" ", "_")
            out.append(run_batch(label, items, cands, headers, CACHE_ROOT / safe, decrypt_fn=dec))
        except Exception as e:
            print(f"[{label}] FATAL {e}", flush=True)
            out.append({"label": label, "fatal": str(e)})
    if only and RESULTS.exists():
        try:
            old = json.loads(RESULTS.read_text())
            by = {x.get("label"): x for x in old if x.get("label")}
            for x in out: by[x.get("label")] = x
            out = list(by.values())
        except Exception: pass
    RESULTS.write_text(json.dumps(out, ensure_ascii=False, indent=2))
    print("saved", RESULTS)
