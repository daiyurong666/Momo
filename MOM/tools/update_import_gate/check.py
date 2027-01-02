#!/usr/bin/env python3
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
source = (ROOT / "Sources/MOM/Features/Settings/UpdateChecker.swift").read_text(encoding="utf-8")
start = source.index("enum LCSignImport {")
end = source.index("// MARK: - 多线路并发测速", start)
production_enum = source[start:end]

tests = r'''
private var passed = 0
private var failed = 0
private func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    if condition() { passed += 1; print("PASS \(name)") }
    else { failed += 1; print("FAIL \(name)") }
}
let hashA = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
let hashB = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
let nameA = LCSignImport.fileName(version: "0.13.3", build: 150, sourceHash: hashA)
let nameB = LCSignImport.fileName(version: "0.13.3", build: 150, sourceHash: hashB)
check("旧调用保留兼容文件名", LCSignImport.fileName(version: "0.13.3") == "MOM-0.13.3.ipa")
check("同版本导入名包含构建号", nameA == "MOM-0.13.3-b150-0123456789ab.ipa")
check("同版本不同源码指纹不共用导入名", nameA != nameB)
check("无指纹时仍包含构建号", LCSignImport.fileName(version: "0.13.3", build: 150) == "MOM-0.13.3-b150.ipa")
check("非法指纹不进入文件名", LCSignImport.fileName(version: "0.13.3", build: 150, sourceHash: "../bad") == "MOM-0.13.3-b150.ipa")
check("版本号危险字符继续清理", LCSignImport.fileName(version: " 0.13/3 ", build: 150).hasPrefix("MOM-0.13-3-b150"))
let importURL = LCSignImport.importURL(ipaURL: URL(string: "https://example.com/MOM.ipa?x=1")!, version: "0.13.3", build: 150, sha256: hashA)
let items = URLComponents(url: importURL!, resolvingAgainstBaseURL: false)?.queryItems ?? []
check("导入协议保持 loadcontroller", importURL?.scheme == "loadcontroller" && importURL?.host == "import")
check("导入协议携带唯一文件名", items.first(where: { $0.name == "name" })?.value == nameA)
check("导入协议保留源 IPA URL", items.first(where: { $0.name == "url" })?.value == "https://example.com/MOM.ipa?x=1")
check("导入协议保留 SHA256", items.first(where: { $0.name == "sha256" })?.value == hashA)
check("非 HTTP 地址拒绝导入", LCSignImport.importURL(ipaURL: URL(string: "file:///tmp/MOM.ipa")!, version: "0.13.3", build: 150, sha256: hashA) == nil)
print("RESULT pass=\(passed) fail=\(failed)")
if failed > 0 { exit(1) }
'''

with tempfile.TemporaryDirectory(prefix="mom-update-import-gate-") as tmp:
    tmp_path = Path(tmp)
    main = tmp_path / "main.swift"
    binary = tmp_path / "update_import_gate"
    main.write_text("import Foundation\n\n" + production_enum + "\n" + tests, encoding="utf-8")
    subprocess.run(["swiftc", "-swift-version", "5", str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
