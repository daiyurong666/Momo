#!/usr/bin/env python3
"""女优列表头像：执行真实 Swift 几何夹具，并阻止错人头像、作品封面和固定圆形回退。"""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
VIEWS = ROOT / "Sources/MOMPeach/PeachViews.swift"
AVATAR = ROOT / "Sources/MOMPeach/PeachActressAvatarImage.swift"
LAYOUT = ROOT / "Sources/MOMPeach/PeachActressAvatarLayout.swift"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mom-avatar-gate-") as directory:
        executable = Path(directory) / "avatar-fixtures"
        subprocess.run(
            ["swiftc", str(LAYOUT), str(ROOT / "tools/actress_avatar_gate/main.swift"), "-o", str(executable)],
            check=True,
        )
        subprocess.run([str(executable)], check=True)

    views = VIEWS.read_text(encoding="utf-8")
    avatar = AVATAR.read_text(encoding="utf-8")
    require("actorAvatarURLStrings.values.first" not in views, "禁止借用同作品任意演员头像")
    require("item.metadata.actorAvatarURLStrings[name]" in views, "必须使用当前演员自己的元数据头像")
    require("PeachPerformerAvatarService.shared.cachedAvatars(for: Array(buckets.keys))" in views, "必须接入精确身份/别名头像目录")
    require("PeachActressAvatarImage(name: group.name, exactAvatarURL: group.avatarURL)" in views, "女优行必须接入自适应头像组件")
    row = views.split("private func actressRow(", 1)[1].split("private enum PeachActressWorksLayout", 1)[0]
    require("effectivePosterPath" not in row and "effectiveRemotePosterURLString" not in row, "女优头像不得回退作品封面")
    require("cornerRadius: 29" not in row and "frame(width: 58, height: 58)" not in row, "不得恢复固定圆形头像")
    require(".scaledToFit()" in avatar and ".scaledToFill()" not in avatar, "头像必须按原图比例完整缩放，不得填充裁切")
    require("Circle()" not in avatar and "clipShape(Circle" not in avatar, "头像不得固定圆形")
    require("PeachActressAvatarLayout.fittedSize" in avatar and "PeachActressAvatarLayout.cornerRadius" in avatar, "必须使用真实几何规则")
    require("cachedAvatarURL(for: name)" in avatar and "avatars(for: [name])" in avatar, "异步解析必须继续按本人姓名精确匹配")
    require("person.crop.circle" in avatar and "Task.isCancelled" in avatar, "无头像须人物占位且异步结果支持取消")
    require('.task(id: name + "|" + exactAvatarURL)' in avatar, "演员或 URL 变化必须作废旧图片请求")
    print("PASS actress-avatar integration contracts: exact identity/no poster/aspect-fit/adaptive radius/cancel")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
