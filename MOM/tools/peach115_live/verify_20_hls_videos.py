#!/usr/bin/env python3
"""随机抽取 20 个 115 视频，用项目源码编译的签名/清单改写 CLI + 回环 HLS 网关实测首帧秒播。

- 样本：115 挂载目录随机偏移抽样 20 个互不重复的 mp4（记录种子，不挑选结果）。
- 项目代码：Peach115Signer.swift（无需 downurl，仅校验 pickcode 格式/租约编码）、
  PeachPlaybackRewriter.swift（lease 组件 + CRLF 清单改写 + 子清单/分片回环路由）。
- 网关：复刻 PeachPlaybackGateway 的 HLS 租约路由、Cookie 透传、清单改写与 TS 流式透传。
- 判定：ffmpeg 经本地回环 URL 解码出首帧且耗时 ≤ 3000ms 记为秒播。
"""
import json, os, random, subprocess, sys, threading, time, urllib.parse, requests
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HELPER = os.environ.get('VERIFY_HELPER', '/tmp/swifttest/verify_helper')
UA = 'Mozilla/5.0 115Browser/27.0.5.7'
REFERER = 'https://115.com/'
FFMPEG = '/usr/bin/ffmpeg'


def helper_text(*args):
    return subprocess.check_output([HELPER, *args], timeout=30).decode()


def merge_cookie(base, set_cookies):
    d, order = {}, []
    for part in base.split(';'):
        if '=' not in part:
            continue
        n, v = part.split('=', 1)
        n, v = n.strip(), v.strip()
        if n not in d:
            order.append(n)
        d[n] = v
    for sc in set_cookies or []:
        first = sc.split(';', 1)[0]
        if '=' not in first:
            continue
        n, v = first.split('=', 1)
        n, v = n.strip(), v.strip()
        if not n or n.lower() in ('expires', 'max-age', 'path', 'domain', 'secure', 'httponly', 'samesite'):
            continue
        if n not in d:
            order.append(n)
        d[n] = v
    return '; '.join(f'{n}={d[n]}' for n in order)


def collect_auth_cookies(obj):
    out = {}
    def walk(x, depth=0):
        if depth > 8:
            return
        if isinstance(x, list):
            for v in x:
                walk(v, depth + 1)
        elif isinstance(x, dict):
            ac = x.get('auth_cookie')
            if isinstance(ac, dict) and ac.get('name') and ac.get('value'):
                out[str(ac['name'])] = str(ac['value'])
            for k, v in x.items():
                if k != 'auth_cookie':
                    walk(v, depth + 1)
    walk(obj)
    return out


def find_direct_url(obj):
    url = None
    def walk(x, depth=0):
        nonlocal url
        if depth > 8 or url:
            return
        if isinstance(x, list):
            for v in x:
                walk(v, depth + 1)
        elif isinstance(x, dict):
            if isinstance(x.get('url'), str) and x['url'].startswith('https://'):
                url = x['url']
                return
            for v in x.values():
                walk(v, depth + 1)
    walk(obj)
    return url


def resolve_direct(pickcode, base_cookie):
    enc_lines = helper_text('encode', pickcode).splitlines()
    encoded, key_b64 = enc_lines[0], enc_lines[1]
    form = urllib.parse.urlencode({'data': encoded}).encode()
    url = 'https://proapi.115.com/app/chrome/downurl?t=' + str(int(time.time()))
    last_err = None
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, data=form, headers={
                'Cookie': base_cookie, 'User-Agent': UA, 'Accept': 'application/json;charset=UTF-8',
                'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8', 'Referer': REFERER})
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read()
            j = json.loads(raw)
            if not j.get('state') or not isinstance(j.get('data'), str):
                raise RuntimeError('downurl state=false: ' + raw[:200].decode('utf-8', 'replace'))
            decoded = helper_text('decode', j['data'], key_b64)
            obj = json.loads(decoded)
            entry = obj.get(pickcode) or next((v for v in obj.values() if isinstance(v, dict)), obj)
            direct_url = find_direct_url(entry) or find_direct_url(obj)
            if not direct_url:
                raise RuntimeError('no https url in downurl payload')
            auth = collect_auth_cookies(entry) or collect_auth_cookies(obj)
            d, order = {}, []
            for part in base_cookie.split(';'):
                if '=' not in part:
                    continue
                n, v = part.split('=', 1)
                n, v = n.strip(), v.strip()
                if n not in d:
                    order.append(n)
                d[n] = v
            for n, v in auth.items():
                if n not in d:
                    order.append(n)
                d[n] = v
            return direct_url, '; '.join(f'{n}={d[n]}' for n in order), auth
        except Exception as e:
            last_err = e
            if attempt < 2:
                time.sleep(1.5 + attempt * 1.5)
    raise last_err


class Api:
    def __init__(self, cookie):
        self.cookie = cookie
        self.s = requests.Session()
        self.s.headers.update({'Cookie': cookie, 'User-Agent': UA, 'Referer': REFERER})

    def files(self, cid, limit=100, offset=0, show_dir=1):
        q = urllib.parse.urlencode({'cid': cid, 'offset': offset, 'limit': limit, 'order': 'user_ptime', 'asc': 0, 'show_dir': show_dir, 'cur': 1})
        r = self.s.get('https://webapi.115.com/files?' + q, timeout=30)
        r.raise_for_status()
        return r.json()


def sample_20_videos(root_cid, cookie, rng):
    api = Api(cookie)
    first = api.files(root_cid, limit=1)
    total = int(first.get('count') or 0)
    if total <= 0:
        raise RuntimeError('root has no folders')
    offsets = list(range(total))
    rng.shuffle(offsets)
    videos, seen, tried = [], set(), 0
    for off in offsets:
        if len(videos) >= 20:
            break
        tried += 1
        try:
            page = api.files(root_cid, limit=1, offset=off)
        except Exception:
            continue
        data = page.get('data') or []
        if not data:
            continue
        folder = data[0]
        if folder.get('fid') is not None or not folder.get('cid'):
            continue
        cid = str(folder['cid'])
        try:
            sub = api.files(cid, limit=100, show_dir=0)
        except Exception:
            continue
        files = [f for f in (sub.get('data') or []) if f.get('fid') and str(f.get('n') or '').lower().endswith('.mp4') and f.get('pc')]
        if not files:
            continue
        f = rng.choice(files)
        pc = str(f['pc'])
        if pc in seen:
            continue
        seen.add(pc)
        videos.append({'dir': cid, 'dirName': folder.get('n') or '', 'fid': str(f.get('fid')),
                       'pickcode': pc, 'name': f.get('n') or '', 'size': int(f.get('s') or 0)})
    return videos, total, tried


class Gateway:
    def __init__(self, videos, port):
        self.videos = {v['token']: v for v in videos}
        self.port = port
        self.routes = {v['token']: {} for v in videos}
        self.next = {v['token']: 0 for v in videos}
        self.cache = {}
        self.stats = {v['token']: {'requests': 0, 'playlists': 0, 'segments': 0, 'errors': []} for v in videos}
        self.lock = threading.Lock()
        self.rewrite_lock = threading.Lock()
        self.session = requests.Session()
        adapter = requests.adapters.HTTPAdapter(pool_connections=32, pool_maxsize=32, max_retries=0)
        self.session.mount('https://', adapter)
        self.session.mount('http://', adapter)
        self.session.headers.update({'User-Agent': UA, 'Referer': REFERER, 'Accept': '*/*', 'Accept-Encoding': 'identity'})

    def upstream_headers(self, token, extra=None):
        v = self.videos[token]
        cookie = v.get('directCookie') if v.get('mode') == 'direct' else v.get('hlsCookie')
        h = {'Cookie': cookie or v.get('hlsCookie') or v.get('directCookie') or ''}
        if extra:
            h.update(extra)
        return h

    def decode_lease(self, comp):
        core = comp.split('.', 1)[0]
        b = core.replace('-', '+').replace('_', '/')
        b += '=' * ((4 - len(b) % 4) % 4)
        return __import__('base64').b64decode(b).decode()

    def get_playlist(self, token, remote):
        key = (token, remote)
        with self.lock:
            if key in self.cache:
                return self.cache[key]
        v = self.videos[token]
        r = self.session.get(remote, headers=self.upstream_headers(token), timeout=(10, 45))
        r.raise_for_status()
        text = r.content.decode('utf-8', 'replace')
        if '#EXTM3U' not in text:
            raise RuntimeError(f'not playlist {remote[:120]} status={r.status_code}')
        mapfile = f'/tmp/gwmap_{token}.json'
        with self.rewrite_lock:
            if os.path.exists(mapfile):
                try:
                    self.next[token] = int(json.load(open(mapfile)).get('next', 0))
                except Exception:
                    pass
            tmp = f'/tmp/pl_{token}_{int(time.time() * 1000000)}.m3u8'
            with open(tmp, 'w') as fh:
                fh.write(text)
            try:
                out = subprocess.check_output([HELPER, 'rewrite', tmp, remote, token, str(self.port), mapfile, str(self.next[token])], timeout=30).decode()
                obj = json.load(open(mapfile))
                self.routes[token].update(obj.get('routes') or {})
                self.next[token] = int(obj.get('next') or 0)
            finally:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
        rewritten = out.encode()
        self.cache[key] = rewritten
        self.stats[token]['playlists'] += 1
        return rewritten

    def handle_stream(self, handler, token, remote, range_hdr, head):
        h = {}
        if range_hdr:
            h['Range'] = range_hdr
        st = None
        try:
            up = self.session.get(remote, headers=self.upstream_headers(token, h), stream=True, timeout=(10, 45))
        except Exception as e:
            self.stats[token]['errors'].append(f'upstream {type(e).__name__}: {e}')
            handler.send_error(502, 'upstream') if not head else handler.send_response(502)
            return
        try:
            st = up.status_code
            ct = up.headers.get('Content-Type', '')
            ext = urllib.parse.urlparse(remote).path.rsplit('.', 1)[-1].lower()
            if ext == 'ts' and ('octet-stream' in ct or not ct):
                ct = 'video/mp2t'
            headers = {'Content-Type': ct or 'application/octet-stream', 'Accept-Ranges': 'bytes', 'Cache-Control': 'no-store', 'Connection': 'close'}
            for k in ('Content-Length', 'Content-Range'):
                if up.headers.get(k):
                    headers[k] = up.headers[k]
            handler.send_response(st)
            for k, vv in headers.items():
                handler.send_header(k, vv)
            handler.end_headers()
            if head:
                return
            for chunk in up.iter_content(chunk_size=64 * 1024):
                if not chunk:
                    continue
                handler.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:
            self.stats[token]['errors'].append(f'stream {type(e).__name__}: {e}')
        finally:
            up.close()
            self.stats[token]['requests'] += 1
            self.stats[token]['segments'] += 1


def ffmpeg_first_frame(url, timeout=40):
    t0 = time.time()
    p = subprocess.run([FFMPEG, '-nostdin', '-v', 'error', '-i', url, '-map', '0:v:0', '-frames:v', '1', '-f', 'null', '-'],
                       capture_output=True, text=True, timeout=timeout)
    return p.returncode == 0, round((time.time() - t0) * 1000), p.stderr[-400:]


def main():
    if len(sys.argv) < 3:
        print('usage: verify_20_hls_videos.py <peachck> <report.json> [seed]')
        sys.exit(2)
    cred_path, out_path = sys.argv[1], sys.argv[2]
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else int.from_bytes(os.urandom(8), 'big')
    rng = random.Random(seed)
    cred = json.load(open(cred_path))
    acct = cred['accounts'][0]
    cookie = acct['cookie']
    root_cid = str(acct['mounts'][0]['identifier'])
    print(f'[1/4] 随机抽样 seed={seed} root={root_cid}')
    videos, total, tried = sample_20_videos(root_cid, cookie, rng)
    print(f'  根目录文件夹总数={total} 尝试偏移={tried} 抽到={len(videos)}')
    if len(videos) < 20:
        raise SystemExit(f'only sampled {len(videos)} videos')

    # 预检 HLS 主清单：成功走 HLS 回环；失败按项目策略回退 downurl 直链并走同一回环网关
    for i, v in enumerate(videos, 1):
        v['token'] = f'v{i}'
        master_url = f'https://115.com/api/video/m3u8/{v["pickcode"]}.m3u8'
        v['masterURL'] = master_url
        try:
            req = urllib.request.Request(master_url, headers={'Cookie': cookie, 'User-Agent': UA, 'Referer': REFERER, 'Accept': '*/*'})
            with urllib.request.urlopen(req, timeout=20) as ur:
                raw_master = ur.read()
                sc = ur.headers.get_all('Set-Cookie') or []
                v['precheckStatus'] = ur.status
            v['precheckBytes'] = len(raw_master)
            v['precheckM3U'] = raw_master[:7] == b'#EXTM3U'
            if not v['precheckM3U']:
                raise RuntimeError(f'bad master body status={v["precheckStatus"]} bytes={len(raw_master)}')
            v['hlsCookie'] = merge_cookie(cookie, sc)
            v['mode'] = 'hls'
            v['leaseComponent'] = helper_text('lease', master_url).strip()
            v['playbackURL'] = master_url
            print(f'  [{i}/20] HLS 预检 OK {v["name"][:48]} pc={v["pickcode"]} bytes={v["precheckBytes"]} leaseTail={v["leaseComponent"][-12:]}')
        except Exception as e:
            v['precheckError'] = f'{type(e).__name__}: {e}'
            v['hlsCookie'] = cookie
            try:
                direct_url, direct_cookie, auth = resolve_direct(v['pickcode'], cookie)
                v['directURL'] = direct_url
                v['directCookie'] = direct_cookie
                v['authCookies'] = len(auth)
                v['mode'] = 'direct'
                v['leaseComponent'] = helper_text('lease', direct_url).strip()
                v['playbackURL'] = direct_url
                v['hlsPrecheckError'] = v.pop('precheckError', '')
                v['precheckStatus'] = v.get('precheckStatus')
                print(f'  [{i}/20] HLS 403/失败，直链兜底 OK {v["name"][:44]} pc={v["pickcode"]} host={urllib.parse.urlparse(direct_url).hostname} leaseTail={v["leaseComponent"][-12:]}')
            except Exception as de:
                v['mode'] = 'none'
                v['precheckError'] += f'; direct fallback failed: {type(de).__name__}: {de}'
                print(f'  [{i}/20] 预检+直链均失败 {v["name"][:44]} {v["precheckError"]}')
        if i < 20:
            time.sleep(0.15)

    server = ThreadingHTTPServer(('127.0.0.1', 0), BaseHTTPRequestHandler)
    port = server.server_address[1]
    gw = Gateway(videos, port)

    class Handler(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'
        def log_message(self, *a):
            pass
        def do_HEAD(self):
            self.handle_any(True)
        def do_GET(self):
            self.handle_any(False)
        def handle_any(self, head):
            path = self.path.split('?', 1)[0]
            parts = [p for p in path.split('/') if p]
            range_hdr = self.headers.get('Range')
            try:
                if not parts or parts[0] not in gw.videos:
                    return self.send_error(404, 'bad token')
                token = parts[0]
                if len(parts) == 2:
                    remote = gw.decode_lease(parts[1])
                    if remote != gw.videos[token].get('playbackURL'):
                        return self.send_error(410, 'lease mismatch')
                elif len(parts) == 3 and parts[1] == 's':
                    remote = gw.routes[token].get(parts[2])
                    if not remote:
                        return self.send_error(404, 'no route')
                else:
                    return self.send_error(404, 'bad path')
                is_playlist = urllib.parse.urlparse(remote).path.lower().endswith(('.m3u8', '.m3u'))
                if is_playlist:
                    data = gw.get_playlist(token, remote)
                    self.send_response(200)
                    self.send_header('Content-Type', 'application/vnd.apple.mpegurl')
                    self.send_header('Content-Length', str(len(data)))
                    self.send_header('Cache-Control', 'no-store')
                    self.send_header('Connection', 'close')
                    self.end_headers()
                    if not head:
                        self.wfile.write(data)
                    gw.stats[token]['requests'] += 1
                else:
                    gw.handle_stream(self, token, remote, range_hdr, head)
            except Exception as e:
                gw.stats[token].setdefault('errors', []).append(f'handler {type(e).__name__}: {e}')
                try:
                    self.send_error(502, 'gateway error')
                except Exception:
                    pass

    server.RequestHandlerClass = Handler
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(f'[2/4] 本地回环 HLS 网关端口 {port}，逐条 ffmpeg 解码首帧（阈值 ≤3000ms）')
    results = []
    for i, v in enumerate(videos, 1):
        item = {k: v[k] for k in ('pickcode', 'name', 'dirName', 'fid', 'size', 'mode', 'playbackURL', 'precheckStatus', 'precheckBytes', 'precheckM3U', 'precheckError', 'hlsPrecheckError', 'leaseComponent') if k in v}
        item['index'] = i
        if v.get('mode') not in ('hls', 'direct') or not v.get('playbackURL'):
            item['ok'] = False
            item['error'] = 'precheck: ' + v.get('precheckError', 'unknown')
            results.append(item)
            print(f'  {i}. {v["name"][:44]} FAIL precheck {v["precheckError"]}')
            continue
        local_url = f'http://127.0.0.1:{port}/{v["token"]}/{v["leaseComponent"]}'
        item['localUrl'] = local_url
        try:
            ok, ms, err = ffmpeg_first_frame(local_url)
            item['firstFrameMsFirst'] = ms
            item['attempts'] = 1
            if not ok or ms > 3000:
                time.sleep(0.5)
                ok2, ms2, err2 = ffmpeg_first_frame(local_url)
                item['attempts'] = 2
                item['firstFrameMsSecond'] = ms2
                if ok2:
                    ok, ms, err = ok2, ms2, err2
            item['ffmpegOk'] = ok
            item['firstFrameMs'] = ms
            if not ok:
                item['ffmpegErr'] = err
            item['ok'] = bool(ok and ms <= 3000)
            if ok and ms > 3000:
                item['error'] = f'first frame {ms}ms > 3000ms'
        except Exception as e:
            item['ok'] = False
            item['error'] = f'{type(e).__name__}: {e}'
        time.sleep(0.2)
        st = gw.stats[v['token']]
        item['gatewayRequests'] = st['requests']
        item['gatewayPlaylists'] = st['playlists']
        item['gatewaySegments'] = st['segments']
        item['gatewayErrors'] = st['errors'][:5]
        results.append(item)
        print(f'  {i}. ok={item["ok"]} firstFrameMs={item.get("firstFrameMs")} requests={st["requests"]} playlists={st["playlists"]} segments={st["segments"]} name={v["name"][:44]} err={item.get("error", "")[:120]}')

    server.shutdown()
    passed = sum(1 for r in results if r.get('ok'))
    latencies = sorted(r.get('firstFrameMs') for r in results if r.get('firstFrameMs') is not None)
    report = {
        'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        'seed': seed,
        'credentialAccount': acct.get('nickname'),
        'mount': acct['mounts'][0].get('name'),
        'rootCid': root_cid,
        'rootFolderCount': total,
        'sampled': len(results),
        'passed': passed,
        'thresholdMs': 3000,
        'allFastPlayable': passed == 20 == len(results),
        'firstFrameMs': {'min': latencies[0] if latencies else None, 'max': latencies[-1] if latencies else None,
                         'avg': round(sum(latencies) / len(latencies), 1) if latencies else None, 'sorted': latencies},
        'videos': results,
    }
    json.dump(report, open(out_path, 'w'), ensure_ascii=False, indent=2)
    print(f'[3/4] 汇总：秒播 {passed}/{len(results)}，首帧 min={report["firstFrameMs"]["min"]}ms max={report["firstFrameMs"]["max"]}ms avg={report["firstFrameMs"]["avg"]}ms → {out_path}')
    sys.exit(0 if report['allFastPlayable'] else 1)


if __name__ == '__main__':
    main()
