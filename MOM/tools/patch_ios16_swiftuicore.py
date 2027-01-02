#!/usr/bin/env python3
"""iOS 16/17 兼容修复：纠正 SwiftUICore 符号绑定。

背景
----
用 iOS 26/27 SDK 链接 SwiftUI App 时，ld 会把一部分 SwiftUI 符号直接绑定到
iOS 18 才出现的 `SwiftUICore.framework`，并在 Mach-O 里写入强引用的
`LC_LOAD_DYLIB SwiftUICore`。在 iOS 16/17（例如 iOS 16.5 TrollStore）上：

1. 启动时 dyld 找不到 `/System/Library/Frameworks/SwiftUICore.framework/SwiftUICore`，
   直接 `Library not loaded` 闪退；
2. 即使改成弱链接，像 `_$ss5NeverO7SwiftUI4ViewACMc`（Never 对 SwiftUI.View 的
   协议一致性）在 SDK 的 SwiftUICore.tbd 里缺少 `$ld$previous` 重定向，会被绑定到
   不存在的 SwiftUICore，展示 SwiftUI 视图时触发 EXC_BREAKPOINT。

而 iOS 16/17 的 `SwiftUI.framework` 本身导出这些旧符号；iOS 18+ 的 SwiftUI 又
re-export 了 SwiftUICore。因此把这些导入全部改绑到 SwiftUI.framework，并把
SwiftUICore 的加载命令改为弱链接，即可同时兼容 iOS 15–17 与 iOS 18+。

本脚本直接修改链接产物 Mach-O（LC_DYLD_CHAINED_FIXUPS 的 imports 表 +
SwiftUICore 的 load command），幂等、可重复执行。
"""
from __future__ import annotations

import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x23
LC_DYLD_CHAINED_FIXUPS = 0x80000034

DYLIB_CMDS = {
    LC_LOAD_DYLIB,
    LC_LOAD_WEAK_DYLIB,
    LC_REEXPORT_DYLIB,
    LC_LAZY_LOAD_DYLIB,
    LC_LOAD_UPWARD_DYLIB,
}

SWIFTUICORE_INSTALL_NAME = "/System/Library/Frameworks/SwiftUICore.framework/SwiftUICore"
SWIFTUI_INSTALL_NAME = "/System/Library/Frameworks/SwiftUI.framework/SwiftUI"


def cstr(buf: bytes, start: int) -> str:
    end = buf.find(b"\x00", start)
    if end < 0:
        end = len(buf)
    return buf[start:end].decode("utf-8", "replace")


def parse_load_commands(d: bytes):
    """返回 (libs, fixups_off, fixups_size)。

    libs 按 Mach-O dylib 序号排列：[(cmd_offset, cmd, install_name), ...]，
    下标 0 对应 lib_ordinal=1。
    """
    if len(d) < 32 or struct.unpack_from("<I", d, 0)[0] != MH_MAGIC_64:
        raise SystemExit("不是 MH_MAGIC_64 二进制")
    ncmds = struct.unpack_from("<I", d, 16)[0]
    off = 32
    libs = []
    fixups = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", d, off)
        if cmdsize < 8:
            raise SystemExit("load command 长度异常: %#x" % cmdsize)
        if cmd in DYLIB_CMDS:
            name_off = struct.unpack_from("<I", d, off + 8)[0]
            libs.append((off, cmd, cstr(d, off + name_off)))
        elif cmd == LC_DYLD_CHAINED_FIXUPS:
            dataoff, datasize = struct.unpack_from("<II", d, off + 8)
            fixups = (dataoff, datasize)
        off += cmdsize
    if fixups is None:
        raise SystemExit("二进制没有 LC_DYLD_CHAINED_FIXUPS")
    return libs, fixups[0], fixups[1]


def parse_imports(fx: bytes):
    """解析 dyld_chained_fixups_header 的 imports 表。

    返回 (imports_format, entries, symbols_offset)：
    entries = [(byte_offset_in_fx, lib_ordinal, weak, name), ...]
    """
    if len(fx) < 28:
        raise SystemExit("chained fixups 头部不完整")
    (_ver, _starts_off, imports_off, symbols_off, imports_count,
     imports_format, _symbols_format) = struct.unpack_from("<7I", fx, 0)

    entries = []
    for i in range(imports_count):
        if imports_format == 1:            # DYLD_CHAINED_IMPORT (4 bytes)
            pos = imports_off + i * 4
            v = struct.unpack_from("<I", fx, pos)[0]
            lib = v & 0xFF
            weak = (v >> 8) & 1
            name_off = v >> 9
        elif imports_format == 2:          # DYLD_CHAINED_IMPORT_ADDEND (8 bytes)
            pos = imports_off + i * 8
            v = struct.unpack_from("<I", fx, pos)[0]
            lib = v & 0xFF
            weak = (v >> 8) & 1
            name_off = v >> 9
        elif imports_format == 3:          # DYLD_CHAINED_IMPORT_ADDEND64 (16 bytes)
            pos = imports_off + i * 16
            v = struct.unpack_from("<Q", fx, pos)[0]
            lib = v & 0xFFFF
            weak = (v >> 16) & 1
            name_off = (v >> 32) & 0xFFFFFFFF
        else:
            raise SystemExit("未知 chained imports 格式: %d" % imports_format)
        name = cstr(fx, symbols_off + name_off)
        entries.append((pos, lib, weak, name))
    return imports_format, entries, symbols_off


def lib_ordinal(libs, install_name: str) -> int:
    matches = [i + 1 for i, (_o, _c, n) in enumerate(libs) if n == install_name]
    if len(matches) != 1:
        raise SystemExit("未找到唯一的 %s（匹配 %d 个）" % (install_name, len(matches)))
    return matches[0]


def patch(path: str) -> int:
    raw = open(path, "rb").read()
    d = bytearray(raw)
    libs, fixups_off, fixups_size = parse_load_commands(raw)

    core_matches = [i + 1 for i, (_o, _c, n) in enumerate(libs) if n == SWIFTUICORE_INSTALL_NAME]
    ui_ord = lib_ordinal(libs, SWIFTUI_INSTALL_NAME)
    if not core_matches:
        # 链接产物直接绑定 SwiftUI、完全没有 SwiftUICore 依赖时，天然兼容 iOS 16/17，只需复核。
        fx = bytearray(d[fixups_off:fixups_off + fixups_size])
        fmt, entries, _sym = parse_imports(fx)
        if not any(name == "_$ss5NeverO7SwiftUI4ViewACMc" and lib == ui_ord
                   for _p, lib, _w, name in entries):
            raise SystemExit("未链接 SwiftUICore，但 Never: View 一致性未绑定到 SwiftUI")
        print("  无需补丁：本二进制未依赖 SwiftUICore，Never:View → SwiftUI (ordinal %d)" % ui_ord)
        return 0
    if len(core_matches) != 1:
        raise SystemExit("SwiftUICore 加载命令重复（匹配 %d 个）" % len(core_matches))
    core_ord = core_matches[0]
    if core_ord == ui_ord:
        raise SystemExit("SwiftUICore 与 SwiftUI 序号相同，异常")

    fx = bytearray(d[fixups_off:fixups_off + fixups_size])
    fmt, entries, _sym = parse_imports(fx)

    redirect = []
    for pos, lib, weak, name in entries:
        if lib != core_ord:
            continue
        if fmt == 1:
            v = struct.unpack_from("<I", fx, pos)[0]
            v = (v & ~0xFF) | ui_ord
            struct.pack_into("<I", fx, pos, v)
        elif fmt == 2:
            v = struct.unpack_from("<I", fx, pos)[0]
            v = (v & ~0xFF) | ui_ord
            struct.pack_into("<I", fx, pos, v)
        elif fmt == 3:
            v = struct.unpack_from("<Q", fx, pos)[0]
            v = (v & ~0xFFFF) | ui_ord
            struct.pack_into("<Q", fx, pos, v)
        redirect.append((weak, name))

    if not redirect:
        print("  无需改绑：没有绑定到 SwiftUICore 的导入")
    else:
        d[fixups_off:fixups_off + fixups_size] = fx
        print("  已把 %d 个 SwiftUICore 导入改绑到 SwiftUI（ordinal %d → %d）"
              % (len(redirect), core_ord, ui_ord))
        for weak, name in redirect:
            print("    %s %s" % ("weak" if weak else "strong", name))

    # 把 SwiftUICore 的强加载命令改成弱加载：iOS 16/17 上不存在也不会阻止启动。
    core_off, core_cmd, _ = libs[core_ord - 1]
    changed_load = False
    if core_cmd == LC_LOAD_DYLIB:
        struct.pack_into("<I", d, core_off, LC_LOAD_WEAK_DYLIB)
        changed_load = True
        print("  LC_LOAD_DYLIB SwiftUICore → LC_LOAD_WEAK_DYLIB")
    elif core_cmd == LC_LOAD_WEAK_DYLIB:
        print("  SwiftUICore 已是 LC_LOAD_WEAK_DYLIB")
    else:
        raise SystemExit("SwiftUICore 使用了未预期的加载命令: %#x" % core_cmd)

    open(path, "wb").write(d)

    # 写后复核：所有 SwiftUICore 导入都必须已改绑，SwiftUICore 加载命令必须弱链接。
    check = open(path, "rb").read()
    libs2, off2, size2 = parse_load_commands(check)
    fx2 = check[off2:off2 + size2]
    _fmt2, entries2, _ = parse_imports(fx2)
    left = [name for _p, lib, _w, name in entries2 if lib == core_ord]
    if left:
        raise SystemExit("仍有绑定到 SwiftUICore 的导入: %s" % ", ".join(left))
    core_cmd2 = libs2[core_ord - 1][1]
    if core_cmd2 != LC_LOAD_WEAK_DYLIB:
        raise SystemExit("SwiftUICore 仍不是弱链接: %#x" % core_cmd2)
    if not any(name == "_$ss5NeverO7SwiftUI4ViewACMc" and lib == ui_ord
               for _p, lib, _w, name in entries2):
        raise SystemExit("Never: View 一致性未绑定到 SwiftUI")
    print("  复核通过：SwiftUICore 弱链接，0 个导入残留指向 SwiftUICore，Never:View → SwiftUI")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("用法: patch_ios16_swiftuicore.py <MOM 可执行文件>")
    raise SystemExit(patch(sys.argv[1]))