#!/usr/bin/env python3
"""刮削取消安全门禁夹具：
1) 禁止在任何 withTaskCancellationHandler 的 onCancel 闭包里操作 TaskGroup（跨栈帧 cancelAll 会让 Swift 运行时 SIGSEGV）；
2) 夹具自检：旧崩溃写法必须被判定为违规，当前 AsyncStream 收口写法必须放行。
"""
import pathlib
import re
import sys


def find_unsafe_oncancel_group_cancel(source: str):
    violations = []
    for match in re.finditer(r"onCancel\s*:\s*\{", source):
        start = match.end() - 1
        depth = 0
        end = start
        in_string = False
        escape = False
        in_line_comment = False
        in_block_comment = False
        i = start
        while i < len(source):
            ch = source[i]
            nxt = source[i + 1] if i + 1 < len(source) else ""
            if in_line_comment:
                if ch == "\n":
                    in_line_comment = False
            elif in_block_comment:
                if ch == "*" and nxt == "/":
                    in_block_comment = False
                    i += 1
            elif in_string:
                if escape:
                    escape = False
                elif ch == "\\":
                    escape = True
                elif ch == '"':
                    in_string = False
            else:
                if ch == "/" and nxt == "/":
                    in_line_comment = True
                    i += 1
                elif ch == "/" and nxt == "*":
                    in_block_comment = True
                    i += 1
                elif ch == '"':
                    in_string = True
                elif ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth == 0:
                        end = i + 1
                        break
            i += 1
        body = source[start:end]
        if re.search(r"\bgroup\s*\.\s*cancelAll\s*\(\s*\)", body):
            line = source[:match.start()].count("\n") + 1
            violations.append((line, body.replace("\n", " ")[:160]))
    return violations


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "Sources")
    buggy = '''
await withTaskCancellationHandler(operation: {
    await group.next()
}, onCancel: {
    group.cancelAll()
})
'''
    if len(find_unsafe_oncancel_group_cancel(buggy)) != 1:
        print("FIXTURE_FAIL 旧崩溃写法未被拦截")
        return 2
    safe = '''
let (stream, continuation) = AsyncStream<Int>.makeStream()
await withTaskCancellationHandler(operation: {
    for await value in stream { print(value) }
}, onCancel: {
    continuation.finish()
})
'''
    if find_unsafe_oncancel_group_cancel(safe):
        print("FIXTURE_FAIL 安全 AsyncStream 写法被误报")
        return 2

    files = sorted(root.rglob("*.swift")) if root.is_dir() else [root]
    bad = 0
    for path in files:
        try:
            text = path.read_text(encoding="utf-8")
        except Exception:
            continue
        for line, snippet in find_unsafe_oncancel_group_cancel(text):
            bad += 1
            print(f"UNSAFE {path}:{line} onCancel 闭包操作 TaskGroup: {snippet}")
    if bad:
        return 1
    print(f"PASS 扫描 {len(files)} 个 Swift 文件：onCancel 无 TaskGroup 操作；夹具自检通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
