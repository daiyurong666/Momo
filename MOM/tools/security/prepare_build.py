#!/usr/bin/env python3
"""构建前安全准备：解密构建密钥、生成混淆源码副本、预加密资源、生成安全模块代码。"""
import argparse
import base64
import hashlib
import hmac
import json
import os
import secrets
import shutil
import subprocess
import sys
import zlib

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MAGIC = b"MOM1"          # 明文直接 AES-GCM（封印与小资源）
MAGIC_DEFLATE = b"MOM3"  # 4 字节大端长度 + raw DEFLATE 后 AES-GCM（先压缩再加密）
BOX_BUNDLE = "MOM_MOMBox.bundle"


def die(msg):
    print("SECURITY_ERROR: " + msg, file=sys.stderr)
    raise SystemExit(1)


def sha256_hex(b):
    return hashlib.sha256(b).hexdigest()


def load_secrets(root):
    enc_path = os.path.join(root, "tools/security/secrets.enc")
    key_path = os.path.join(root, ".mom_build.key")
    passphrase = os.environ.get("MOM_SECRETS_PASSPHRASE", "").strip()
    if not passphrase and os.path.exists(key_path):
        passphrase = open(key_path, encoding="utf-8").read().strip()
    if not passphrase:
        die("缺少构建密钥 .mom_build.key / MOM_SECRETS_PASSPHRASE")
    if not os.path.exists(enc_path):
        die("缺少 tools/security/secrets.enc")
    raw = open(enc_path, "rb").read()
    if raw[:7] != b"MOMSEC1":
        die("secrets.enc 格式错误")
    key = hashlib.sha256(passphrase.encode()).digest()
    try:
        plain = AESGCM(key).decrypt(raw[7:19], raw[19:], b"mom-secrets-v1")
    except Exception as exc:
        die("secrets.enc 解密失败: %s" % exc)
    return json.loads(plain.decode("utf-8"))


def encode_string(plain):
    data = plain.encode("utf-8")
    mask = [secrets.randbelow(256) for _ in range(16)]
    mult = secrets.randbelow(200) + 17
    enc = [b ^ mask[i % len(mask)] ^ ((i * mult + 0x5A) & 0xFF) for i, b in enumerate(data)]
    return enc, mask, mult


def swift_byte_array(values):
    return "[" + ",".join(str(x) for x in values) + "]"


def render_config_module(secrets_map):
    lines = [
        "import Foundation",
        "",
        "// 构建期生成：明文在构建期加密为字节表，运行时按需解码；发布时本文件由 prepare_build.py 重写。",
        "public enum MOMSecureConfig {",
    ]
    # 内置 Hub 密钥按用户要求保留，仅以构建期字节表密文形式进入产物。
    mapping = [
        ("cloudBaseURLString", "cloud_base_url"),
        ("cloudFallbackURLString", "cloud_fallback_url"),
        ("hubBaseURL", "hub_base_url"),
        ("updateRepository", "update_repository"),
        ("hubAccessKey", "hub_access_key"),
    ]
    for fn_name, key in mapping:
        enc, mask, mult = encode_string(secrets_map[key])
        lines += [
            "    @inline(never) public static func %s() -> String {" % fn_name,
            "        _decode(%s, %s, %d)" % (swift_byte_array(enc), swift_byte_array(mask), mult),
            "    }",
        ]
    lines += [
        "    @inline(never) static func _decode(_ a: [UInt8], _ b: [UInt8], _ m: Int) -> String {",
        "        guard !a.isEmpty, !b.isEmpty else { return \"\" }",
        "        var out = [UInt8](repeating: 0, count: a.count)",
        "        for i in 0..<a.count {",
        "            out[i] = a[i] ^ b[i % b.count] ^ UInt8((i * m + 0x5A) & 0xFF)",
        "        }",
        "        return String(bytes: out, encoding: .utf8) ?? \"\"",
        "    }",
        "}",
        "",
    ]
    return "\n".join(lines)


def render_manifest_module(entries, seal_path, vault_key_hex):
    lines = [
        "import Foundation",
        "",
        "public struct MOMResourceEntry: Sendable {",
        "    public let path: String",
        "    public let sha256: String",
        "    public let encrypted: Bool",
        "    public init(path: String, sha256: String, encrypted: Bool) {",
        "        self.path = path",
        "        self.sha256 = sha256",
        "        self.encrypted = encrypted",
        "    }",
        "}",
        "",
        "// 构建期生成：资源改名路径、密文哈希与每版独立密钥。",
        "public enum MOMResourceManifest {",
        "    public static let vaultKeyHex = \"%s\"" % vault_key_hex,
        "    public static let sealPath = \"%s\"" % seal_path,
        "    public static let entries: [String: MOMResourceEntry] = [",
    ]
    for logical in sorted(entries):
        e = entries[logical]
        lines.append(
            "        \"%s\": MOMResourceEntry(path: \"%s\", sha256: \"%s\", encrypted: %s),"
            % (logical, e["path"], e["sha256"], "true" if e["encrypted"] else "false")
        )
    lines += ["    ]", "}", ""]
    return "\n".join(lines)


def render_seal_module():
    zeros = "0" * 64
    return "\n".join([
        "import Foundation",
        "",
        "// 构建期生成：构建末尾由 patch_seals.py 原位替换 64 位十六进制指纹。",
        "enum MOMIntegritySeal {",
        "    static let expectedTextHash = \"MOM_SEAL_TEXT_SHA256_%s\"" % zeros,
        "    static let expectedBundleHash = \"MOM_SEAL_BUNDLE_SHA256_%s\"" % zeros,
        "}",
        "",
    ])


def obfuscate_js(source_bytes):
    raw = source_bytes
    key = [secrets.randbelow(255) + 1 for _ in range(24)]
    data = [b ^ key[i % len(key)] for i, b in enumerate(raw)]
    klist = ",".join(str(x) for x in key)
    dlist = ",".join(str(x) for x in data)
    wrapper = (
        "(function(){var d=[" + dlist + "],k=[" + klist + "];"
        "for(var i=0;i<d.length;i++){d[i]^=k[i%k.length];}"
        "function u8(a){var s='',i=0;while(i<a.length){var c=a[i++];"
        "if(c<128){s+=String.fromCharCode(c);}"
        "else if(c<224){s+=String.fromCharCode(((c&31)<<6)|(a[i++]&63));}"
        "else if(c<240){s+=String.fromCharCode(((c&15)<<12)|((a[i++]&63)<<6)|(a[i++]&63));}"
        "else{var cp=((c&7)<<18)|((a[i++]&63)<<12)|((a[i++]&63)<<6)|(a[i++]&63);"
        "cp-=0x10000;s+=String.fromCharCode(0xD800+(cp>>10),0xDC00+(cp&1023));}}return s;}"
        "(0,eval)(u8(d));})();"
    )
    return wrapper.encode("utf-8")


def deflate_raw(plain):
    """RFC 1951 raw DEFLATE，与 Foundation NSData .zlib 解压格式一致。"""
    compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
    return compressor.compress(plain) + compressor.flush()


def encrypt_package(plain, key_hex):
    """先压缩再加密：可压缩内容使用 MOM3（长度头 + raw DEFLATE），避免密文膨胀占用 IPA 体积。"""
    key = bytes.fromhex(key_hex)
    packed = deflate_raw(plain)
    compressed = len(packed) < len(plain)
    payload = (len(plain).to_bytes(4, "big") + packed) if compressed else plain
    nonce = os.urandom(12)
    ct = AESGCM(key).encrypt(nonce, payload, None)
    magic = MAGIC_DEFLATE if compressed else MAGIC
    return magic + nonce + ct, compressed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--stage", required=True)
    ap.add_argument("--work", required=True)
    args = ap.parse_args()
    root = os.path.abspath(args.root)
    stage = os.path.abspath(args.stage)
    work = os.path.abspath(args.work)

    secrets_map = load_secrets(root)
    if os.path.exists(stage):
        shutil.rmtree(stage)
    if os.path.exists(work):
        shutil.rmtree(work)
    os.makedirs(stage, exist_ok=True)
    os.makedirs(work, exist_ok=True)

    # 资源清单：logical -> (原文件相对路径, 容器, 是否 JS 混淆)
    plan_items = [
        ("data/LTXCatalog", "Resources/LTXCatalog.json", "app", False),
        ("data/PeachGenreTaxonomy", "Resources/PeachGenreTaxonomy.json", "app", False),
        ("data/PeachScrapeAdDomains", "Resources/PeachScrapeAdDomains.json", "app", False),
        ("data/renwuhb-index", "Resources/renwuhb-index.json", "app", False),
        ("seed/com.hghubx.huangguo", "Resources/SeedSources/com.hghubx.huangguo.json", "app", False),
        ("seed/com.hghubx.jable.tv", "Resources/SeedSources/com.hghubx.jable.tv.json", "app", False),
        ("image/OneMark", "Resources/OneMark.png", "app", False),
        ("image/HuangguoMark", "Resources/HuangguoMark.png", "app", False),
        ("image/BuyGuaMark", "Resources/BuyGuaMark.png", "app", False),
        ("image/BuyGuaMarkLight", "Resources/BuyGuaMarkLight.png", "app", False),
        ("image/JavMark", "Resources/JavMark.png", "app", False),
        ("image/JavMarkLight", "Resources/JavMarkLight.png", "app", False),
        ("box/cheerio.js", "Sources/MOMBox/Resources/BOXRuntime/cheerio.js", "box", True),
        ("box/cryptojs.js", "Sources/MOMBox/Resources/BOXRuntime/cryptojs.js", "box", True),
        ("box/webox.js", "Sources/MOMBox/Resources/BOXRuntime/webox.js", "box", True),
        ("box/widget.js", "Sources/MOMBox/Resources/BOXRuntime/widget.js", "box", True),
        ("box/webox-script-keys.json", "Sources/MOMBox/Resources/BOXRuntime/webox-script-keys.json", "box", False),
    ]
    vault_key_hex = secrets.token_hex(32)
    seed = secrets.token_bytes(16)
    vault_dir = os.path.join(work, "vault")
    entries = {}
    cleanup = []
    for logical, rel_src, container, is_js in plan_items:
        src = os.path.join(root, rel_src)
        if not os.path.exists(src):
            die("缺少待保护资源: " + rel_src)
        digest = hmac.new(seed, logical.encode("utf-8"), hashlib.sha256).hexdigest()
        sub = "R/%s/%s/%s.bin" % (digest[:2], digest[2:4], digest[4:28])
        dest = sub if container == "app" else (BOX_BUNDLE + "/" + sub)
        raw = open(src, "rb").read()
        if is_js:
            raw = obfuscate_js(raw)
        package, compressed = encrypt_package(raw, vault_key_hex)
        out_path = os.path.join(vault_dir, dest)
        os.makedirs(os.path.dirname(out_path), exist_ok=True)
        open(out_path, "wb").write(package)
        entries[logical] = {
            "path": dest,
            "sha256": sha256_hex(package),
            "size": len(package),
            "plain_size": len(raw),
            "plain_sha256": sha256_hex(raw),
            "compressed": compressed,
            "encrypted": True,
            "container": container,
            "logical": logical,
            "js_obfuscated": is_js,
        }
        if container == "app":
            old_path = "SeedSources/" + os.path.basename(rel_src) if rel_src.startswith("Resources/SeedSources/") else os.path.basename(rel_src)
        else:
            old_path = BOX_BUNDLE + "/" + os.path.basename(rel_src)
        cleanup.append(old_path)

    seal_digest = hmac.new(seed, b"integrity-seal", hashlib.sha256).hexdigest()
    seal_path = "R/%s/%s/%s.seal" % (seal_digest[:2], seal_digest[4:6], seal_digest[6:30])

    plan = {
        "vault_key_hex": vault_key_hex,
        "seal_path": seal_path,
        "entries": entries,
        "cleanup": cleanup,
        "remove_dirs": ["SeedSources"],
        "stage": stage,
        "work": work,
    }

    # 复制工程到混淆编译目录
    for name in ("Package.swift", "Info.plist", "xtool.yml"):
        shutil.copy2(os.path.join(root, name), os.path.join(stage, name))
    shutil.copytree(os.path.join(root, "Sources"), os.path.join(stage, "Sources"))
    shutil.copytree(os.path.join(root, "Vendor"), os.path.join(stage, "Vendor"))

    sec_dir = os.path.join(stage, "Sources/MOMSecurity")
    os.makedirs(sec_dir, exist_ok=True)
    open(os.path.join(sec_dir, "MOMSecureConfig.generated.swift"), "w", encoding="utf-8").write(
        render_config_module(secrets_map))
    open(os.path.join(sec_dir, "MOMResourceManifest.generated.swift"), "w", encoding="utf-8").write(
        render_manifest_module(entries, seal_path, vault_key_hex))
    open(os.path.join(sec_dir, "MOMIntegritySeal.generated.swift"), "w", encoding="utf-8").write(
        render_seal_module())
    json.dump(plan, open(os.path.join(work, "plan.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=2)

    # Swift 标识符混淆 + 源文件名扰动
    stats = subprocess.run(
        [sys.executable, os.path.join(root, "tools/security/obfuscate_swift.py"), os.path.join(stage, "Sources")],
        check=True, capture_output=True, text=True,
    )
    objc_stats = subprocess.run(
        [sys.executable, os.path.join(root, "tools/security/obfuscate_objc.py"),
         os.path.join(stage, "Sources/ImmortalizerJailed")],
        check=True, capture_output=True, text=True,
    )
    objc_info = json.loads(objc_stats.stdout.strip().splitlines()[-1])
    compressed_count = sum(1 for e in entries.values() if e.get("compressed"))
    print("  安全准备：资源 %d 个（压缩后加密 %d 个）/ JS 混淆 %d 个 / Swift 混淆 %s / ObjC 类名混淆 %d 个 / 文件 %d" % (
        len(entries), compressed_count,
        sum(1 for e in entries.values() if e["js_obfuscated"]), stats.stdout.strip(),
        objc_info.get("renamed_classes", 0), objc_info.get("touched_files", 0)))
    # 记录安全统计
    stats_obj = json.loads(stats.stdout.strip().splitlines()[-1])
    json.dump(stats_obj, open(os.path.join(work, "swift_cloak.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=2)


if __name__ == "__main__":
    main()
