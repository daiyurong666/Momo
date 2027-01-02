#!/usr/bin/env python3
"""打包期裁剪 Asset Catalog：从工作副本剔除 ios-marketing 1024 图标，源码母版保持不动。

用法: python3 tools/security/prune_asset_catalog.py <源 Assets.xcassets> <打包副本路径>

1024×1024 仅用于 App Store 展示，设备侧桌面图标与深/浅备用图标使用更小尺寸；
侧载安装器图标由包内 iTunesArtwork@2x.png 提供，因此无需把三张 1024 再编进 Assets.car。
"""
import json
import os
import shutil
import sys


def main():
    if len(sys.argv) != 3:
        sys.exit("用法: prune_asset_catalog.py <源 Assets.xcassets> <打包副本路径>")
    src, dst = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    if not os.path.isdir(src):
        sys.exit("缺少 Asset Catalog: " + src)
    if os.path.exists(dst):
        shutil.rmtree(dst)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copytree(src, dst)

    removed = 0
    for name in sorted(os.listdir(dst)):
        if not name.endswith(".appiconset"):
            continue
        set_dir = os.path.join(dst, name)
        contents_path = os.path.join(set_dir, "Contents.json")
        if not os.path.isfile(contents_path):
            continue
        data = json.load(open(contents_path, encoding="utf-8"))
        kept = []
        for item in data.get("images", []):
            if item.get("idiom") == "ios-marketing":
                filename = item.get("filename")
                if filename:
                    path = os.path.join(set_dir, filename)
                    if os.path.exists(path):
                        os.remove(path)
                removed += 1
            else:
                kept.append(item)
        data["images"] = kept
        with open(contents_path, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")

    if removed == 0:
        sys.exit("裁剪失败：Asset Catalog 未找到 ios-marketing 1024 条目")
    print("  打包副本已剔除 %d 张 ios-marketing 1024 图标（源码母版保留）" % removed)


if __name__ == "__main__":
    main()
