#!/usr/bin/env python3
"""构建后处理：移除原始资源文件，写入改名+加密资源，生成加密资源封印。"""
import argparse
import hashlib
import json
import os
import shutil
import sys

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MAGIC = b"MOM1"


def sha256_hex(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--app", required=True)
    ap.add_argument("--work", required=True)
    args = ap.parse_args()
    app = os.path.abspath(args.app)
    work = os.path.abspath(args.work)
    plan = json.load(open(os.path.join(work, "plan.json"), encoding="utf-8"))
    vault_key = bytes.fromhex(plan["vault_key_hex"])

    # 1. 删除明文旧资源
    for rel in plan["cleanup"]:
        p = os.path.join(app, rel)
        if os.path.isdir(p):
            shutil.rmtree(p)
        elif os.path.exists(p):
            os.remove(p)
    for rel_dir in plan.get("remove_dirs", []):
        p = os.path.join(app, rel_dir)
        if os.path.isdir(p):
            shutil.rmtree(p)

    # 2. 写入预加密、改名、扰动目录后的资源
    copied = 0
    for logical, entry in plan["entries"].items():
        src = os.path.join(work, "vault", entry["path"])
        dst = os.path.join(app, entry["path"])
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copyfile(src, dst)
        if sha256_hex(dst) != entry["sha256"]:
            sys.exit("资源密文哈希异常: " + logical)
        copied += 1
    print("  安全资源：已写入 %d 个改名加密资源，旧明文资源已移除" % copied)

    # 3. 生成全包文件封印（排除可执行文件自身与封印文件）
    seal_rel = plan["seal_path"]
    seal_abs = os.path.join(app, seal_rel)
    records = []
    for dirpath, dirnames, filenames in os.walk(app):
        dirnames[:] = sorted(d for d in dirnames if d not in ("_CodeSignature", "SC_Info"))
        for name in sorted(filenames):
            if name in (".DS_Store", "MOM"):
                continue
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, app).replace(os.sep, "/")
            if rel == seal_rel or rel.startswith("._"):
                continue
            if not os.path.isfile(full):
                continue
            records.append({"p": rel, "h": sha256_hex(full), "s": os.path.getsize(full)})
    records.sort(key=lambda x: x["p"])
    payload = json.dumps({"version": 1, "files": records}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    nonce = os.urandom(12)
    ct = AESGCM(vault_key).encrypt(nonce, payload, None)
    os.makedirs(os.path.dirname(seal_abs), exist_ok=True)
    open(seal_abs, "wb").write(MAGIC + nonce + ct)
    report = {
        "seal_path": seal_rel,
        "seal_sha256": sha256_hex(seal_abs),
        "seal_size": os.path.getsize(seal_abs),
        "file_count": len(records),
        "vault_resources": copied,
        "vault_bytes": sum(e["size"] for e in plan["entries"].values()),
    }
    json.dump(report, open(os.path.join(work, "bundle_report.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    print("  资源封印：%d 个文件 / %d 字节 / SHA256=%s…" % (
        report["file_count"], report["seal_size"], report["seal_sha256"][:16]))


if __name__ == "__main__":
    main()
