#!/usr/bin/env python3
"""版本号递增：0.0.1 → 0.0.2 … 0.0.9 → 0.1.0 → 0.1.1 …

规则：
- patch 未到 9：patch +1
- patch 已到 9：minor +1，patch 归 0
- 内部构建号 CFBundleVersion 每次发布 +1（只增不减）

用法:
  python3 tools/bump_version.py            # 预览下一个版本，不写盘
  python3 tools/bump_version.py --write    # 写入 Info.plist
"""
import os
import plistlib
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLIST = os.path.join(ROOT, "Info.plist")


def parse(v):
    parts = [int(x) for x in v.split(".")]
    while len(parts) < 3:
        parts.append(0)
    return parts[:3]


def next_version(v):
    major, minor, patch = parse(v)
    if patch < 9:
        patch += 1
    else:
        patch = 0
        minor += 1
    return "%d.%d.%d" % (major, minor, patch)


def main():
    info = plistlib.load(open(PLIST, "rb"))
    cur = info.get("CFBundleShortVersionString", "0.0.0")
    build = int(info.get("CFBundleVersion", "0"))
    nxt = next_version(cur)

    if "--write" not in sys.argv:
        print("%s (build %d) → %s (build %d)" % (cur, build, nxt, build + 1))
        return

    info["CFBundleShortVersionString"] = nxt
    info["CFBundleVersion"] = str(build + 1)
    plistlib.dump(info, open(PLIST, "wb"), sort_keys=False)
    print("版本 → %s（构建 %d）" % (nxt, build + 1))


if __name__ == "__main__":
    main()