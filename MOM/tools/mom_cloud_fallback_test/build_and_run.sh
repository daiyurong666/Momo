#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/mom_cloud_fallback_test_bin"
TMPDIR_LOCAL="$(mktemp -d "${TMPDIR:-/tmp}/mom_cloud_fallback_test.XXXXXX")"
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT
# MOMCloudConfig 在正式工程中依赖 MOMSecurity 的构建期加密配置模块；
# 本夹具验证 TLS 回退与 URL 构造，用同签名测试桩替代模块，不写入真实域名。
sed '/^import MOMSecurity$/d' "$ROOT/Sources/MOMCloud/MOMCloudConfig.swift" > "$TMPDIR_LOCAL/MOMCloudConfig.swift"
sed '/^import MOMSecurity$/d' "$ROOT/Sources/MOMCloud/MOMCloudClient.swift" > "$TMPDIR_LOCAL/MOMCloudClient.swift"
cat > "$TMPDIR_LOCAL/MOMSecureConfigStub.swift" <<'SW'
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
enum MOMSecureConfig {
    static func cloudBaseURLString() -> String { "https://example.invalid" }
    static func cloudFallbackURLString() -> String { "http://example.invalid" }
}
final class MOMTrustedSessionDelegate: NSObject, URLSessionDelegate {
    static let shared = MOMTrustedSessionDelegate()
}
final class MOMCaptureGuard {
    static let shared = MOMCaptureGuard()
    func detectedInterceptionDetail() -> String? { nil }
}
SW
swiftc -O "$TMPDIR_LOCAL/MOMCloudConfig.swift" "$TMPDIR_LOCAL/MOMSecureConfigStub.swift" \
  "$TMPDIR_LOCAL/MOMCloudClient.swift" "$ROOT/tools/mom_cloud_fallback_test/main.swift" -o "$OUT"
"$OUT"
