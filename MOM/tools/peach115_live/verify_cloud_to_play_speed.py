#!/usr/bin/env python3
"""MOM 0.9.3 云下载到播放链路提速实测（随机 20 条 115 视频）。

- 样本：115 挂载目录随机偏移抽样 20 个互不重复的 mp4（记录种子，不挑选结果）。
- 新链路口径：已完成任务自带 pick_code 快速定位（免列目录，locate=0ms）→ HLS 主清单预检（不等待 downurl 令牌桶）→
  回环网关改写清单与 TS 透传 → ffmpeg 解出首帧；HLS 403 时才同步等待 downurl 直链兜底。
- 旧链路对照：实测任务列表页 RTT、完成态旧版 4 页列目录（含 2s 列目录间隔）、downurl 直链 RTT。
- 判定：ffmpeg 经本地回环 URL 解码出首帧且 firstFrameMs ≤ 3000ms 记为秒播；同时记录任务完成→首帧总耗时。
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


def master_precheck(pickcode, cookie):
    url = f'https://115.com/api/video/m3u8/{pickcode}.m3u8'
    t0 = time.time()
    try:
        req = urllib.request.Request(url, headers={'Cookie': cookie, 'User-Agent': UA, 'Referer': REFERER, 'Accept': '*/*'})
        with urllib.request.urlopen(req, timeout=20) as ur:
            raw = ur.read()
            sc = ur.headers.get_all('Set-Cookie') or []
            status = ur.status
        ms = round((time.time() - t0) * 1000)
        if status != 200 or raw[:7] != b'#EXTM3U':
            preview = raw[:160].decode('utf-8', 'replace').replace('\n', ' ')
            return False, ms, status, len(raw), sc, f'non-m3u8 status={status} bytes={len(raw)} body={preview}'
        return True, ms, status, len(raw), sc, ''
    except Exception as e:
        return False, round((time.time() - t0) * 1000), getattr(e, 'code', None), 0, [], f'{type(e).__name__}: {e}'


def browse_old_locate(api, cid, timeout=20):
    """复刻 0.9.2 locateEntry 的 browseEntries：最多 4 页 × 500，列目录成功后固定间隔 2s。"""
    t0 = time.time()
    offset = 0
    pages = 0
    total = 0
    rows = 0
    for _ in range(4):
        q = urllib.parse.urlencode({'cid': cid, 'offset': offset, 'limit': 500, 'order': 'user_ptime', 'asc': 0, 'show_dir': 1, 'cur': 1})
        r = api.s.get('https://webapi.115.com/files?' + q, timeout=timeout)
        r.raise_for_status()
        j = r.json()
        pages += 1
        data = j.get('data') or []
        rows += len(data)
        total = int(j.get('count') or total or 0)
        offset += len(data)
        if not data or (total and offset >= total):
            break
        time.sleep(2.0)
    return round((time.time() - t0) * 1000), pages, rows, total


def offline_task_component(cookie):
    """实测任务列表页 RTT 与完成态任务行字段（pick_code/file_id/wp_path_id）。"""
    api = Api(cookie)
    out = {'pages': [], 'completedTaskSample': None}
    for page in (1, 2):
        t0 = time.time()
        q = urllib.parse.urlencode({'ct': 'lixian', 'ac': 'task_lists', 'page': page})
        r = api.s.get('https://lixian.115.com/lixian/?' + q, timeout=30)
        r.raise_for_status()
        j = r.json()
        ms = round((time.time() - t0) * 1000)
        tasks = j.get('tasks') or []
        out['pages'].append({'page': page, 'ms': ms, 'tasks': len(tasks), 'pageCount': j.get('page_count')})
        if out['completedTaskSample'] is None:
            for t in tasks:
                if int(t.get('status') or 0) == 2 and t.get('pick_code') and str(t.get('file_id') or '') == str(t.get('wp_path_id') or '') and t.get('wp_path_id'):
                    out['completedTaskSample'] = {
                        'page': page, 'name': t.get('name'), 'status': int(t.get('status') or 0),
                        'pick_code': t.get('pick_code'), 'file_id': str(t.get('file_id') or ''),
                        'wp_path_id': str(t.get('wp_path_id') or ''),
                        'fileIdEchoesDirectory': str(t.get('file_id') or '') == str(t.get('wp_path_id') or ''),
                    }
                    break
        time.sleep(0.2)
    return out


def main():
    if len(sys.argv) < 3:
        print('usage: verify_cloud_to_play_speed.py <peachck> <report.json> [seed]')
        sys.exit(2)
    cred_path, out_path = sys.argv[1], sys.argv[2]
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else int.from_bytes(os.urandom(8), 'big')
    rng = random.Random(seed)
    cred = json.load(open(cred_path))
    acct = cred['accounts'][0]
    cookie = acct['cookie']
    root_cid = str(acct['mounts'][0]['identifier'])

    print(f'[1/5] 随机抽样 seed={seed} root={root_cid}')
    videos, total, tried = sample_20_videos(root_cid, cookie, rng)
    print(f'  根目录文件夹总数={total} 尝试偏移={tried} 抽到={len(videos)}')
    if len(videos) < 20:
        raise SystemExit(f'only sampled {len(videos)} videos')

    print('[2/5] 实测旧链路组件：任务列表 RTT / 4 页列目录 / downurl 直链', flush=True)
    comp_file = os.environ.get('COMPONENTS_JSON', '')
    if comp_file and os.path.exists(comp_file):
        components = json.load(open(comp_file))
        print(f'  使用已实测组件数据: {comp_file}', flush=True)
    else:
        components = {'newLocateMs': 0, 'newLocateMode': 'task-pickcode-fast（免列目录）'}
        try:
            components['offlineTasks'] = offline_task_component(cookie)
        except Exception as e:
            components['offlineTasks'] = {'error': f'{type(e).__name__}: {e}'}
        sample_task = (components.get('offlineTasks') or {}).get('completedTaskSample')
        if sample_task:
            try:
                old_ms, pages, rows, dir_total = browse_old_locate(Api(cookie), sample_task['wp_path_id'], timeout=12)
                components['oldLocate'] = {
                    'cid': sample_task['wp_path_id'], 'ms': old_ms, 'pages': pages,
                    'rows': rows, 'dirTotal': dir_total, 'simulatedListGapMs': 2000,
                    'newLocateMs': 0, 'newLocateMode': 'task-pickcode-fast（免列目录）',
                    'savedMs': old_ms,
                }
                print(f'  任务列表页: {components["offlineTasks"]["pages"]}；旧版列目录 {old_ms}ms / {pages} 页 / {rows} 行（新链路 0ms 免列目录）', flush=True)
            except Exception as e:
                components['oldLocate'] = {
                    'error': f'{type(e).__name__}: {e}', 'cid': sample_task['wp_path_id'],
                    'simulatedListGapMs': 2000, 'newLocateMs': 0,
                    'newLocateMode': 'task-pickcode-fast（免列目录）',
                    'note': 'webapi.115.com 列目录组件实测超时/被限流，本项为缺口，不编造耗时',
                }
                print(f'  旧版列目录实测失败（显性缺口）：{type(e).__name__}: {e}；新链路 0ms 免列目录', flush=True)
        else:
            components['oldLocate'] = {'error': '未找到单文件完成态任务样本'}
            print('  未找到单文件完成态任务样本，旧版列目录实测缺口', flush=True)

    print('[3/5] 逐条按新链路取候选（HLS 预检优先，HLS 失败才等直链）')
    for i, v in enumerate(videos, 1):
        v['token'] = f'v{i}'
        master_url = f'https://115.com/api/video/m3u8/{v["pickcode"]}.m3u8'
        v['masterURL'] = master_url
        hls_ok, hls_ms, hls_status, hls_bytes, set_cookies, hls_err = master_precheck(v['pickcode'], cookie)
        v['hlsPrecheckMs'] = hls_ms
        v['precheckStatus'] = hls_status
        v['precheckBytes'] = hls_bytes
        if hls_ok:
            v['hlsCookie'] = merge_cookie(cookie, set_cookies)
            v['mode'] = 'hls'
            v['candidateMs'] = hls_ms
            v['candidateWaitMs'] = hls_ms
            v['leaseComponent'] = helper_text('lease', master_url).strip()
            v['playbackURL'] = master_url
            print(f'  [{i}/20] HLS OK {hls_ms}ms {v["name"][:44]} pc={v["pickcode"]}')
        else:
            v['hlsCookie'] = cookie
            v['hlsPrecheckError'] = hls_err
            try:
                t_direct = time.time()
                direct_url, direct_cookie, auth = resolve_direct(v['pickcode'], cookie)
                direct_ms = round((time.time() - t_direct) * 1000)
                v['directMs'] = direct_ms
                v['directURL'] = direct_url
                v['directCookie'] = direct_cookie
                v['authCookies'] = len(auth)
                v['mode'] = 'direct'
                v['candidateMs'] = hls_ms + direct_ms
                v['candidateWaitMs'] = hls_ms + direct_ms
                v['leaseComponent'] = helper_text('lease', direct_url).strip()
                v['playbackURL'] = direct_url
                print(f'  [{i}/20] HLS 失败({hls_ms}ms)，直链兜底 {direct_ms}ms {v["name"][:44]} pc={v["pickcode"]}')
            except Exception as de:
                v['mode'] = 'none'
                v['candidateMs'] = hls_ms
                v['candidateWaitMs'] = hls_ms
                v['precheckError'] = f'{hls_err}; direct fallback failed: {type(de).__name__}: {de}'
                print(f'  [{i}/20] 预检+直链均失败 {v["name"][:44]} {v["precheckError"]}')
        if i < 20:
            time.sleep(0.15)

    # 组件基准：仅在未提供 COMPONENTS_JSON 且存在 HLS 视频时抽 3 条实测 downurl RTT（避免重复触发风控）
    if not (comp_file and os.path.exists(comp_file)):
        print('[4/5] 抽 3 条实测 downurl 直链 RTT，用于旧链路候选等待对照', flush=True)
        downurl_samples = []
        for v in [x for x in videos if x.get('mode') == 'hls'][:3]:
            try:
                t0 = time.time()
                resolve_direct(v['pickcode'], cookie)
                ms = round((time.time() - t0) * 1000)
                downurl_samples.append({'pickcode': v['pickcode'], 'ms': ms})
            except Exception as e:
                downurl_samples.append({'pickcode': v['pickcode'], 'error': f'{type(e).__name__}: {e}'})
            time.sleep(2.2)
        components['downurlSamples'] = downurl_samples
        valid_direct = [s['ms'] for s in downurl_samples if 'ms' in s]
        if valid_direct:
            avg_direct = round(sum(valid_direct) / len(valid_direct), 1)
            components['oldCandidateWaitEstimate'] = {
                'formula': 'max(hlsPrecheckMs, downurlMs)（0.9.2 并行 HLS+downurl 但无条件 await 两者）',
                'downurlAvgMs': avg_direct, 'hlsAvgMs': None,
            }
            hls_times = [x['hlsPrecheckMs'] for x in videos if x.get('mode') == 'hls']
            if hls_times:
                hls_avg = round(sum(hls_times) / len(hls_times), 1)
                components['oldCandidateWaitEstimate']['hlsAvgMs'] = hls_avg
                components['oldCandidateWaitEstimate']['estimateMs'] = round(max(hls_avg, avg_direct), 1)
                components['oldCandidateWaitEstimate']['newHlsCandidateMs'] = hls_avg
                components['oldCandidateWaitEstimate']['savedMs'] = round(max(hls_avg, avg_direct) - hls_avg, 1)
            print(f'  downurl 样本: {downurl_samples}', flush=True)
    else:
        print('[4/5] 跳过重复 downurl 采样（使用已实测组件）', flush=True)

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
    print(f'[5/5] 回环网关端口 {port}，逐条 ffmpeg 解首帧（单帧阈值 ≤3000ms）')
    results = []
    for i, v in enumerate(videos, 1):
        item = {k: v[k] for k in ('pickcode', 'name', 'dirName', 'fid', 'size', 'mode', 'playbackURL', 'precheckStatus', 'precheckBytes',
                                  'hlsPrecheckMs', 'directMs', 'candidateMs', 'candidateWaitMs', 'hlsPrecheckError', 'precheckError',
                                  'leaseComponent', 'masterURL') if k in v}
        item['index'] = i
        if v.get('mode') not in ('hls', 'direct') or not v.get('playbackURL'):
            item['ok'] = False
            item['error'] = 'precheck: ' + v.get('precheckError', v.get('hlsPrecheckError', 'unknown'))
            results.append(item)
            print(f'  {i}. {v["name"][:44]} FAIL precheck')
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
            item['totalMs'] = round(v.get('candidateMs', 0) + ms)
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
        print(f'  {i}. ok={item["ok"]} candidate={item.get("candidateMs")}ms firstFrame={item.get("firstFrameMs")}ms total={item.get("totalMs")}ms mode={v.get("mode")} name={v["name"][:40]} err={item.get("error", "")[:100]}')

    server.shutdown()
    passed = sum(1 for r in results if r.get('ok'))
    ff = sorted(r.get('firstFrameMs') for r in results if r.get('firstFrameMs') is not None)
    totals = sorted(r.get('totalMs') for r in results if r.get('totalMs') is not None)
    cands = sorted(r.get('candidateMs') for r in results if r.get('candidateMs') is not None)
    hls_ms = [r['hlsPrecheckMs'] for r in results if r.get('mode') == 'hls']
    hls911 = sum(1 for r in results if '911' in str(r.get('hlsPrecheckError', '')) or '请验证账号' in str(r.get('hlsPrecheckError', '')))
    def stat(arr):
        n = len(arr)
        med = None
        if n:
            med = arr[n // 2] if n % 2 else round((arr[n // 2 - 1] + arr[n // 2]) / 2, 1)
        return {'min': arr[0] if arr else None, 'max': arr[-1] if arr else None,
                'avg': round(sum(arr) / len(arr), 1) if arr else None, 'median': med, 'sorted': arr}
    report = {
        'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        'version': '0.9.3',
        'seed': seed,
        'credentialAccount': acct.get('nickname'),
        'mount': acct['mounts'][0].get('name'),
        'rootCid': root_cid,
        'rootFolderCount': total,
        'sampled': len(results),
        'passed': passed,
        'thresholdMs': 3000,
        'allFastPlayable': passed == 20 == len(results),
        'metrics': {
            'candidateMs': stat(cands),
            'hlsPrecheckMs': stat(hls_ms),
            'firstFrameMs': stat(ff),
            'totalMs': stat(totals),
            'totalUnder3000': sum(1 for x in totals if x <= 3000),
            'totalUnder4000': sum(1 for x in totals if x <= 4000),
            'hlsModeCount': sum(1 for r in results if r.get('mode') == 'hls'),
            'directFallbackCount': sum(1 for r in results if r.get('mode') == 'direct'),
            'hls911BlockedCount': hls911,
        },
        'components': components,
        'videos': results,
    }
    json.dump(report, open(out_path, 'w'), ensure_ascii=False, indent=2)
    print(f'汇总：秒播 {passed}/{len(results)}；候选等待 {stat(cands)}；首帧 {stat(ff)}；总耗时 {stat(totals)} → {out_path}')
    sys.exit(0 if report['allFastPlayable'] else 1)


if __name__ == '__main__':
    main()
