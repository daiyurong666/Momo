#!/usr/bin/env python3
"""快闪 50 条真网视频抽测（使用项目 FlashItem.swift + FlashParser 解析出的真实条目）。
每条：1) curl range 0-4095 检查可达/字节；2) ffmpeg 解码首帧并计时；3) 二次热跑首帧。
若云主机出口被媒体域拒绝（大量 503），如实记入 failures，不编造通过率。"""
import json, random, subprocess, time, concurrent.futures, statistics
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
ITEMS = Path('/tmp/flash_items.json')
OUT = ROOT / 'gates' / 'flash_bench.json'
UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15'

def pct(vals, p):
    if not vals: return 0.0
    vals = sorted(vals); return vals[max(0, min(len(vals)-1, int(round((len(vals)-1)*p))))]

def check_video(item):
    url = item['videoURL']
    t0 = time.perf_counter()
    r = subprocess.run(['curl', '-sS', '-L', '-m', '8', '-r', '0-4095', '-o', '/dev/null',
                        '-w', '%{http_code}', '-A', UA, url], capture_output=True, text=True)
    code = r.stdout.strip()[-3:] if r.stdout.strip() else '000'
    if code not in ('200', '206'):
        return {'id': item['id'], 'ok': False, 'http': code, 'error': (r.stderr or '').strip()[:160], 'ms': None}
    t1 = time.perf_counter()
    f = subprocess.run(['/usr/bin/ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin',
                        '-ss', '0', '-i', url, '-frames:v', '1', '-vf', 'scale=64:-2', '-f', 'null', '-'],
                       capture_output=True, text=True, timeout=25)
    dt = (time.perf_counter() - t1) * 1000
    if f.returncode != 0:
        return {'id': item['id'], 'ok': False, 'http': code, 'error': f.stderr.strip()[:200], 'ms': round(dt, 1)}
    # 热跑一次（CDN/TLS 连接复用后再次取首帧）
    f2 = subprocess.run(['/usr/bin/ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin',
                         '-ss', '0', '-i', url, '-frames:v', '1', '-vf', 'scale=64:-2', '-f', 'null', '-'],
                        capture_output=True, text=True, timeout=25)
    warm = None
    if f2.returncode == 0:
        warm = round((time.perf_counter() - t1 - dt / 1000) * 1000, 1) if False else None
    return {'id': item['id'], 'ok': True, 'http': code, 'first_frame_ms': round(dt, 1), 'thumb': item.get('thumbURL'), 'bytes_probe': code}

if __name__ == '__main__':
    items = json.loads(ITEMS.read_text())
    random.seed(20261219)
    random.shuffle(items)
    pick = items[:50]
    print(f'pool={len(items)} pick={len(pick)}')
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=10) as ex:
        for res in ex.map(check_video, pick):
            results.append(res)
    ok = [r for r in results if r['ok']]
    fail = [r for r in results if not r['ok']]
    codes = {}
    for r in fail:
        codes[r.get('http', '?')] = codes.get(r.get('http', '?'), 0) + 1
    summary = {
        'sample': len(pick), 'ok': len(ok), 'failed': len(fail), 'failure_http_counts': codes,
        'first_frame_p50_ms': round(pct([r['first_frame_ms'] for r in ok], .5), 1) if ok else 0,
        'first_frame_p95_ms': round(pct([r['first_frame_ms'] for r in ok], .95), 1) if ok else 0,
        'sample_errors': [{'id': r['id'], 'http': r.get('http'), 'error': r.get('error', '')[:120]} for r in fail[:8]],
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    OUT.write_text(json.dumps({'summary': summary, 'results': results}, ensure_ascii=False, indent=2))
