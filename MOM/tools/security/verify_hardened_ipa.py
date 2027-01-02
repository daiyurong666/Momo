#!/usr/bin/env python3
"""IPA 安全加固门禁：明文泄露、资源改名加密、符号裁剪、完整性指纹与全包封印校验。"""
import argparse
import hashlib
import json
import os
import plistlib
import shutil
import struct
import subprocess
import tempfile
import zipfile
import zlib

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MAGIC = b"MOM1"
MAGIC_DEFLATE = b"MOM3"
PASS = 0
FAIL = 0
FAILED = []


def ok(name):
    global PASS
    PASS += 1
    print("  \033[32m✓\033[0m " + name)


def bad(name, detail=""):
    global FAIL
    FAIL += 1
    FAILED.append(name)
    print("  \033[31m✗\033[0m %s%s" % (name, ("   ← " + detail) if detail else ""))


def check(cond, name, detail=""):
    if cond:
        ok(name)
    else:
        bad(name, detail)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_slice(data):
    return hashlib.sha256(data).hexdigest()


def section_range(data, segment, section):
    if len(data) < 32 or struct.unpack_from("<I", data, 0)[0] != 0xFEEDFACF:
        return None
    ncmds = struct.unpack_from("<I", data, 16)[0]
    off = 32
    for _ in range(ncmds):
        if off + 8 > len(data):
            return None
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmdsize < 8 or off + cmdsize > len(data):
            return None
        if cmd == 0x19 and cmdsize >= 72:
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            so = off + 72
            for _ in range(nsects):
                if so + 80 > off + cmdsize:
                    break
                sect = data[so:so + 16].split(b"\0", 1)[0].decode("utf-8", "ignore")
                seg = data[so + 16:so + 32].split(b"\0", 1)[0].decode("utf-8", "ignore")
                if sect == section and seg == segment:
                    size = struct.unpack_from("<Q", data, so + 40)[0]
                    file_off = struct.unpack_from("<I", data, so + 48)[0]
                    if file_off + size <= len(data):
                        return file_off, file_off + size
                so += 80
        off += cmdsize
    return None


def marker_hash(binary, marker):
    idx = binary.find(marker)
    if idx < 0:
        return None
    tail = binary[idx + len(marker):idx + len(marker) + 64]
    if len(tail) != 64:
        return None
    return tail.decode("ascii", "ignore")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--ipa", required=True)
    ap.add_argument("--work", required=True)
    args = ap.parse_args()
    root = os.path.abspath(args.root)
    ipa = os.path.abspath(args.ipa)
    work = os.path.abspath(args.work)
    plan = json.load(open(os.path.join(work, "plan.json"), encoding="utf-8"))
    vault_key = bytes.fromhex(plan["vault_key_hex"])

    tmp = tempfile.mkdtemp(prefix="mom_hardening_gate_")
    try:
        with zipfile.ZipFile(ipa) as zf:
            bad_member = zf.testzip()
            check(bad_member is None, "H001 IPA zip 结构完整", str(bad_member))
            zf.extractall(tmp)
        app_candidates = []
        for dirpath, dirnames, _ in os.walk(os.path.join(tmp, "Payload")):
            for d in dirnames:
                if d.endswith(".app"):
                    app_candidates.append(os.path.join(dirpath, d))
        check(len(app_candidates) == 1, "H002 IPA 仅包含一个 App 包", str(app_candidates))
        app = app_candidates[0]
        binary_path = os.path.join(app, "MOM")
        check(os.path.isfile(binary_path), "H003 主可执行文件存在")
        binary = open(binary_path, "rb").read()
        info = plistlib.load(open(os.path.join(app, "Info.plist"), "rb"))

        # 1. 明文密钥与关键配置
        secrets_path = os.path.join(root, "tools/security/secrets.enc")
        key_path = os.path.join(root, ".mom_build.key")
        passphrase = os.environ.get("MOM_SECRETS_PASSPHRASE", "").strip() or open(key_path).read().strip()
        sec_key = hashlib.sha256(passphrase.encode()).digest()
        sec_raw = open(secrets_path, "rb").read()
        secrets = json.loads(AESGCM(sec_key).decrypt(sec_raw[7:19], sec_raw[19:], b"mom-secrets-v1").decode())
        hub_key = str(secrets.get("hub_access_key", ""))
        check(hub_key.startswith("hgak_") and len(hub_key) >= 24,
              "H034 内置 Hub 密钥已恢复并仅加密存放在 secrets.enc")
        secrets_to_hide = [secrets["cloud_base_url"], secrets["cloud_fallback_url"], secrets["hub_base_url"]]
        if hub_key:
            secrets_to_hide.append(hub_key)
        # 同时检查二进制与全部文本/plist/资源
        all_files = []
        for dirpath, _, filenames in os.walk(app):
            for n in filenames:
                all_files.append(os.path.join(dirpath, n))
        leaked = []
        for value in secrets_to_hide:
            needle = value.encode()
            for path in all_files:
                if path == os.path.join(app, "Info.plist"):
                    continue
                data = open(path, "rb").read()
                if needle in data:
                    leaked.append((os.path.relpath(path, app), value))
                    break
        check(not leaked, "H004 IPA 无明文 Hub 密钥/核心接口域名", str(leaked[:2]))
        check("MOMHubAccessKey" not in info, "H005 Info.plist 不含 MOMHubAccessKey")
        source_info = plistlib.load(open(os.path.join(root, "Info.plist"), "rb"))
        check(info.get("CFBundleShortVersionString") == source_info.get("CFBundleShortVersionString")
              and str(info.get("CFBundleVersion")) == str(source_info.get("CFBundleVersion")),
              "H006 构建版本与源码版本一致",
              "%s / %s" % (info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")))
        # 密钥格式扫描（允许界面提示短前缀 hgak_…，不允许完整 key）
        import re
        key_hits = []
        for path in all_files:
            if not os.path.isfile(path):
                continue
            data = open(path, "rb").read()
            if re.search(rb"hgak_[A-Za-z0-9]{20,}", data):
                key_hits.append(os.path.relpath(path, app))
        check(not key_hits, "H007 IPA 无 hgak_ 完整格式密钥", str(key_hits[:3]))

        # 2. 清晰符号/类名/方法名
        hidden_names = [b"HubCatalogClient", b"HubCatalogView", b"SubscriptionError", b"MOMCloudConfig",
                        b"MOMResourceVault", b"MOMIntegrityGuard", b"MOMSecureConfig", b"MOMVaultCrypto",
                        b"MOMIntegritySeal", b"MOMAppDelegate", b"HubStore", b"requestTicket", b"unlockSource",
                        b"MOMAtRestVault", b"MOMCaptureGuard", b"MOMTrustPolicy", b"MOMTrustedSessionDelegate",
                        b"MOMAppAttest", b"MOMStrBox", b"MOMSecureCore", b"mom_core_probe_environment"]
        name_hits = [n.decode() for n in hidden_names if n in binary]
        check(not name_hits, "H008 二进制不含清晰类型/方法名", ",".join(name_hits))
        check(b"View.task @ MOMHub/HubCatalogView.swift" not in binary, "H009 源码文件名已扰动")
        check(b"/.hardening/" not in binary and b"/home/user/" not in binary, "H010 二进制不含构建机路径")
        # /private/preboot/Cryptexes/ 是 iOS 系统 Cryptex 框架的合法运行时路径，
        # 排除后再检查 /private/，避免把系统框架路径误判为构建机路径。
        path_probe = binary.replace(b"/private/preboot/Cryptexes/", b"")
        path_hits = [p.decode() for p in (b"/opt/swift/", b"/Users/", b"/private/") if p in path_probe]
        check(not path_hits, "H032 二进制不含工具链绝对路径", ",".join(path_hits))
        # dyld 遇到重复 LC_RPATH 会在 main 之前直接 SIGABRT（duplicate LC_RPATH）。
        rpath_values = []
        rp_ncmds = struct.unpack_from("<I", binary, 16)[0]
        rp_off = 32
        for _ in range(rp_ncmds):
            rp_cmd, rp_size = struct.unpack_from("<II", binary, rp_off)
            if rp_cmd == 0x8000001C:
                rp_po = struct.unpack_from("<I", binary, rp_off + 8)[0]
                rpath_values.append(binary[rp_off + rp_po:rp_off + rp_size].split(b"\0", 1)[0].decode("utf-8", "replace"))
            rp_off += rp_size
        dup_rpaths = sorted({r for r in rpath_values if rpath_values.count(r) > 1})
        check(not dup_rpaths, "H041 二进制无重复 LC_RPATH（避免 dyld 启动中止）", ",".join(dup_rpaths))
        check(info.get("CFBundleIdentifier") == "com.hzs.mom", "H033 Bundle ID 保持正式值",
              str(info.get("CFBundleIdentifier")))
        cloak_path = os.path.join(work, "swift_cloak.json")
        cloak = json.load(open(cloak_path, encoding="utf-8")) if os.path.isfile(cloak_path) else {}
        check(int(cloak.get("encrypted_strings", 0)) >= 8000,
              "H034b 通用字符串字面量构建期加密已生效",
              str(cloak.get("encrypted_strings")))
        check(int(cloak.get("string_boxes", 0)) >= 15,
              "H034c 各模块字符串解密桥接已注入",
              str(cloak.get("string_boxes")))
        nm_bin = "/home/user/opt/swift/usr/bin/llvm-nm"
        if os.path.exists(nm_bin):
            out = subprocess.run([nm_bin, binary_path], capture_output=True, text=True).stdout
            defined = [ln for ln in out.splitlines() if ln.strip() and " U " not in ln]
            check(len(defined) <= 1 and all("__mh_execute_header" in ln for ln in defined),
                  "H011 符号表已裁剪（仅保留入口头）", str(defined[:3]))
        else:
            check(struct.unpack_from("<I", binary, 0)[0] == 0xFEEDFACF, "H011 Mach-O 结构有效")

        # 3. 资源改名/目录扰动/加密/JS 混淆
        for old in plan["cleanup"] + plan.get("remove_dirs", []):
            check(not os.path.exists(os.path.join(app, old)), "H012 旧明文资源已移除: " + old)
        check(not any(p.endswith(".js") for p in all_files), "H013 IPA 无明文 JS 文件")
        for logical, entry in plan["entries"].items():
            p = os.path.join(app, entry["path"])
            present = os.path.exists(p)
            check(present, "H014 加密资源存在: " + logical)
            if present:
                check(entry["path"].startswith("R/") or "/R/" in entry["path"], "H015 资源路径已扰动: " + logical)
                check(sha256_file(p) == entry["sha256"], "H016 加密资源哈希一致: " + logical)
                # 旧资源名不得出现在新路径中
                check(not any(old_name in entry["path"] for old_name in ("SeedSources", "LTXCatalog", "webruntime")),
                      "H017 资源路径不含旧名称: " + logical)
        check(all(e["encrypted"] for e in plan["entries"].values()), "H018 所有保险库资源均加密")
        check(sum(1 for e in plan["entries"].values() if e.get("js_obfuscated")) >= 4, "H019 BOX 运行时 JS 已混淆并加密")

        # 3b. 先压缩再加密（MOM3：4 字节大端长度 + raw DEFLATE）与资源体积门禁
        vault_failures = []
        deflated_logicals = []
        declared_failures = []
        for logical, entry in plan["entries"].items():
            p = os.path.join(app, entry["path"])
            if not os.path.isfile(p):
                vault_failures.append(logical + ":missing")
                continue
            try:
                raw = open(p, "rb").read()
                prefix = raw[:4]
                if prefix not in (MAGIC, MAGIC_DEFLATE):
                    raise ValueError("unknown magic")
                package_body = AESGCM(vault_key).decrypt(raw[4:16], raw[16:], None)
                if prefix == MAGIC_DEFLATE:
                    if len(package_body) <= 4:
                        raise ValueError("MOM3 missing length header")
                    declared = int.from_bytes(package_body[:4], "big")
                    obj = zlib.decompressobj(-15)
                    plain = obj.decompress(package_body[4:]) + obj.flush()
                    if obj.unused_data or obj.unconsumed_tail or not obj.eof:
                        raise ValueError("deflate trailing data")
                    if declared != len(plain) or declared != entry.get("plain_size"):
                        declared_failures.append(logical + ":%d!=%d" % (declared, len(plain)))
                    deflated_logicals.append(logical)
                else:
                    plain = package_body
                expected_plain = entry.get("plain_sha256")
                if not expected_plain or hashlib.sha256(plain).hexdigest() != expected_plain:
                    raise ValueError("plain sha mismatch")
            except Exception as exc:
                vault_failures.append(logical + ":" + str(exc))
        check(not vault_failures, "H035 加密资源可解密/解压且明文哈希一致", str(vault_failures[:2]))
        check(not declared_failures, "H040 MOM3 明文长度头与实际解压一致", str(declared_failures[:2]))
        big_entries = [plan["entries"].get(k, {}) for k in ("data/LTXCatalog", "data/renwuhb-index")]
        check(len(deflated_logicals) >= 2 and all(e.get("compressed") for e in big_entries)
              and big_entries[0].get("size", 1 << 30) <= 2_000_000
              and big_entries[1].get("size", 1 << 30) <= 400_000,
              "H036 大体积 JSON 资源采用先压缩再加密（MOM3）",
              "deflated=%d ltx=%s renwuhb=%s" % (
                  len(deflated_logicals), big_entries[0].get("size"), big_entries[1].get("size")))
        vault_bytes = sum(e["size"] for e in plan["entries"].values())
        check(vault_bytes <= 4_300_000, "H037 加密资源总体积受控（压缩后密文）", str(vault_bytes))

        # 3c. 图标打包策略：Assets.car 不含 1024 marketing，深/浅预览缩到 300
        from PIL import Image
        car_path = os.path.join(app, "Assets.car")
        car_size = os.path.getsize(car_path) if os.path.isfile(car_path) else 0
        check(0 < car_size <= 3_000_000, "H038 Assets.car 已剔除 ios-marketing 1024 图标", str(car_size))
        primary_art = os.path.join(app, "iTunesArtwork@2x.png")
        preview_ok = False
        if os.path.isfile(primary_art) and Image.open(primary_art).size == (1024, 1024):
            preview_ok = True
            for name in ("iTunesArtworkDark@2x.png", "iTunesArtworkLight@2x.png"):
                p = os.path.join(app, name)
                if not os.path.isfile(p) or Image.open(p).size != (300, 300):
                    preview_ok = False
                    break
        check(preview_ok, "H039 安装器主图标 1024 保留，深/浅预览图缩为 300×300",
              "primary=%s" % (os.path.getsize(primary_art) if os.path.isfile(primary_art) else "missing"))

        # 4. 完整性指纹与封印
        text_expected = marker_hash(binary, b"MOM_SEAL_TEXT_SHA256_")
        bundle_expected = marker_hash(binary, b"MOM_SEAL_BUNDLE_SHA256_")
        check(text_expected is not None and text_expected != "0" * 64, "H020 代码指纹占位符已注入")
        check(bundle_expected is not None and bundle_expected != "0" * 64, "H021 资源封印指纹占位符已注入")
        rng = section_range(binary, "__TEXT", "__text")
        check(rng is not None, "H022 可定位 __TEXT,__text")
        if rng and text_expected:
            actual_text = sha256_slice(binary[rng[0]:rng[1]])
            check(actual_text == text_expected, "H023 __TEXT,__text 哈希与注入指纹一致",
                  actual_text[:16] + " != " + text_expected[:16])
        seal_path = plan["seal_path"]
        seal_abs = os.path.join(app, seal_path)
        check(os.path.isfile(seal_abs), "H024 资源封印文件存在并位于扰动目录")
        if os.path.isfile(seal_abs) and bundle_expected:
            seal_raw = open(seal_abs, "rb").read()
            check(sha256_slice(seal_raw) == bundle_expected, "H025 资源封印哈希与注入指纹一致")
            try:
                plain = AESGCM(vault_key).decrypt(seal_raw[4:16], seal_raw[16:], None)
                seal = json.loads(plain.decode())
                recorded = {item["p"]: item["h"] for item in seal["files"]}
                mismatch = []
                for rel, h in recorded.items():
                    p = os.path.join(app, rel)
                    if not os.path.isfile(p) or sha256_file(p) != h:
                        mismatch.append(rel)
                check(not mismatch, "H026 封印内全部文件哈希一致", str(mismatch[:3]))
                actual = set()
                for dirpath, _, filenames in os.walk(app):
                    for n in filenames:
                        rel = os.path.relpath(os.path.join(dirpath, n), app).replace(os.sep, "/")
                        if rel in ("MOM", seal_path) or rel.startswith("._") or n == ".DS_Store":
                            continue
                        actual.add(rel)
                extra = sorted(actual - set(recorded.keys()))
                missing = sorted(set(recorded.keys()) - actual)
                check(not extra and not missing, "H027 文件结构与封印清单一致", "extra=%s missing=%s" % (extra[:2], missing[:2]))
            except Exception as exc:
                bad("H026 封印可解密解析", str(exc))
        # 4b. 可疑动态库判定必须走 C 统一入口并豁免 Apple 系统路径（避免 RevealCore 误报）
        sec_src = open(os.path.join(root, "Sources/MOMSecurity/MOMSecurity.swift"), encoding="utf-8").read()
        guard_src = open(os.path.join(root, "Sources/MOMSecureCore/mom_image_guard.c"), encoding="utf-8").read()
        check("mom_core_image_path_suspicious(raw)" in sec_src
              and '"shadowrocket"' not in sec_src,
              "H042 Swift 可疑动态库判定统一调用 C 路径过滤（无本地宽泛关键字表）")
        check("mom_core_image_path_suspicious" in guard_src
              and "/System/Library/" in guard_src
              and "RevealCore" in guard_src,
              "H043 C 动态库路径判定豁免 /System/Library（含 RevealCore 正常系统框架）")
        normalizer_ok = ("private static func sealedDigest" in sec_src
                         and "value.removeFirst(marker.count)" in sec_src
                         and "value.count != 64" in sec_src)
        check(normalizer_ok and 'marker: "MOM_SEAL_TEXT_SHA256_"' in sec_src,
              "H044 运行期剥离代码指纹占位前缀后再校验 64 位长度")
        check(normalizer_ok and 'marker: "MOM_SEAL_BUNDLE_SHA256_"' in sec_src,
              "H045 运行期剥离资源封印占位前缀后再校验 64 位长度")
        modes = info.get("UIBackgroundModes") or []
        when_desc = str(info.get("NSLocationWhenInUseUsageDescription") or "").strip()
        always_desc = str(info.get("NSLocationAlwaysAndWhenInUseUsageDescription") or "").strip()
        check(isinstance(modes, list) and "audio" in modes and "location" in modes
              and bool(when_desc) and bool(always_desc),
              "H046 Info.plist 声明 UIBackgroundModes=audio+location 及定位用途说明", str(modes))
        injected_libs = [os.path.relpath(p, app) for p in all_files
                         if p.endswith((".dylib", ".framework")) or "/Frameworks/" in p]
        check(not injected_libs,
              "H047 内建真后台静态编入主程序（IPA 无额外 dylib/Frameworks）", str(injected_libs[:3]))
        im_names = [b"IMState", b"IMKeepAlive", b"IMAudioKeepAlive", b"IMPiPKeepAlive",
                    b"IMLocationKeepAlive", b"IMBackgroundTaskKeepAlive", b"IMSceneHooks",
                    b"IMLifecycleHooks", b"IMPauseShield", b"IMNotificationHooks",
                    b"IMOrbWindow", b"IMControlSheetViewController", b"IMDiagnosticsSheetViewController",
                    b"IMControlHeaderCell", b"IMControlRow", b"IMLocationPermissionProxy"]
        im_hits = [n.decode() for n in im_names if n in binary]
        check(not im_hits, "H048 真后台 ObjC 类名已构建期混淆", ",".join(im_hits))
        # 5. 禁止调试/源码残留
        forbidden = [p for p in all_files if p.endswith((".dSYM", ".swiftmodule", ".swift", ".map"))]
        check(not forbidden, "H028 IPA 无 dSYM/源码/sourcemap 残留", str(forbidden[:3]))
        check(not os.path.exists(os.path.join(app, "MOM_MOMBox.bundle", "BOXRuntime")), "H029 BOX 旧资源层级已移除")
        # 6. 关键图标/Info.plist 仍可用
        check(os.path.exists(os.path.join(app, "Assets.car")), "H030 Assets.car 保留")
        check(all(os.path.exists(os.path.join(app, n + "@2x.png")) or os.path.exists(os.path.join(app, n + "@3x.png"))
                  for n in ["AppIcon60x60", "AppIcon40x40"]), "H031 回退图标资源可定位")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    print("── 安全加固门禁：%d 通过 / %d 失败 ──" % (PASS, FAIL))
    if FAIL:
        print("阻断发布：")
        for f in FAILED:
            print("  - " + f)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
