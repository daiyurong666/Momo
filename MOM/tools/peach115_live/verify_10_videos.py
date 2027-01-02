#!/usr/bin/env python3
"""用 .peachck 登录凭证 + 本项目签名源码（Peach115Signer）/网关策略实测 115 云播。

流程：列目录抽 10 个视频 -> 项目签名源码编码 downurl -> 解码取 url/auth_cookie
-> 起本地回环网关（同 PeachPlaybackGateway 的 115 原始回源头与 video/mp4 纠正）
-> ffprobe 读取流信息 + ffmpeg 解码首段，全部通过才视为可播放。
"""
import base64, json, os, re, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
SIGNER = os.environ.get('SIGNER_CLI', '/tmp/swifttest/signer_cli')
SIGNER_ENV = dict(os.environ, LD_LIBRARY_PATH='/tmp/swifttest' + (':' + os.environ['LD_LIBRARY_PATH'] if os.environ.get('LD_LIBRARY_PATH') else ''))
UA = 'Mozilla/5.0 115Browser/27.0.5.7'
REFERER = 'https://115.com/'


def run_signer(*args):
    out = subprocess.check_output([SIGNER, *args], env=SIGNER_ENV)
    return out


def encode_pickcode(pc):
    out = run_signer('encode', pc).decode().splitlines()
    return out[0], base64.b64decode(out[1])


def decode_payload(encoded, key):
    return run_signer('decode', encoded, base64.b64encode(key).decode())


def api_get(url, cookie):
    req = urllib.request.Request(url, headers={'Cookie': cookie, 'User-Agent': UA, 'Referer': REFERER})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read())


def browse(cid, cookie, limit=100, offset=0):
    q = urllib.parse.urlencode({'cid': cid, 'offset': offset, 'limit': limit, 'order': 'user_ptime', 'asc': 0, 'show_dir': 1, 'cur': 1})
    return api_get('https://webapi.115.com/files?' + q, cookie)


def collect_10_videos(root_cid, cookie):
    videos = []
    offset = 0
    while len(videos) < 10:
        j = browse(root_cid, cookie, limit=100, offset=offset)
        data = j.get('data') or []
        for it in data:
            if len(videos) >= 10: break
            if it.get('fid') is not None: continue
            try:
                sub = browse(it['cid'], cookie, limit=50)
            except Exception:
                continue
            for f in (sub.get('data') or []):
                name = f.get('n') or ''
                if f.get('fid') and name.lower().endswith('.mp4') and f.get('pc'):
                    videos.append({'dir': it['cid'], 'dirName': it.get('n') or '', 'fid': str(f.get('fid')),
                                   'pickcode': f['pc'], 'name': name, 'size': int(f.get('s') or 0)})
                    if len(videos) >= 10: break
        offset += len(data)
        if not data or offset >= int(j.get('count') or 0): break
    return videos


def collect_auth_cookies(obj):
    out = {}
    def walk(x, depth=0):
        if depth > 8: return
        if isinstance(x, list):
            for v in x: walk(v, depth + 1)
        elif isinstance(x, dict):
            ac = x.get('auth_cookie')
            if isinstance(ac, dict) and ac.get('name') and ac.get('value'):
                out[str(ac['name'])] = str(ac['value'])
            for k, v in x.items():
                if k != 'auth_cookie': walk(v, depth + 1)
    walk(obj)
    return out


def find_url_and_auth(obj):
    url = None
    def walk(x, depth=0):
        nonlocal url
        if depth > 8 or url: return
        if isinstance(x, list):
            for v in x: walk(v, depth + 1)
        elif isinstance(x, dict):
            if isinstance(x.get('url'), str) and x['url'].startswith('https://'):
                url = x['url']; return
            for k in ('url', 'download_url', 'downloadUrl', 'file_url', 'fileUrl', 'video_url', 'videoUrl', 'play_url', 'playUrl'):
                v = x.get(k)
                if isinstance(v, str) and v.startswith('https://') and 'auth_cookie' in x:
                    url = v; return
            for v in x.values(): walk(v, depth + 1)
    walk(obj)
    return url, collect_auth_cookies(obj)


def resolve(pc, base_cookie, retries=2):
    encoded, key = encode_pickcode(pc)
    form = urllib.parse.urlencode({'data': encoded}).encode()
    url = 'https://proapi.115.com/app/chrome/downurl?t=' + str(int(time.time()))
    req = urllib.request.Request(url, data=form, headers={
        'Cookie': base_cookie, 'User-Agent': UA, 'Accept': 'application/json;charset=UTF-8',
        'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8', 'Referer': REFERER,
    })
    for attempt in range(retries + 2):
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read(); status = resp.status; headers = dict(resp.headers.items())
            break
        except urllib.error.HTTPError as e:
            if e.code in (405, 429) and attempt < retries + 1:
                time.sleep(2.0 + attempt * 2); continue
            raise
        except Exception:
            if attempt < retries + 1:
                time.sleep(1.5 + attempt * 1.5); continue
            raise
    j = json.loads(raw)
    if not j.get('state') or not isinstance(j.get('data'), str):
        raise RuntimeError('downurl state=false: ' + raw[:300].decode('utf-8', 'replace'))
    decoded = decode_payload(j['data'], key)
    obj = json.loads(decoded)
    # downurl 响应 key 为 fid，其次 pickcode 兜底
    entry = obj.get(pc)
    if entry is None:
        for v in obj.values():
            if isinstance(v, dict) and (v.get('pick_code') == pc or True):
                entry = v; break
    if entry is None: entry = obj
    url, auth = find_url_and_auth(entry)
    if not url:
        # 有些字段把 auth_cookie 放在外层 url 对象，兜底全量搜索
        url, auth = find_url_and_auth(obj)
    if not url:
        raise RuntimeError('no https url in decoded payload keys=' + ','.join(obj.keys()))
    # 与项目 Peach115Signer.playbackCookie 对齐：base + auth_cookie（同名覆盖）
    pairs = []
    for part in base_cookie.split(';'):
        if '=' not in part: continue
        n, v = part.split('=', 1); pairs.append((n.strip(), v.strip()))
    d = {}
    order = []
    for n, v in pairs:
        if n not in d: order.append(n)
        d[n] = v
    for n, v in auth.items():
        if n not in d: order.append(n)
        d[n] = v
    playback_cookie = '; '.join(f'{n}={d[n]}' for n in order)
    return {'url': url, 'auth': auth, 'playbackCookie': playback_cookie, 'httpStatus': status, 'rawContentType': None}


class Gateway(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    videos = {}
    stats = {}
    lock = threading.Lock()

    def log_message(self, fmt, *args):
        pass

    def do_HEAD(self):
        self.handle_req(head=True)

    def do_GET(self):
        self.handle_req(head=False)

    def handle_req(self, head):
        token = self.path.split('?', 1)[0].strip('/')
        v = self.videos.get(token)
        if not v:
            self.send_error(404); return
        range_hdr = self.headers.get('Range') or ('bytes=0-1' if head else None)
        headers = {'User-Agent': UA, 'Referer': REFERER, 'Cookie': v['playbackCookie'],
                   'Accept': '*/*', 'Accept-Encoding': 'identity', 'Connection': 'close'}
        if range_hdr: headers['Range'] = range_hdr
        req = urllib.request.Request(v['url'], headers=headers)
        try:
            up = urllib.request.urlopen(req, timeout=45)
        except urllib.error.HTTPError as e:
            body = e.read()[:300]
            with self.lock:
                st = self.stats.setdefault(token, {'statuses': [], 'bytes': 0, 'requests': 0})
                st['statuses'].append(e.code); st['requests'] += 1
            self.send_response(e.code)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Connection', 'close')
            self.end_headers()
            if not head: self.wfile.write(body)
            return
        status = up.status
        up_headers = {k.lower(): v for k, v in up.headers.items()}
        raw_ct = up_headers.get('content-type', '')
        cl = up_headers.get('content-length')
        cr = up_headers.get('content-range')
        total = cl
        if head:
            status_out = 200
            if cr and '/' in cr:
                total = cr.rsplit('/', 1)[1]
            out_headers = {'Content-Type': 'video/mp4', 'Content-Length': total, 'Accept-Ranges': 'bytes', 'Connection': 'close'}
            self.send_response(status_out)
            for k, vv in out_headers.items(): self.send_header(k, vv)
            self.end_headers()
            up.close()
            with self.lock:
                st = self.stats.setdefault(token, {'statuses': [], 'bytes': 0, 'requests': 0})
                st['statuses'].append(status); st['requests'] += 1; st['upstreamType'] = raw_ct
            return
        self.send_response(status)
        # 按项目修复后的策略：上游 application/octet-stream 纠正为 video/mp4
        ct = 'video/mp4' if (not raw_ct or raw_ct == 'application/octet-stream') else raw_ct
        self.send_header('Content-Type', ct)
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Connection', 'close')
        if cl is not None: self.send_header('Content-Length', cl)
        if cr: self.send_header('Content-Range', cr)
        self.end_headers()
        sent = 0
        try:
            while True:
                chunk = up.read(64 * 1024)
                if not chunk: break
                self.wfile.write(chunk); sent += len(chunk)
                if sent > 24 * 1024 * 1024: break  # 校验用，避免整部 40GB 下载
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            up.close()
        with self.lock:
            st = self.stats.setdefault(token, {'statuses': [], 'bytes': 0, 'requests': 0})
            st['statuses'].append(status); st['bytes'] += sent; st['requests'] += 1; st['upstreamType'] = raw_ct


def ffprobe_url(url):
    p = subprocess.run(['ffprobe', '-v', 'error', '-show_entries',
                        'format=duration,size,format_name:stream=index,codec_type,codec_name,width,height',
                        '-of', 'json', url], capture_output=True, text=True, timeout=90)
    return p.returncode, p.stdout, p.stderr[-500:]


def ffmpeg_decode(url, seek):
    p = subprocess.run(['ffmpeg', '-v', 'error', '-ss', str(seek), '-i', url, '-t', '1.0', '-f', 'null', '-'],
                       capture_output=True, text=True, timeout=90)
    return p.returncode, p.stderr[-500:]


def main():
    cred_path = sys.argv[1]
    out_path = sys.argv[2]
    cred = json.load(open(cred_path))
    acct = cred['accounts'][0]
    cookie = acct['cookie']
    root_cid = acct['mounts'][0]['identifier']
    print('[1/4] 抽取视频列表...')
    videos = collect_10_videos(root_cid, cookie)
    print('  抽到', len(videos), '个 mp4')
    results = []
    gateway = Gateway
    gateway.videos = {}
    for i, v in enumerate(videos, 1):
        token = f'v{i}'
        print(f'[2/4] {i}/10 downurl {v["name"]} pc={v["pickcode"]} size={v["size"]}')
        try:
            r = resolve(v['pickcode'], cookie)
            v.update(r)
            gateway.videos[token] = v
            v['token'] = token
            print(f'    downurl OK authCookies={len(r["auth"])} cookieLen={len(r["playbackCookie"])} pairs={r["playbackCookie"].count(";")+1}')
        except Exception as e:
            v['error'] = str(e)
            print('    downurl FAIL', e)
        time.sleep(0.8)
    server = ThreadingHTTPServer(('127.0.0.1', 0), Gateway)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print('[3/4] 本地回环网关端口', port, '逐条 ffprobe + ffmpeg 解码')
    for i, v in enumerate(videos, 1):
        item = {'index': i, 'name': v['name'], 'dirName': v['dirName'], 'fid': v['fid'], 'pickcode': v['pickcode'], 'size': v['size']}
        if 'error' in v:
            item['ok'] = False; item['error'] = v['error']; results.append(item); continue
        url = f'http://127.0.0.1:{port}/{v["token"]}'
        rc, out, err = ffprobe_url(url)
        item['ffprobeReturn'] = rc
        if rc == 0:
            try:
                pj = json.loads(out)
                streams = pj.get('streams') or []
                fm = pj.get('format') or {}
                vstream = next((s for s in streams if s.get('codec_type') == 'video'), None)
                astream = next((s for s in streams if s.get('codec_type') == 'audio'), None)
                item['duration'] = fm.get('duration'); item['format'] = fm.get('format_name')
                item['videoCodec'] = (vstream or {}).get('codec_name'); item['width'] = (vstream or {}).get('width'); item['height'] = (vstream or {}).get('height')
                item['audioCodec'] = (astream or {}).get('codec_name')
                item['hasVideo'] = vstream is not None
            except Exception as e:
                item['probeParseError'] = str(e)
        else:
            item['ffprobeErr'] = err
        if item.get('hasVideo') and rc == 0:
            drc, derr = ffmpeg_decode(url, 3)
            item['ffmpegReturn'] = drc
            if drc != 0: item['ffmpegErr'] = derr
            item['ok'] = drc == 0
        else:
            item['ok'] = False
        st = Gateway.stats.get(v['token'], {})
        item['gatewayRequests'] = st.get('requests'); item['gatewayStatuses'] = st.get('statuses'); item['gatewayBytes'] = st.get('bytes'); item['upstreamContentType'] = st.get('upstreamType')
        item['authCookies'] = len(v.get('auth') or {}); item['playbackCookieLen'] = len(v.get('playbackCookie') or '')
        print(f'  {i}. {v["name"]}: ok={item["ok"]} ffprobe={rc} dur={item.get("duration")} {item.get("width")}x{item.get("height")} v={item.get("videoCodec")} a={item.get("audioCodec")} statuses={item.get("gatewayStatuses")} bytes={item.get("gatewayBytes")} rawCT={item.get("upstreamContentType")}')
        results.append(item)
    server.shutdown()
    passed = sum(1 for r in results if r.get('ok'))
    report = {'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), 'credentialAccount': acct.get('nickname'),
              'mount': acct['mounts'][0].get('name'), 'rootCid': root_cid, 'total': len(results), 'playable': passed,
              'allPlayable': passed == 10 == len(results), 'videos': results}
    json.dump(report, open(out_path, 'w'), ensure_ascii=False, indent=2)
    print(f'[4/4] 汇总：可播放 {passed}/{len(results)}，报告 {out_path}')
    sys.exit(0 if report['allPlayable'] else 1)


if __name__ == '__main__':
    main()
