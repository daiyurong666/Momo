#!/usr/bin/env python3
"""构建期 ObjC 类名混淆：仅作用于 stage 源码副本，不改动仓库内可读源码。"""
import hashlib
import json
import pathlib
import re
import secrets
import sys

CLASS_NAMES = [
    "IMState",
    "IMKeepAlive",
    "IMAudioKeepAlive",
    "IMPiPKeepAlive",
    "IMLocationKeepAlive",
    "IMBackgroundTaskKeepAlive",
    "IMSceneHooks",
    "IMLifecycleHooks",
    "IMPauseShield",
    "IMNotificationHooks",
    "IMOrbWindow",
    "IMControlSheetViewController",
    "IMControlHeaderCell",
    "IMControlRow",
    "IMLocationPermissionProxy",
    "IMDiagnosticsSheetViewController",
    "IMStatusCapsuleView",
    "IMSheetScrollView",
    "IMTheme",
]


def obfuscate(root: pathlib.Path) -> dict:
    salt = secrets.token_hex(8)
    mapping = {}
    used = set()
    for name in CLASS_NAMES:
        candidate = "Z" + hashlib.sha256((salt + ":" + name).encode()).hexdigest()[:12]
        while candidate in used:
            candidate = "Z" + hashlib.sha256((salt + ":" + candidate).encode()).hexdigest()[:12]
        used.add(candidate)
        mapping[name] = candidate
    pattern = re.compile(r"\b(" + "|".join(re.escape(n) for n in CLASS_NAMES) + r")\b")
    files = 0
    for path in sorted(root.rglob("*")):
        if path.suffix not in (".m", ".h") or not path.is_file():
            continue
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines(keepends=True)
        out = []
        for line in lines:
            stripped = line.lstrip()
            if stripped.startswith("#import") or stripped.startswith("#include"):
                out.append(line)
            else:
                out.append(pattern.sub(lambda m: mapping[m.group(1)], line))
        new_text = "".join(out)
        if new_text != text:
            path.write_text(new_text, encoding="utf-8")
            files += 1
    return {"renamed_classes": len(mapping), "touched_files": files}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: obfuscate_objc.py <ImmortalizerJailedSourceDir>", file=sys.stderr)
        sys.exit(2)
    print(json.dumps(obfuscate(pathlib.Path(sys.argv[1])), ensure_ascii=False))
