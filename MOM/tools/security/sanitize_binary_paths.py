#!/usr/bin/env python3
"""裁剪构建机路径：重写 Mach-O LC_RPATH 中的工具链绝对路径，并保证 LC_RPATH 不重复。

dyld 在启动时发现任一重复的 LC_RPATH 会直接以 SIGABRT 终止（日志：
"duplicate LC_RPATH '<path>'"）。因此重写时必须把二进制已有的非构建路径
计入占用，绝不能把构建路径统一改写成已经存在的 /usr/lib/swift。
"""
import argparse
import struct
import sys


BUILD_PATH_MARKERS = (
    "/home/", "/.hardening/", "/Users/", "/private/", "/opt/swift/",
)

# 依次尝试的净化候选；选择第一个当前 LC_RPATH 尚未使用的候选。
SAFE_CANDIDATES = (
    b"/usr/lib/swift",
    b"/usr/lib",
    b"/System/Library/Frameworks",
    b"@executable_path/Frameworks",
    b"@loader_path",
)


def die(msg):
    print("SECURITY_ERROR: " + msg, file=sys.stderr)
    raise SystemExit(1)


def needs_sanitize(text):
    return any(marker in text for marker in BUILD_PATH_MARKERS) or text.startswith("/private/")


def choose_replacement(used, capacity):
    for candidate in SAFE_CANDIDATES:
        if candidate not in used and len(candidate) + 1 <= capacity:
            used.add(candidate)
            return candidate
    for idx in range(1, 100):
        candidate = ("/usr/lib/swift%d" % idx).encode("ascii")
        if candidate not in used and len(candidate) + 1 <= capacity:
            used.add(candidate)
            return candidate
    die("无可用的唯一安全 LC_RPATH 候选")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--binary", required=True)
    ap.add_argument("--size", type=int, default=0)
    args = ap.parse_args()
    binary = args.binary
    data = bytearray(open(binary, "rb").read())
    if len(data) < 32 or struct.unpack_from("<I", data, 0)[0] != 0xFEEDFACF:
        die("不是 MH_MAGIC_64 二进制")
    ncmds = struct.unpack_from("<I", data, 16)[0]

    rpath_entries = []
    existing = []
    off = 32
    for _ in range(ncmds):
        if off + 8 > len(data):
            die("load command 越界")
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmdsize < 8 or off + cmdsize > len(data):
            die("load command 长度异常")
        if cmd == 0x8000001C:  # LC_RPATH
            path_off = off + struct.unpack_from("<I", data, off + 8)[0]
            if path_off < off + 12 or path_off >= off + cmdsize:
                die("LC_RPATH 路径偏移异常")
            raw = bytes(data[path_off:off + cmdsize]).split(b"\0", 1)[0]
            text = raw.decode("utf-8", "replace")
            rpath_entries.append((off, cmdsize, path_off, raw, text))
            existing.append(raw)
        off += cmdsize

    # 只把非构建路径计为已占用；构建路径自身会被改写，不应占用候选名额。
    used = {raw for _, _, _, raw, text in rpath_entries if not needs_sanitize(text)}
    replacements = 0
    duplicates_avoided = 0
    for off, cmdsize, path_off, raw, text in rpath_entries:
        if not needs_sanitize(text):
            continue
        capacity = off + cmdsize - path_off
        if b"/usr/lib/swift" in used:
            duplicates_avoided += 1
        safe = choose_replacement(used, capacity)
        data[path_off:off + cmdsize] = safe + b"\0" * (capacity - len(safe))
        replacements += 1

    # 防御性校验：重写后不得出现重复 LC_RPATH。
    final_paths = []
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x8000001C:
            path_off = off + struct.unpack_from("<I", data, off + 8)[0]
            final_paths.append(bytes(data[path_off:off + cmdsize]).split(b"\0", 1)[0])
        off += cmdsize
    duplicates = sorted({p.decode("utf-8", "replace") for p in final_paths if final_paths.count(p) > 1})
    if duplicates:
        die("重写后仍存在重复 LC_RPATH: " + ", ".join(duplicates))

    residual = []
    for pat in (b"/home/user/", b"/.hardening/", b"/opt/swift/", b"/Users/"):
        if pat in bytes(data):
            residual.append(pat.decode())
    if residual:
        die("二进制仍含构建路径: " + ", ".join(residual))
    open(binary, "wb").write(data)
    if args.size:
        print("  路径裁剪：重写 %d 条 LC_RPATH（避重 %d 条），二进制 %d 字节" % (
            replacements, duplicates_avoided, len(data)))


if __name__ == "__main__":
    main()
