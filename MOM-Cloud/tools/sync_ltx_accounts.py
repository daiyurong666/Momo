#!/usr/bin/env python3
"""把导出的 LTX 账号池批量同步到 MOM-Cloud 后台。

只上传登录 Cookie 里的 ltx_pass / ltx_u 与额度快照；密码、cf_clearance 不会发送。
用法：
  ADMIN_TOKEN=$(cat .secrets/admin-token.txt) python3 tools/sync_ltx_accounts.py \
      --input /path/to/account_pool.json --base-url https://huzhongsha.ccwu.cc
"""
import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path


def load_accounts(path: Path):
    data = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(data, dict):
        data = data.get("accounts") or data.get("items") or []
    if not isinstance(data, list):
        raise SystemExit("account pool JSON must be a list or {accounts:[...]}")
    out = []
    for index, raw in enumerate(data):
        if not isinstance(raw, dict):
            continue
        seq = raw.get("seq") or raw.get("index") or index + 1
        verification = raw.get("verification") if isinstance(raw.get("verification"), dict) else {}
        quota = raw.get("quota") or verification.get("resourceQuota") or {}
        out.append({
            "id": raw.get("id") or f"pool-{int(seq):04d}",
            "seq": int(seq),
            "email": raw.get("email") or "",
            "user_id": raw.get("userId") or raw.get("user_id") or verification.get("userId") or "",
            "cookieHeader": raw.get("cookieHeader") or raw.get("cookie_header") or raw.get("cookies") or "",
            "quota": quota if isinstance(quota, dict) else {},
        })
    return out


def post_batch(base_url: str, token: str, accounts):
    body = json.dumps({"accounts": accounts}).encode("utf-8")
    req = urllib.request.Request(
        base_url.rstrip("/") + "/api/admin/ltx/accounts/sync",
        data=body,
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "User-Agent": "mom-cloud-ltx-pool-sync/1.0",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        text = exc.read().decode("utf-8", "replace")[:300]
        raise SystemExit(f"sync failed HTTP {exc.code}: {text}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--base-url", default="https://huzhongsha.ccwu.cc")
    parser.add_argument("--token", default=os.environ.get("ADMIN_TOKEN", ""))
    parser.add_argument("--token-file", default="")
    parser.add_argument("--batch-size", type=int, default=100)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    token = args.token.strip()
    if not token and args.token_file:
        token = Path(args.token_file).read_text(encoding="utf-8").strip()
    if not token and not args.dry_run:
        raise SystemExit("missing admin token")
    accounts = load_accounts(Path(args.input))
    if not accounts:
        raise SystemExit("no accounts")
    print(f"loaded={len(accounts)}")
    if args.dry_run:
        print("dry-run: not uploading")
        return
    batch_size = max(1, min(200, args.batch_size))
    synced = 0
    skipped = 0
    last = None
    for start in range(0, len(accounts), batch_size):
        batch = accounts[start:start + batch_size]
        status, payload = post_batch(args.base_url, token, batch)
        synced += int(payload.get("synced") or 0)
        skipped += int(payload.get("skipped") or 0)
        last = payload.get("summary")
        print(f"batch {start // batch_size + 1}: HTTP {status} synced={payload.get('synced')} skipped={payload.get('skipped')}")
    summary = last or {}
    print(json.dumps({
        "synced": synced,
        "skipped": skipped,
        "total": summary.get("accounts_total"),
        "usable": summary.get("accounts_usable"),
        "remaining": summary.get("remaining"),
        "limit": summary.get("limit"),
    }, ensure_ascii=False))


if __name__ == "__main__":
    main()
