#!/usr/bin/env python3
"""0.13.3 安全加固与打包策略夹具：
1) 字符串加解密公式与 C 解码器一致；
2) 内置 Hub 密钥仅密文存放；
3) 证书固定 / 抓包拦截 / 无明文回退；
4) App Attest 移除回归；
5) 资源先压缩再加密（MOM3：长度头 + raw DEFLATE，C zlib 解压）与图标打包裁剪（去 ios-marketing / 300px 预览）。
"""
import ctypes
import hashlib
import json
import os
import pathlib
import random
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

from PIL import Image
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
errors = []

def must(cond, msg):
    if not cond:
        errors.append(msg)

# 1. 字符串加密公式与 C 解码器保持同一变换
sys.path.insert(0, str(ROOT / "tools" / "security"))
import obfuscate_swift as obs
for text in ["mom", "检测到抓包：请关闭对应的脚本后，重新打开 App", "https://huzhongsha.ccwu.cc", ""]:
    expr = obs._encode_literal(text) if text else "MOMStrBox.open([],[],0)"
    m = re.match(r"MOMStrBox\.open\(\[(.*?)\],\[(.*?)\],(\d+)\)$", expr)
    must(m is not None, f"字符串编码输出格式异常: {text[:12]}")
    if not m:
        continue
    enc = [int(x) for x in m.group(1).split(",")] if m.group(1) else []
    mask = [int(x) for x in m.group(2).split(",")] if m.group(2) else []
    mult = int(m.group(3))
    out = bytes(enc[i] ^ mask[i % 16] ^ ((i * mult + 0x5A) & 0xFF) for i in range(len(enc))).decode("utf-8")
    must(out == text, f"字符串加密往返失败: {text[:12]}")
c_src = (ROOT / "Sources/MOMSecureCore/mom_secure_core.c").read_text()
for token in ["0x13579bdfu", "0x2468ace1u", "0x5Au", "mom_core_string_decode", "mom_core_trust_evaluate_with_anchor"]:
    must(token in c_src, f"C 安全核心缺少 {token}")
# C 解码公式必须与 Python 编码一致
must("mask[i % mask_count]" in c_src and "enc[i] ^ k ^ p" in c_src, "C 字符串解码公式与构建脚本不一致")

# 2. 源码与密文文件均不得出现完整明文 Hub 密钥；密钥仅允许在 secrets.enc 密文中保存
key_re = re.compile(rb'hgak_[A-Za-z0-9]{20,}')
for rel in ["Sources/MOMHub/HubCatalogClient.swift", "Sources/MOMHub/HubCatalogView.swift",
            "Sources/MOMSecurity/MOMSecureConfig.generated.swift", "tools/security/prepare_build.py",
            "tools/security/security_round_fixture.py"]:
    must(not key_re.search((ROOT / rel).read_bytes()), f"明文 Hub 密钥泄露到 {rel}")
secrets_enc = ROOT / "tools/security/secrets.enc"
must(secrets_enc.is_file() and b"hgak_" not in secrets_enc.read_bytes(), "secrets.enc 不得明文包含 Hub 密钥")

# 3. 证书固定 / 抓包拦截 / 无明文回退
sec = (ROOT / "Sources/MOMSecurity/MOMSecurity.swift").read_text()
for token in ["SecTrustEvaluateWithError", "SecTrustCopyCertificateChain", "mom_core_trust_evaluate_with_anchor",
              "检测到抓包：请关闭对应的脚本后，重新打开 App", "_exit(0)",
              "deflateMagic", "mom_core_inflate_raw"]:
    must(token in sec, f"MOMSecurity 缺少 {token}")
must("decompressed(using: .zlib)" not in sec,
     "MOMSecurity 仍调用 Foundation NSData 解压（已改为 C zlib raw inflate）")
for token in ["SecTrustSetAnchorCertificates", "SecTrustSetAnchorCertificatesOnly", "SecTrustEvaluateWithError"]:
    must(token in c_src, f"C 安全核心缺少 {token}")
inflate_c = (ROOT / "Sources/MOMSecureCore/mom_secure_inflate.c").read_text()
for token in ["mom_core_inflate_raw", "inflateInit2(&strm, -MAX_WBITS)", "Z_STREAM_END"]:
    must(token in inflate_c, f"C 解压核心缺少 {token}")
must('.linkedLibrary("z")' in (ROOT / "Package.swift").read_text(), "Package.swift 未链接系统 zlib")
cloud = (ROOT / "Sources/MOMCloud/MOMCloudClient.swift").read_text()
must("MOMTrustedSessionDelegate.shared" in cloud and "CAPTURE_DETECTED" in cloud, "Cloud 客户端未接入证书固定/拦截阻断")
must("perform(fallbackRequest)" not in cloud and "X-MOM-Cloud-Transport" not in cloud, "Cloud 客户端仍存在明文回退")
hub_tls = (ROOT / "Sources/MOMHub/HubPinnedTLS.swift").read_text()
must("sec_protocol_options_set_verify_block" in hub_tls and "MOMTrustPolicy.evaluate" in hub_tls, "Hub TLS 未接入锚点固定")

# 3b. 运行期指纹归一化：构建期把指纹写在 MOM_SEAL_*_SHA256_ 标记之后，运行期必须先剥离前缀
# 再按 64 位 hex 校验；否则补丁后的 85 位字符串会被误判为“代码指纹未注入”。
must("private static func sealedDigest" in sec and "value.removeFirst(marker.count)" in sec,
     "MOMSecurity 缺少指纹占位前缀归一化逻辑")
must('marker: "MOM_SEAL_TEXT_SHA256_"' in sec and 'marker: "MOM_SEAL_BUNDLE_SHA256_"' in sec,
     "MOMSecurity 未同时剥离代码指纹与资源封印前缀")
def runtime_digest(raw, marker):
    value = raw[len(marker):] if raw.startswith(marker) else raw
    if len(value) != 64 or value == "0" * 64:
        return None
    return value
text_marker = "MOM_SEAL_TEXT_SHA256_"
bundle_marker = "MOM_SEAL_BUNDLE_SHA256_"
must(runtime_digest(text_marker + "0" * 64, text_marker) is None, "未注入的代码指纹占位符未被拒绝")
must(runtime_digest(text_marker + "a" * 64, text_marker) == "a" * 64, "已注入代码指纹剥离前缀后长度异常")
must(runtime_digest(bundle_marker + "b" * 64, bundle_marker) == "b" * 64, "已注入资源封印指纹剥离前缀后长度异常")
must(runtime_digest("0" * 64, text_marker) is None, "裸零占位代码指纹未被拒绝")

# 4. App Attest 已按用户要求整体移除（客户端、服务端、entitlement、框架链接、路由均不得残留）
for rel in ["Sources/MOMCloud/MOMAppAttest.swift", "MOM.entitlements"]:
    must(not (ROOT / rel).exists(), f"App Attest 残留文件 {rel}")
must(not (ROOT.parent / "MOM-Cloud/backend/src/appAttest.ts").exists(), "App Attest 服务端文件仍存在")
for rel in ["Sources/MOM/App/MOMApp.swift", "Sources/MOMCloud/MOMCloudClient.swift", "Package.swift"]:
    must("MOMAppAttest" not in (ROOT / rel).read_text(), f"{rel} 仍引用 App Attest")
must("DeviceCheck" not in (ROOT / "Package.swift").read_text(), "Package.swift 仍链接 DeviceCheck")
idx = (ROOT.parent / "MOM-Cloud/backend/src/index.ts").read_text()
for token in ["appAttest", "AppAttest", "/api/attest", "APP_ATTEST"]:
    must(token not in idx, f"MOM-Cloud index.ts 仍残留 App Attest: {token}")

# 5. 构建阶段字符串加密统计（存在 stage/work 时）
cloak = ROOT / ".hardening/work/swift_cloak.json"
if cloak.is_file():
    st = json.loads(cloak.read_text())
    must(int(st.get("encrypted_strings", 0)) >= 8000, "字符串加密数量不足")
    must(int(st.get("string_boxes", 0)) >= 15, "字符串桥接文件不足")

# 6. 打包体积策略：资源先 raw DEFLATE 压缩再 AES-GCM 加密（MOM3：4 字节大端长度 + raw DEFLATE）
import prepare_build as pb
key_hex = "42" * 32
plain = (b'{"code":"MOM-001","title":"compressed resource fixture","n":12345}\n' * 1500)
package, compressed = pb.encrypt_package(plain, key_hex)
must(compressed, "可压缩 JSON 未启用先压缩再加密")
must(package[:4] == b"MOM3", "压缩资源容器 magic 不是 MOM3")
must(len(package) < len(plain) // 3, "压缩后密文体积未明显缩小")
opened = AESGCM(bytes.fromhex(key_hex)).decrypt(package[4:16], package[16:], None)
must(len(opened) > 4 and int.from_bytes(opened[:4], "big") == len(plain), "MOM3 长度头不等于明文长度")
obj = zlib.decompressobj(-15)
inflated = obj.decompress(opened[4:]) + obj.flush()
must(inflated == plain and obj.eof and not obj.unused_data, "MOM3 raw DEFLATE 解压往返失败")
random_pkg, random_compressed = pb.encrypt_package(os.urandom(64), key_hex)
must(not random_compressed and random_pkg[:4] == b"MOM1", "不可压缩数据未回退 MOM1 直加密")

# 6b. 编译真实 C 解压核心（与 App 内同一份 mom_secure_inflate.c），用同一 MOM3 密文解密后的载荷做往返/截断回归
cc = shutil.which("cc") or shutil.which("gcc")
if cc:
    with tempfile.TemporaryDirectory() as tdz:
        so = pathlib.Path(tdz) / "libinflate_fixture.so"
        cproc = subprocess.run(
            [cc, "-O2", "-shared", "-fPIC", "-o", str(so),
             str(ROOT / "Sources/MOMSecureCore/mom_secure_inflate.c"), "-lz"],
            capture_output=True, text=True,
        )
        must(cproc.returncode == 0, "C 解压核心编译失败: " + cproc.stderr.strip()[:200])
        if cproc.returncode == 0:
            lib = ctypes.CDLL(str(so))
            fn = lib.mom_core_inflate_raw
            fn.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
            fn.restype = ctypes.c_bool
            src = opened[4:]
            src_buf = ctypes.create_string_buffer(src, len(src))
            out_buf = ctypes.create_string_buffer(len(plain) + 1)
            produced = ctypes.c_size_t(0)
            ok = fn(ctypes.cast(src_buf, ctypes.c_void_p), len(src),
                    ctypes.cast(out_buf, ctypes.c_void_p), len(plain) + 1, ctypes.byref(produced))
            must(bool(ok) and produced.value == len(plain) and out_buf.raw[:len(plain)] == plain,
                 "C mom_core_inflate_raw 解压 MOM3 载荷失败或输出不一致")
            bad_src = src[:-3]
            bad_buf = ctypes.create_string_buffer(bad_src, len(bad_src))
            produced2 = ctypes.c_size_t(0)
            ok2 = fn(ctypes.cast(bad_buf, ctypes.c_void_p), len(bad_src),
                     ctypes.cast(out_buf, ctypes.c_void_p), len(plain) + 1, ctypes.byref(produced2))
            must(not bool(ok2), "C mom_core_inflate_raw 对截断流未返回失败")

# 6b2. 可疑动态库判定：Apple 系统框架（PDFKit 弱链接的 RevealCore）不能误判为注入库
if cc:
    with tempfile.TemporaryDirectory() as tdg:
        so_guard = pathlib.Path(tdg) / "libimage_guard_fixture.so"
        gproc = subprocess.run(
            [cc, "-O2", "-shared", "-fPIC",
             "-I", str(ROOT / "Sources/MOMSecureCore/include"),
             "-o", str(so_guard),
             str(ROOT / "Sources/MOMSecureCore/mom_image_guard.c")],
            capture_output=True, text=True,
        )
        must(gproc.returncode == 0, "C 动态库路径判定编译失败: " + gproc.stderr.strip()[:200])
        if gproc.returncode == 0:
            glib = ctypes.CDLL(str(so_guard))
            gfn = glib.mom_core_image_path_suspicious
            gfn.argtypes = [ctypes.c_char_p]
            gfn.restype = ctypes.c_bool
            cases = [
                ("/System/Library/PrivateFrameworks/RevealCore.framework/RevealCore", False),
                ("/System/Library/Frameworks/PDFKit.framework/PDFKit", False),
                ("/System/Library/Frameworks/WebKit.framework/WebKit", False),
                ("/usr/lib/swift/libswiftCore.dylib", False),
                ("/System/Cryptexes/OS/System/Library/Frameworks/UIKit.framework/UIKit", False),
                ("/private/preboot/Cryptexes/OS/System/Library/PrivateFrameworks/RevealCore.framework/RevealCore", False),
                ("/Library/MobileSubstrate/DynamicLibraries/Reveal.dylib", True),
                ("/usr/lib/libReveal.dylib", True),
                ("/var/containers/Bundle/Application/X/MOM.app/Frameworks/RevealServer.framework/RevealServer", True),
                ("/private/var/tmp/FridaGadget.dylib", True),
                ("/Applications/Cydia.app/Reveal.dylib", True),
            ]
            for path_text, expected in cases:
                got = bool(gfn(path_text.encode("utf-8")))
                must(got == expected,
                     f"可疑动态库判定不符: {path_text} 期望 {expected} 实际 {got}")

# 6c. LC_RPATH 净化不得制造重复路径（真机崩溃：duplicate LC_RPATH '/usr/lib/swift'）
with tempfile.TemporaryDirectory() as tdr:
    def rpath_cmd(path_text):
        raw = path_text.encode("utf-8") + b"\0"
        size = (12 + len(raw) + 7) // 8 * 8
        return struct.pack("<III", 0x8000001C, size, 12) + raw + b"\0" * (size - 12 - len(raw))
    cmds = (rpath_cmd("/usr/lib/swift") + rpath_cmd("@loader_path")
            + rpath_cmd("/home/user/build/mom-fixture-long-rpath") + rpath_cmd("/opt/swift/usr/lib/swift/linux"))
    hdr = struct.pack("<IIIIIIII", 0xFEEDFACF, 0x0100000C, 0, 2, 4, len(cmds), 0, 0)
    macho = pathlib.Path(tdr) / "MOM"
    macho.write_bytes(hdr + cmds)
    proc = subprocess.run([sys.executable, str(ROOT / "tools/security/sanitize_binary_paths.py"),
                           "--binary", str(macho)], capture_output=True, text=True)
    must(proc.returncode == 0, "LC_RPATH 净化夹具执行失败: " + proc.stderr.strip()[:200])
    if proc.returncode == 0:
        raw = macho.read_bytes()
        ncmds = struct.unpack_from("<I", raw, 16)[0]
        off = 32
        rps = []
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", raw, off)
            if cmd == 0x8000001C:
                po = struct.unpack_from("<I", raw, off + 8)[0]
                rps.append(raw[off + po:off + size].split(b"\0", 1)[0].decode())
            off += size
        must(len(rps) == len(set(rps)), "LC_RPATH 净化后产生重复路径: " + str(rps))
        must(all("/home/" not in rp and "/opt/swift/" not in rp for rp in rps),
             "LC_RPATH 仍含构建机路径: " + str(rps))
        must("/usr/lib/swift" in rps and rps.count("/usr/lib/swift") == 1,
             "原始 /usr/lib/swift 未唯一保留: " + str(rps))

# 7. 图标打包裁剪：打包副本剔除 ios-marketing 1024，源码母版保留；深/浅预览图为 300×300
build_sh = (ROOT / "build_unsigned_ipa.sh").read_text()
for token in ["prune_asset_catalog.py", "MOMDark-1024.png", "MOMLight-1024.png", "resize((300, 300)"]:
    must(token in build_sh, f"build_unsigned_ipa.sh 缺少打包策略步骤: {token}")
with tempfile.TemporaryDirectory() as td:
    dst = pathlib.Path(td) / "Assets.xcassets"
    proc = subprocess.run(
        [sys.executable, str(ROOT / "tools/security/prune_asset_catalog.py"),
         str(ROOT / "Resources/Assets.xcassets"), str(dst)],
        capture_output=True, text=True,
    )
    must(proc.returncode == 0, "裁剪 Asset Catalog 失败: " + proc.stderr.strip())
    for set_name in ("AppIcon", "MOMDark", "MOMLight"):
        set_dir = dst / f"{set_name}.appiconset"
        contents = json.loads((set_dir / "Contents.json").read_text())
        must(all(item.get("idiom") != "ios-marketing" for item in contents.get("images", [])),
             f"{set_name} 打包副本仍含 ios-marketing 图标")
        must(not any(n.endswith("-1024.png") for n in os.listdir(set_dir)),
             f"{set_name} 打包副本仍含 1024 文件")
        src_set = ROOT / "Resources/Assets.xcassets" / f"{set_name}.appiconset"
        must((src_set / f"{set_name}-1024.png").exists(), f"{set_name} 源码 1024 母版被误删")
for name in ("iTunesArtworkDark@2x.png", "iTunesArtworkLight@2x.png"):
    p = ROOT / "Resources/AppIcon" / name
    must(p.is_file() and Image.open(p).size == (300, 300), f"{name} 必须为 300×300")
must(Image.open(ROOT / "Resources/AppIcon/iTunesArtwork@2x.png").size == (1024, 1024),
     "安装器主图标 iTunesArtwork@2x.png 必须保留 1024×1024")

# 8. 真后台（ImmortalizerJailed）静态集成回归
import plistlib as _plistlib
_info = _plistlib.load(open(ROOT / "Info.plist", "rb"))
_modes = _info.get("UIBackgroundModes") or []
must("audio" in _modes and "location" in _modes, "Info.plist 缺少 UIBackgroundModes=audio/location")
must(bool(str(_info.get("NSLocationWhenInUseUsageDescription") or "").strip()),
     "Info.plist 缺少 NSLocationWhenInUseUsageDescription")
must(bool(str(_info.get("NSLocationAlwaysAndWhenInUseUsageDescription") or "").strip()),
     "Info.plist 缺少 NSLocationAlwaysAndWhenInUseUsageDescription")
_sheet_src = (_imm := ROOT / "Sources/ImmortalizerJailed" / "UI" / "IMControlSheetViewController.m").read_text(encoding="utf-8")
_sheet_h = (ROOT / "Sources/ImmortalizerJailed" / "UI" / "IMControlSheetViewController.h").read_text(encoding="utf-8")
must("UITableViewController" in _sheet_h and "UITableViewStyleInsetGrouped" in _sheet_src,
     "真后台面板未改为原生 Inset Grouped 表格")
for _token in ["accessoryView = toggle", "UITableViewCellAccessoryCheckmark",
               "UITableViewCellAccessoryDisclosureIndicator", "preferredFontForTextStyle:",
               "UIColor.systemGroupedBackgroundColor", "popoverPresentationController"]:
    must(_token in _sheet_src, f"真后台面板缺少原生控件/配色: {_token}")
for _bad in ["cardWithContent", "applyCardStyle", "IMStatusCapsuleView", "colorWithAlphaComponent"]:
    must(_bad not in _sheet_src, f"真后台面板仍残留非原生样式: {_bad}")
_orb_src = (ROOT / "Sources/ImmortalizerJailed" / "UI" / "IMOrbWindow.m").read_text(encoding="utf-8")
must("preferredCornerRadius = 24" not in _orb_src and "prefersEdgeAttachedInCompactHeight = YES" in _orb_src,
     "真后台 Sheet 仍使用自定义圆角或未启用原生 Sheet 行为")
_loc_src = (ROOT / "Sources/ImmortalizerJailed" / "KeepAlive" / "IMLocationKeepAlive.m").read_text(encoding="utf-8")
for _token in ["requestWhenInUseAuthorization", "requestAlwaysAuthorization", "wantsAlwaysUpgrade",
               "kCLDistanceFilterNone", "showsBackgroundLocationIndicator = YES",
               "+ (BOOL)isAuthorized", "+ (BOOL)isDenied"]:
    must(_token in _loc_src or _token in (ROOT / "Sources/ImmortalizerJailed" / "KeepAlive" / "IMLocationKeepAlive.h").read_text(encoding="utf-8"),
         f"定位权限流程缺少: {_token}")
_pkg = (ROOT / "Package.swift").read_text()
must('name: "ImmortalizerJailed"' in _pkg and '"ImmortalizerJailed",' in _pkg,
     "Package.swift 未静态集成 ImmortalizerJailed")
_app_swift = (ROOT / "Sources/MOM/App/MOMApp.swift").read_text()
must("import ImmortalizerJailed" in _app_swift and "IMStart()" in _app_swift,
     "MOMApp 未导入或启动内建真后台")
must(_app_swift.find("IMStart()") < _app_swift.find("MOMRuntimeGuard.shared.start()"),
     "IMStart 应在主程序安全守卫之前调用")
_settings = (ROOT / "Sources/MOM/Features/Settings/SettingsSection.swift").read_text()
must("IMPresentControlSheet()" in _settings and 'title: "真后台"' in _settings,
     "设置页缺少真后台控制面板入口")
_imm = ROOT / "Sources/ImmortalizerJailed"
for _rel in ["IMIntegrator.m", "State/IMState.m", "Hooks/IMLifecycleHooks.m",
             "Hooks/IMSceneHooks.m", "Hooks/IMPauseShield.m", "Hooks/IMNotificationHooks.m",
             "KeepAlive/IMKeepAlive.m", "KeepAlive/IMAudioKeepAlive.m",
             "UI/IMOrbWindow.m", "UI/IMControlSheetViewController.m",
             "Support/IMTranslations.inc", "Translations/zh-Hans.json"]:
    must((_imm / _rel).is_file(), f"真后台源码缺失 {_rel}")
must(not any(p.name.startswith("IMUpdateChecker") for p in _imm.rglob("*")),
     "真后台源码残留 IMUpdateChecker")
for _p in _imm.rglob("*"):
    if _p.suffix in (".m", ".h") and _p.is_file():
        must("IMUpdateChecker" not in _p.read_text(errors="ignore"),
             f"真后台文件仍引用 IMUpdateChecker: {_p.name}")
must((ROOT / "Vendor/ImmortalizerJailed-LICENSE").is_file()
     and "GNU GENERAL PUBLIC LICENSE" in (ROOT / "Vendor/ImmortalizerJailed-LICENSE").read_text(),
     "缺少上游 GPLv3 LICENSE 归属文件")
_objc_script = ROOT / "tools/security/obfuscate_objc.py"
must(_objc_script.is_file() and "obfuscate_objc.py" in (ROOT / "tools/security/prepare_build.py").read_text(),
     "构建期未接入 ObjC 类名混淆")
if _objc_script.is_file():
    with tempfile.TemporaryDirectory() as _to:
        _sample = pathlib.Path(_to) / "Sample.m"
        _sample.write_text('#import "IMState.h"\n@interface IMState : NSObject\n@end\n@implementation IMState\n- (void)x { NSString *s = @"IMOrbWindow"; }\n@end\n', encoding="utf-8")
        _op = subprocess.run([sys.executable, str(_objc_script), _to], capture_output=True, text=True)
        _out = _sample.read_text(encoding="utf-8") if _op.returncode == 0 else ""
        must(_op.returncode == 0 and '@interface Z' in _out and '@"Z' in _out
             and '#import "IMState.h"' in _out and '@interface IMState' not in _out,
             "ObjC 类名混淆夹具失败: " + _op.stderr.strip()[:160])

# 9. 检查更新只展示当前版本内容
_update_swift = (ROOT / "Sources/MOM/Features/Settings/UpdateChecker.swift").read_text(encoding="utf-8")
_notes_filter = ROOT / "Sources/MOM/Features/Settings/ReleaseNotesFilter.swift"
must(_notes_filter.is_file(), "缺少 ReleaseNotesFilter.swift")
must("ReleaseNotesFilter.notesOnlyForVersion(rawNotes, version: remoteVersion)" in _update_swift,
     "检查更新未按目标版本过滤更新说明")
_readme_notes = (ROOT / "README.md").read_text(encoding="utf-8")
_notes_lines = [l.strip() for l in _readme_notes.splitlines() if l.strip()]
must(bool(_notes_lines) and _notes_lines[0] == "MOM 0.13.3 更新内容："
     and len([l for l in _notes_lines[1:] if re.match(r"^\d+\.\s", l)]) == 3
     and "LTX 精选" in _readme_notes and "访问权限" in _readme_notes
     and "同版本更新包" in _readme_notes and "独立标识" in _readme_notes
     and "构建号" in _readme_notes and "内容指纹" in _readme_notes
     and "常规扫描" not in _readme_notes,
     "README 更新说明必须只保留当前构建的 LTX 播放与同版本导入三条内容")
if _notes_filter.is_file():
    _swiftc = shutil.which("swiftc") or ("/home/user/.local/bin/swiftc" if pathlib.Path("/home/user/.local/bin/swiftc").exists() else None)
    if _swiftc:
        with tempfile.TemporaryDirectory() as _td:
            _tdp = pathlib.Path(_td)
            _main = _tdp / "main.swift"
            _main.write_text('''import Foundation
func check(_ input: String, _ version: String, _ expected: String, _ name: String) {
    let got = ReleaseNotesFilter.notesOnlyForVersion(input, version: version)
    if got != expected { print("FAIL \\(name): [\\(got)] != [\\(expected)]"); exit(2) }
}
check("MOM 0.13.3 更新内容：\\n1. 新功能\\n2. 修复\\nMOM 0.13.2 更新内容：\\n1. 旧内容\\n", "0.13.3", "MOM 0.13.3 更新内容：\\n1. 新功能\\n2. 修复", "multi-current")
check("MOM 0.13.3 更新内容：\\n1. 新功能\\nMOM 0.13.2 更新内容：\\n1. 旧内容\\n", "0.13.2", "MOM 0.13.2 更新内容：\\n1. 旧内容", "multi-old")
check("v0.13.3\\n1. 修复", "0.13.3", "v0.13.3\\n1. 修复", "v-prefix")
check("MOM 0.13.3 更新内容：\\n1. 新功能\\n0.13.2 更新内容：\\n1. 旧", "0.13.4", "", "missing-version")
check("没有版本标题的说明", "0.13.3", "没有版本标题的说明", "plain")
print("FILTER_OK")
''', encoding="utf-8")
            _bin = _tdp / "filter_test"
            _cp = subprocess.run([_swiftc, str(_notes_filter), str(_main), "-o", str(_bin)],
                                 capture_output=True, text=True)
            _rp = subprocess.run([str(_bin)], capture_output=True, text=True) if _cp.returncode == 0 else _cp
            must(_cp.returncode == 0 and _rp.returncode == 0 and "FILTER_OK" in _rp.stdout,
                 "ReleaseNotesFilter 版本过滤夹具失败: " + (_cp.stderr or _rp.stderr or _rp.stdout).strip()[:200])

# 10. 快闪播放恢复（只显示第一帧修复）静态与策略夹具
_flash_dir = ROOT / "Sources/MOMFlash"
_flash_policy = _flash_dir / "FlashPlaybackPolicy.swift"
_flash_cache = _flash_dir / "FlashVideoCache.swift"
_flash_cell = _flash_dir / "FlashCell.swift"
must(_flash_policy.is_file(), "缺少 FlashPlaybackPolicy.swift")
_flash_policy_text = _flash_policy.read_text(encoding="utf-8") if _flash_policy.is_file() else ""
_flash_cache_text = _flash_cache.read_text(encoding="utf-8")
_flash_cell_text = _flash_cell.read_text(encoding="utf-8")
for _token in ["forwardBufferSeconds: TimeInterval = 4.0", "maxCachedPlaybacks = 3",
               "stallTickLimit = 16", "recoveryCooldown: TimeInterval = 4.0"]:
    must(_token in _flash_policy_text, f"FlashPlaybackPolicy 缺少策略常量: {_token}")
for _token in ["automaticallyWaitsToMinimizeStalling = true",
               "FlashPlaybackPolicy.maxCachedPlaybacks",
               "FlashPlaybackPolicy.forwardBufferSeconds",
               "func reload(for url: URL) -> Playback",
               "if !isBroken(existing)"]:
    must(_token in _flash_cache_text, f"FlashVideoCache 缺少播放修复: {_token}")
must("playImmediately(atRate" not in _flash_cache_text and "playImmediately(atRate" not in _flash_cell_text,
     "快闪仍使用立即播放 API 会跳过缓冲卡死首帧")
for _token in ["monitorPlayback", "recoverPlayback", "resumeAfterForeground",
               "UIApplication.didBecomeActiveNotification",
               "readyObservation?.invalidate()", "playerLayer?.player = nil",
               "FlashPlaybackPolicy.stallTickLimit",
               "FlashPlaybackPolicy.recoveryCooldown",
               "FlashVideoAssetCache.shared.reload(for: item.videoURL)",
               'MOMRuntimeLog.log("[Flash]']:
    must(_token in _flash_cell_text, f"FlashCell 缺少播放恢复逻辑: {_token}")
must("isPaused = player.rate == 0" not in _flash_cell_text,
     "FlashCell 仍把缓冲等待误判为用户暂停")
if _swiftc and _flash_policy.is_file():
    with tempfile.TemporaryDirectory() as _td:
        _tdp = pathlib.Path(_td)
        _main = _tdp / "main.swift"
        _main.write_text('''import Foundation
func expect(_ cond: Bool, _ name: String) {
    if !cond { print("FAIL \\(name)"); exit(2) }
}
expect(FlashPlaybackPolicy.forwardBufferSeconds == 4.0, "buffer-4s")
expect(FlashPlaybackPolicy.maxCachedPlaybacks == 3, "max-3")
expect(FlashPlaybackPolicy.stallTickLimit == 16, "stall-16")
expect(FlashPlaybackPolicy.recoveryCooldown == 4.0, "cooldown-4s")
expect(FlashPlaybackPolicy.decision(status: .playing, isUserPaused: false, stallTicks: 99, sinceLastRecovery: nil) == .none, "playing")
expect(FlashPlaybackPolicy.decision(status: .waiting, isUserPaused: false, stallTicks: 15, sinceLastRecovery: nil) == .none, "below-limit")
expect(FlashPlaybackPolicy.decision(status: .waiting, isUserPaused: false, stallTicks: 16, sinceLastRecovery: nil) == .recover, "timeout")
expect(FlashPlaybackPolicy.decision(status: .waiting, isUserPaused: true, stallTicks: 99, sinceLastRecovery: nil) == .none, "user-paused")
expect(FlashPlaybackPolicy.decision(status: .waiting, isUserPaused: false, stallTicks: 20, sinceLastRecovery: 1.0) == .none, "cooldown")
expect(FlashPlaybackPolicy.decision(status: .waiting, isUserPaused: false, stallTicks: 20, sinceLastRecovery: 4.0) == .recover, "cooldown-passed")
expect(FlashPlaybackPolicy.decision(status: .paused, isUserPaused: false, stallTicks: 0, sinceLastRecovery: nil) == .resume, "auto-resume")
expect(FlashPlaybackPolicy.decision(status: .paused, isUserPaused: true, stallTicks: 0, sinceLastRecovery: nil) == .none, "user-pause")
print("FLASH_POLICY_OK")
''', encoding="utf-8")
        _bin = _tdp / "flash_policy_test"
        _cp = subprocess.run([_swiftc, str(_flash_policy), str(_main), "-o", str(_bin)],
                             capture_output=True, text=True)
        _rp = subprocess.run([str(_bin)], capture_output=True, text=True) if _cp.returncode == 0 else _cp
        must(_cp.returncode == 0 and _rp.returncode == 0 and "FLASH_POLICY_OK" in _rp.stdout,
             "FlashPlaybackPolicy 状态夹具失败: " + (_cp.stderr or _rp.stderr or _rp.stdout).strip()[:200])

# 11. 115 多通道上传策略与通道闸门夹具 + 真后台原生面板/定位权限静态回归
_upload_policy = ROOT / "Sources/MOMPeach" / "Peach115UploadPolicy.swift"
_upload_coord = ROOT / "Sources/MOMPeach" / "Peach115UploadCoordinator.swift"
_strm_core = ROOT / "Sources/MOMPeach" / "PeachSTRMIndex.swift"
_strm_svc = ROOT / "Sources/MOMPeach" / "PeachSTRMIndexService.swift"
must(_upload_policy.is_file(), "缺少 Peach115UploadPolicy.swift")
_policy_src = _upload_policy.read_text(encoding="utf-8") if _upload_policy.is_file() else ""
for _token in ["defaultChannels = 4", "maximumChannels = 6", "maximumInitLanes = 2",
               "initLaneGap: TimeInterval = 1.5", "effectiveChannels(configured: Int, memoryCap: Int)",
               "public actor Peach115UploadChannelGate"]:
    must(_token in _policy_src, f"上传通道策略缺少: {_token}")
_coord_src = _upload_coord.read_text(encoding="utf-8")
for _token in ["Peach115UploadChannelGate(limit:", "private actor PeachUploadTicketStore",
               "await ticketStore.reusableTicket(accountID: accountID, directoryID: directoryID)",
               "let channels = self.effectiveChannelCount()", "group.cancelAll()", "pipelineSettingsDidChange"]:
    must(_token in _coord_src, f"115 上传协调器缺少多通道逻辑: {_token}")
must("let concurrency = 1" not in _coord_src, "115 上传协调器仍硬编码单文件串行")
must("item.state = .failed" in _coord_src and "failed.append(name)" in _coord_src,
     "115 上传协调器非限流失败保留失败态逻辑缺失")
_strm_src = _strm_core.read_text(encoding="utf-8")
for _token in ["private var nextCommitSlots: [TimeInterval]",
               "while let (entry, result) = await group.next()",
               "maxConcurrency: Int = PeachSTRMIndexGenerator.uploadConcurrency",
               "let channels = max(1, min(Peach115UploadPolicy.maximumChannels, maxConcurrency))"]:
    must(_token in _strm_src, f"STRM 上传缺少多通道逻辑: {_token}")
must("maxConcurrency: channels" in _strm_svc.read_text(encoding="utf-8"),
     "STRM 上传服务未传入有效并发通道")
_models_src = (ROOT / "Sources/MOMPeach" / "PeachModels.swift").read_text(encoding="utf-8")
must("uploadConcurrencyPolicyVersion" in _models_src and "public var maxUploadConcurrent: Int = 4" in _models_src,
     "上传并发设置默认值/迁移版本缺失")
_mem_src = (ROOT / "Sources/MOMPeach" / "PeachMemoryGovernor.swift").read_text(encoding="utf-8")
must("min(Peach115UploadPolicy.maximumChannels, usable / 32)" in _mem_src,
     "内存守卫上传并发上限未放宽到 6 路")
if _swiftc and _upload_policy.is_file():
    with tempfile.TemporaryDirectory() as _td:
        _tdp = pathlib.Path(_td)
        _main = _tdp / "main.swift"
        _main.write_text('''import Foundation
func expect(_ cond: Bool, _ name: String) {
    if !cond { print("FAIL \\(name)"); exit(2) }
}
expect(Peach115UploadPolicy.defaultChannels == 4, "default-4")
expect(Peach115UploadPolicy.maximumChannels == 6, "max-6")
expect(Peach115UploadPolicy.minimumChannels == 1, "min-1")
expect(Peach115UploadPolicy.maximumInitLanes == 2, "init-lanes-2")
expect(Peach115UploadPolicy.initLaneGap == 1.5, "init-gap-1.5")
expect(Peach115UploadPolicy.rateLimitPause == 120.0, "pause-120")
expect(Peach115UploadPolicy.clampedConfiguredChannels(0) == 1, "clamp-low")
expect(Peach115UploadPolicy.clampedConfiguredChannels(99) == 6, "clamp-high")
expect(Peach115UploadPolicy.effectiveChannels(configured: 6, memoryCap: 3) == 3, "effective-memory")
expect(Peach115UploadPolicy.effectiveChannels(configured: 4, memoryCap: 6) == 4, "effective-setting")
expect(Peach115UploadPolicy.effectiveChannels(configured: 6, memoryCap: 1) == 1, "effective-pressure")
expect(Peach115UploadPolicy.initLaneCount(channels: 4) == 2, "lanes-4")
expect(Peach115UploadPolicy.initLaneCount(channels: 1) == 1, "lanes-1")
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var peak = 0
    func enter() { lock.lock(); value += 1; if value > peak { peak = value }; lock.unlock() }
    func leave() { lock.lock(); value -= 1; lock.unlock() }
    func snapshot() -> (Int, Int) { lock.lock(); defer { lock.unlock() }; return (value, peak) }
}
let gate = Peach115UploadChannelGate(limit: 3)
let counter = Counter()
let group = DispatchGroup()
for _ in 0..<9 {
    group.enter()
    Task {
        await gate.acquire()
        counter.enter()
        try? await Task.sleep(nanoseconds: 30_000_000)
        counter.leave()
        await gate.release()
        group.leave()
    }
}
let waitResult = group.wait(timeout: .now() + 3.0)
expect(waitResult == .success, "gate-completes")
expect(counter.snapshot().0 == 0, "gate-released")
expect(counter.snapshot().1 <= 3 && counter.snapshot().1 >= 1, "gate-limit-3")
print("UPLOAD_POLICY_OK")
''', encoding="utf-8")
        _bin = _tdp / "upload_policy_test"
        _cp = subprocess.run([_swiftc, str(_upload_policy), str(_main), "-o", str(_bin)],
                             capture_output=True, text=True)
        _rp = subprocess.run([str(_bin)], capture_output=True, text=True) if _cp.returncode == 0 else _cp
        must(_cp.returncode == 0 and _rp.returncode == 0 and "UPLOAD_POLICY_OK" in _rp.stdout,
             "Peach115UploadPolicy 通道夹具失败: " + (_cp.stderr or _rp.stderr or _rp.stdout).strip()[:240])

# 12. JavDay/JavRanking 详情 DOM 复用：性能修复的静态结构与证据绑定夹具
_perf_parser = (ROOT / "Sources/MOMJav/JavHTMLParser.swift").read_text(encoding="utf-8")
for _token in ['metaContent(doc, property: "og:title")',
               'metaContent(doc, property: "og:image")',
               'parseJavRankingMagnetEntries(html, document: doc)',
               'public static func parseJavRankingMagnetEntries(_ html: String) -> (links: [String], tags: [String: [String]])']:
    must(_token in _perf_parser, f"详情 DOM 复用回归: {_token}")
must("metaContent(_ html: String, property: String)" not in _perf_parser,
     "详情 meta 仍按字段重复构建整页 DOM")
_perf_root = ROOT / "gates/performance/jav-dom-reuse"
_perf_verdict = json.loads((_perf_root / "verdict.json").read_text(encoding="utf-8"))
_perf_experiment = json.loads((_perf_root / "experiment.json").read_text(encoding="utf-8"))
_perf_sha = hashlib.sha256((ROOT / "Sources/MOMJav/JavHTMLParser.swift").read_bytes()).hexdigest()
must(_perf_verdict.get("verdict") == "ACCEPT"
     and _perf_experiment["variants"]["candidate"]["parser_sha256"] == _perf_sha,
     "详情 DOM 性能 ACCEPT 证据未绑定当前解析器")
must(all(item["lower"] > 0.30 for item in _perf_verdict["workloads"].values()),
     "详情 DOM 性能改善的 95% 区间下界未超过预登记 30% 门槛")
must((ROOT / "tools/performance/jav_dom_reuse/guard.py").is_file(),
     "缺少 DOM 复用轻量正确性守卫")

# 13. Cloud 前后端正确性修复与真实回归证据随发布源码保留
_cloud_root = ROOT.parent / "MOM-Cloud"
_cloud_app = (_cloud_root / "frontend/src/App.tsx").read_text(encoding="utf-8")
_cloud_highlights = (_cloud_root / "frontend/src/LtxHighlightsPanel.tsx").read_text(encoding="utf-8")
_cloud_backend = (_cloud_root / "backend/src/index.ts").read_text(encoding="utf-8")
for _token in ['Promise.allSettled([api.ltxItems',
               'if (settled[2].status === "fulfilled") setJavCount',
               'if (settled[3].status === "fulfilled") setLtxCount']:
    must(_token in _cloud_app, f"Cloud 概览/LTX 独立结果合同缺失: {_token}")
must("setJavCount(javStats?.works ?? 0)" not in _cloud_app,
     "Cloud 概览仍存在统计失败归零")
must("generationRef.current === generation" in _cloud_highlights
     and "if (!isCurrent()) return" in _cloud_highlights,
     "Cloud 高分推荐缺少旧请求与旧动作归属保护")
must("单个外部坏链接不应中断整页搜索" in _cloud_backend,
     "123AV 搜索缺少畸形外链恢复")
for _rel in ["frontend/src/__tests__/App.regression.test.tsx",
             "frontend/src/__tests__/LtxHighlightsPanel.regression.test.tsx",
             "backend/tests/av123-parser-regression.test.mjs", "REGRESSIONS.md"]:
    must((_cloud_root / _rel).is_file(), f"Cloud 回归/边界文档未随源码交付: {_rel}")
_cloud_package = json.loads((_cloud_root / "package.json").read_text(encoding="utf-8"))
_frontend_package = json.loads((_cloud_root / "frontend/package.json").read_text(encoding="utf-8"))
must("localtunnel" not in _cloud_package.get("dependencies", {})
     and _cloud_package.get("devDependencies", {}).get("localtunnel") == "^2.0.2"
     and _cloud_package.get("scripts", {}).get("lt") == "lt --port 5000 --subdomain mom-cloud",
     "localtunnel 开发依赖分类或原 lt 命令回退")
must(_frontend_package.get("devDependencies", {}).get("vite") == "^8.4.6"
     and _frontend_package.get("devDependencies", {}).get("vitest") == "^5.1.2"
     and _frontend_package.get("devDependencies", {}).get("jsdom") == "^31.3.0",
     "Cloud 安全构建/测试工具链版本回退")

if errors:
    print("SECURITY_FIXTURE_FAIL")
    for e in errors:
        print(" -", e)
    sys.exit(1)
print("SECURITY_FIXTURE_PASS")
