#!/usr/bin/env python3
"""把 __TEXT,__text 哈希与资源封印哈希原位写入二进制占位符。"""
import argparse
import hashlib
import json
import os
import struct
import sys

TEXT_MARK = b"MOM_SEAL_TEXT_SHA256_"
BUNDLE_MARK = b"MOM_SEAL_BUNDLE_SHA256_"
ZERO64 = b"0" * 64


def section_range(data, segment, section):
    if len(data) < 32 or struct.unpack_from("<I", data, 0)[0] != 0xFEEDFACF:
        raise SystemExit("不是 MH_MAGIC_64 二进制")
    ncmds = struct.unpack_from("<I", data, 16)[0]
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmdsize < 8 or off + cmdsize > len(data):
            raise SystemExit("load command 损坏")
        if cmd == 0x19:
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            sec_off = off + 72
            for _ in range(nsects):
                sectname = data[sec_off:sec_off + 16].split(b"\0", 1)[0].decode("utf-8", "ignore")
                segname = data[sec_off + 16:sec_off + 32].split(b"\0", 1)[0].decode("utf-8", "ignore")
                if sectname == section and segname == segment:
                    size = struct.unpack_from("<Q", data, sec_off + 40)[0]
                    file_off = struct.unpack_from("<I", data, sec_off + 48)[0]
                    return file_off, size
                sec_off += 80
        off += cmdsize
    raise SystemExit("未找到段 %s,%s" % (segment, section))


def patch_marker(data, mark, hex_digest):
    needle = mark + ZERO64
    positions = []
    start = 0
    while True:
        i = data.find(needle, start)
        if i < 0:
            break
        positions.append(i)
        start = i + 1
    if len(positions) != 1:
        raise SystemExit("指纹占位符 %s 命中 %d 次（期望 1 次）" % (mark.decode(), len(positions)))
    i = positions[0] + len(mark)
    data[i:i + 64] = hex_digest.encode("ascii")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", required=True)
    ap.add_argument("--work", required=True)
    args = ap.parse_args()
    app = os.path.abspath(args.app)
    work = os.path.abspath(args.work)
    plan = json.load(open(os.path.join(work, "plan.json"), encoding="utf-8"))
    binary = os.path.join(app, "MOM")
    data = bytearray(open(binary, "rb").read())
    text_off, text_size = section_range(data, "__TEXT", "__text")
    text_hash_before = hashlib.sha256(data[text_off:text_off + text_size]).hexdigest()
    seal_abs = os.path.join(app, plan["seal_path"])
    seal_hash_before = hashlib.sha256(open(seal_abs, "rb").read()).hexdigest()

    patch_marker(data, TEXT_MARK, text_hash_before)
    patch_marker(data, BUNDLE_MARK, seal_hash_before)

    # 写入指纹位于 __cstring，不应改变 __TEXT,__text 内容
    text_hash_after = hashlib.sha256(data[text_off:text_off + text_size]).hexdigest()
    if text_hash_after != text_hash_before:
        raise SystemExit("写入指纹后 __text 哈希发生变化")
    open(binary, "wb").write(data)
    os.chmod(binary, 0o755)
    report = {
        "text_offset": text_off,
        "text_size": text_size,
        "text_sha256": text_hash_before,
        "bundle_seal_sha256": seal_hash_before,
    }
    json.dump(report, open(os.path.join(work, "seal_patch_report.json"), "w", encoding="utf-8"), indent=2)
    print("  二进制指纹：__TEXT,__text %d 字节 SHA256=%s…" % (text_size, text_hash_before[:16]))
    print("  资源封印指纹：SHA256=%s…" % seal_hash_before[:16])


if __name__ == "__main__":
    main()
