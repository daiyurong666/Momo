import Foundation
import Combine
import CryptoKit
import UIKit
import SwiftUI
import Darwin
import MachO
import Security
import CFNetwork
import MOMSecureCore

// MARK: - 安全错误

public enum MOMSecurityError: Error {
    case environmentCompromised
    case vaultUnavailable
    case integrityFailed
}

public struct MOMAuditResult: Sendable {
    public let ok: Bool
    public let reason: String
}

public struct MOMGuardReport: Sendable {
    public let ok: Bool
    public let reason: String
}

// MARK: - 加解密

enum MOMVaultCrypto {
    static let magic = Data([0x4d, 0x4f, 0x4d, 0x31]) // MOM1：明文直接 AES-GCM
    static let deflateMagic = Data([0x4d, 0x4f, 0x4d, 0x33]) // MOM3：4 字节大端原始长度 + raw DEFLATE 后整体 AES-GCM
    static let maxInflatedBytes = 64 * 1024 * 1024

    static func keyData() -> SymmetricKey {
        let hex = MOMResourceManifest.vaultKeyHex
        var bytes = [UInt8]()
        bytes.reserveCapacity(32)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if let value = UInt8(hex[index..<next], radix: 16) {
                bytes.append(value)
            }
            index = next
        }
        if bytes.count < 32 { bytes.append(contentsOf: repeatElement(0, count: 32 - bytes.count)) }
        return SymmetricKey(data: Data(bytes.prefix(32)))
    }

    static func open(_ package: Data) -> Data? {
        guard package.count > magic.count + 12 + 16 else { return nil }
        let prefix = package.prefix(magic.count)
        let isDeflated = prefix == deflateMagic
        guard prefix == magic || isDeflated else { return nil }
        let combined = package.dropFirst(magic.count)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let opened = try AES.GCM.open(box, using: keyData())
            guard isDeflated else { return opened }
            // MOM3：解密后前 4 字节为大端原始长度，随后是 RFC 1951 raw DEFLATE。
            // 使用 C 安全核心的 zlib inflateInit2(-15)，与构建期 Python 逐字节同源。
            guard opened.count > 4 else { return nil }
            let header = opened.prefix(4)
            let expected = header.reduce(0) { ($0 << 8) | Int($1) }
            guard expected > 0, expected <= maxInflatedBytes else { return nil }
            let payload = opened.dropFirst(4)
            guard !payload.isEmpty else { return nil }
            var output = Data(count: expected + 1)
            let outCapacity = expected + 1
            var produced = 0
            let ok: Bool = payload.withUnsafeBytes { srcRaw in
                output.withUnsafeMutableBytes { dstRaw in
                    guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return false }
                    return mom_core_inflate_raw(src, payload.count, dst, outCapacity, &produced)
                }
            }
            guard ok, produced == expected else { return nil }
            output.removeLast()
            return output
        } catch {
            return nil
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        return a.withUnsafeBytes { ap in
            b.withUnsafeBytes { bp in
                guard let aBase = ap.bindMemory(to: UInt8.self).baseAddress,
                      let bBase = bp.bindMemory(to: UInt8.self).baseAddress else { return a.isEmpty }
                return mom_core_constant_time_equal(aBase, bBase, a.count)
            }
        }
    }
}

// MARK: - 本地落盘密封

/// 设备本地敏感数据（订阅包、索引、脚本、Cookie、续播进度）的静态加密：
/// AES-256-GCM，密钥由 Keychain 生成并仅保存在本机（ThisDeviceOnly）。
public enum MOMAtRestVault {
    public enum VaultError: Error {
        case keychain(OSStatus)
        case invalidPayload
    }

    private static let magic = Data([0x4d, 0x4f, 0x4d, 0x41, 0x52, 0x31]) // MOMAR1
    private static let service = "com.hzs.mom.atrest"
    private static let account = "vault-key-v1"
    private static let lock = NSLock()
    private static var cachedKey: SymmetricKey?

    public static func isSealed(_ data: Data) -> Bool {
        data.count >= magic.count + 12 + 16 && data.prefix(magic.count) == magic
    }

    @inline(never)
    public static func seal(_ plaintext: Data) throws -> Data {
        let key = try loadOrCreateKey()
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { throw VaultError.invalidPayload }
        var output = magic
        output.append(combined)
        return output
    }

    @inline(never)
    public static func open(_ package: Data) throws -> Data {
        guard isSealed(package) else { throw VaultError.invalidPayload }
        let key = try loadOrCreateKey()
        let combined = package.dropFirst(magic.count)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw VaultError.invalidPayload
        }
    }

    @inline(never)
    private static func loadOrCreateKey() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cachedKey { return cachedKey }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        var lookup = baseQuery
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let copyStatus = SecItemCopyMatching(lookup as CFDictionary, &item)
        if copyStatus == errSecSuccess, let stored = item as? Data, stored.count == 32 {
            let key = SymmetricKey(data: stored)
            cachedKey = key
            return key
        }
        if copyStatus != errSecSuccess && copyStatus != errSecItemNotFound {
            throw VaultError.keychain(copyStatus)
        }

        let generated = SymmetricKey(size: .bits256)
        let raw = generated.withUnsafeBytes { Data($0) }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = raw
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            SecItemDelete(baseQuery as CFDictionary)
            addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard addStatus == errSecSuccess else { throw VaultError.keychain(addStatus) }
        cachedKey = generated
        return generated
    }
}

// MARK: - 资源保险库

public enum MOMResourceVault {
    /// 读取经过改名、加密并带哈希校验的随包资源；不存在时返回 nil。
    @inline(never)
    public static func data(_ logical: String) -> Data? {
        let guardState = MOMIntegrityGuard.shared
        if guardState.isBlocked { return nil }
        guard let entry = MOMResourceManifest.entries[logical] else { return nil }
        guard MOMRuntimeGuard.shared.quickCheck() else {
            guardState.markTampered("运行环境异常")
            return nil
        }
        let url = Bundle.main.bundleURL.appendingPathComponent(entry.path)
        guard let raw = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            guardState.markTampered("资源缺失")
            return nil
        }
        guard MOMVaultCrypto.sha256Hex(raw) == entry.sha256 else {
            guardState.markTampered("资源校验失败")
            return nil
        }
        if entry.encrypted {
            guard let plain = MOMVaultCrypto.open(raw) else {
                guardState.markTampered("资源解密失败")
                return nil
            }
            return plain
        }
        return raw
    }

    public static func string(_ logical: String) -> String? {
        guard let data = data(logical) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func image(_ name: String) -> UIImage? {
        guard let data = data("image/\(name)") else { return nil }
        return UIImage(data: data)
    }
}

public enum MOMSecureImage {
    @inline(never)
    public static func named(_ name: String) -> UIImage? {
        if let image = MOMResourceVault.image(name) { return image }
        return UIImage(named: name)
    }
}

// MARK: - 运行环境对抗

public final class MOMRuntimeGuard {
    public static let shared = MOMRuntimeGuard()

    private let lock = NSLock()
    private var started = false
    private var lastEnvironmentCheck: Date = .distantPast
    private var cachedEnvironmentOK = true

    private init() {}

    @inline(never)
    public func start() {
        lock.lock()
        if started {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        MOMObservability.harden()
        MOMCaptureGuard.shared.start()
        let report = checkEnvironment(denyAttach: true)
        lock.lock()
        cachedEnvironmentOK = report.ok
        lastEnvironmentCheck = Date()
        lock.unlock()
        if !report.ok {
            MOMIntegrityGuard.shared.markTampered(report.reason)
        }
    }

    /// 轻量检查：资源解密与关键配置读取前都会再次执行，避免只靠单一启动开关。
    @inline(never)
    public func quickCheck() -> Bool {
        if mom_core_probe_environment() != 0 { return false }
        if getenv("DYLD_INSERT_LIBRARIES") != nil || getenv("DYLD_FORCE_FLAT_NAMESPACE") != nil {
            return false
        }
        if getenv("MOM_TWEAK_INJECTED") != nil || getenv("FRIDA_AGENT") != nil {
            return false
        }
        if let image = suspiciousImageName() { _ = image; return false }
        if tracedByDebugger() { return false }
        return true
    }

    @inline(never)
    public func checkEnvironment(denyAttach: Bool) -> MOMGuardReport {
        #if targetEnvironment(simulator)
        return MOMGuardReport(ok: true, reason: "")
        #else
        if denyAttach {
            _ = mom_ptrace(31, 0, nil, 0) // PT_DENY_ATTACH
        }
        let coreFlags = mom_core_probe_environment()
        if coreFlags != 0 {
            return MOMGuardReport(ok: false, reason: Self.describeCoreFlags(coreFlags))
        }
        if getenv("DYLD_INSERT_LIBRARIES") != nil || getenv("DYLD_FORCE_FLAT_NAMESPACE") != nil {
            return MOMGuardReport(ok: false, reason: "注入环境变量")
        }
        if getenv("MOM_TWEAK_INJECTED") != nil || getenv("FRIDA_AGENT") != nil {
            return MOMGuardReport(ok: false, reason: "注入环境变量")
        }
        if tracedByDebugger() {
            return MOMGuardReport(ok: false, reason: "调试器附加")
        }
        if let image = suspiciousImageName() {
            return MOMGuardReport(ok: false, reason: "可疑动态库:\(image)")
        }
        if hasInjectedHookSymbol() {
            return MOMGuardReport(ok: false, reason: "可疑 Hook 符号")
        }
        if isJailbrokenEnvironment() {
            return MOMGuardReport(ok: false, reason: "越狱环境")
        }
        return MOMGuardReport(ok: true, reason: "")
        #endif
    }

    private static func describeCoreFlags(_ flags: UInt32) -> String {
        if (flags & 2) != 0 { return "调试器附加" }
        if (flags & 32) != 0 { return "Frida 注入环境" }
        if (flags & 1) != 0 { return "注入环境变量" }
        if (flags & 4) != 0 { return "可疑动态库" }
        if (flags & 8) != 0 { return "可疑 Hook 符号" }
        if (flags & 16) != 0 { return "越狱环境" }
        return "运行环境异常"
    }

    @inline(never)
    func refreshEnvironmentIfNeeded() -> Bool {
        lock.lock()
        let recent = Date().timeIntervalSince(lastEnvironmentCheck) < 1.2
        let cached = cachedEnvironmentOK
        lock.unlock()
        if recent { return cached }
        let report = checkEnvironment(denyAttach: false)
        lock.lock()
        cachedEnvironmentOK = report.ok
        lastEnvironmentCheck = Date()
        lock.unlock()
        if !report.ok {
            MOMIntegrityGuard.shared.markTampered(report.reason)
        }
        return report.ok
    }

    @inline(never)
    private func tracedByDebugger() -> Bool {
        var mib: [Int32] = [1, 14, 1, getpid()] // CTL_KERN, KERN_PROC, KERN_PROC_PID
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let result = sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
        if result != 0 || size == 0 { return false }
        return (info.kp_proc.p_flag & 0x00000800) != 0 // P_TRACED
    }

    @inline(never)
    private func suspiciousImageName() -> String? {
        let count = _dyld_image_count()
        if count == 0 { return nil }
        for index in 0..<count {
            guard let raw = _dyld_get_image_name(index) else { continue }
            // 与 C 安全核心共用同一判定：Apple 系统框架（例如 PDFKit 正常加载的
            // RevealCore.framework）不视为注入库，避免正常设备误判为被篡改。
            if mom_core_image_path_suspicious(raw) {
                let path = String(cString: raw)
                return (path as NSString).lastPathComponent
            }
        }
        return nil
    }

    @inline(never)
    private func hasInjectedHookSymbol() -> Bool {
        let symbols = [
            "MSHookFunction", "MSHookMessageEx", "CydiaSubstrate",
            "substitute_hook_functions", "frida_agent_main", "frida_gadget_main"
        ]
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        for name in symbols {
            if dlsym(handle, name) != nil { return true }
        }
        return false
    }

    @inline(never)
    private func isJailbrokenEnvironment() -> Bool {
        let paths = [
            "/Applications/Cydia.app", "/var/jb", "/usr/sbin/frida-server",
            "/usr/lib/libsubstrate.dylib", "/Library/MobileSubstrate/MobileSubstrate.dylib",
            "/usr/bin/ssh", "/etc/apt", "/bin/bash"
        ]
        for path in paths where FileManager.default.fileExists(atPath: path) {
            return true
        }
        return false
    }
}

@_silgen_name("ptrace")
private func mom_ptrace(_ request: Int32, _ pid: Int32, _ addr: UnsafeMutableRawPointer?, _ data: Int32) -> Int32

// MARK: - 证书固定与 One 风格抓包拦截检测

public enum MOMTrustDecision: Sendable {
    case trusted
    case intercepted
    case failed
}

/// 内置证书锚点固定：优先使用 GTS Root R4 / WE1 / WE6 的原始 DER，
/// 系统信任通过但内置锚点校验失败，即判定为中间人证书拦截（One 上游同款思路）。
public enum MOMTrustPolicy {
    private static let anchorBase64: [String] = [
        // GTS Root R4（GlobalSign 交叉签名版，huzhongsha.ccwu.cc / hub.zxsos.codes 共用根）
        "MIIDejCCAmKgAwIBAgIQf+UwvzMTQ77dghYQST2KGzANBgkqhkiG9w0BAQsFADBXMQswCQYDVQQGEwJCRTEZMBcGA1UEChMQR2xvYmFsU2lnbiBudi1zYTEQMA4GA1UECxMHUm9vdCBDQTEbMBkGA1UEAxMSR2xvYmFsU2lnbiBSb290IENBMB4XDTIzMTExNTAzNDMyMVoXDTI4MDEyODAwMDA0MlowRzELMAkGA1UEBhMCVVMxIjAgBgNVBAoTGUdvb2dsZSBUcnVzdCBTZXJ2aWNlcyBMTEMxFDASBgNVBAMTC0dUUyBSb290IFI0MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE83Rzp2iLYK5DuDXFgTB7S0md+8FhzubeRr1r1WEYNa5A3XP3iZEwWus87oV8okB2O6nGuEfYKueSkWpz6bFyOZ8pn6KY019eWIZlD6GEZQbR3IvJx3PIjGov5cSr0R2Ko4H/MIH8MA4GA1UdDwEB/wQEAwIBhjAdBgNVHSUEFjAUBggrBgEFBQcDAQYIKwYBBQUHAwIwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4EFgQUgEzW63T/STaj1dj8tT7FavCUHYwwHwYDVR0jBBgwFoAUYHtmGkUNl8qJUC99BM00qP/8/UswNgYIKwYBBQUHAQEEKjAoMCYGCCsGAQUFBzAChhpodHRwOi8vaS5wa2kuZ29vZy9nc3IxLmNydDAtBgNVHR8EJjAkMCKgIKAehhxodHRwOi8vYy5wa2kuZ29vZy9yL2dzcjEuY3JsMBMGA1UdIAQMMAowCAYGZ4EMAQIBMA0GCSqGSIb3DQEBCwUAA4IBAQAYQrsPBtYDh5bjP2OBDwmkoWhIDDkic574y04tfzHpn+cJodI2D4SseesQ6bDrarZ7C30ddLibZatoKiws3UL9xnELz4ct92vID24FfVbiI1hY+SW6FoVHkNeWIP0GCbaM4C6uVdF5dTUsMVs/ZbzNnIdCp5Gxmx5ejvEau8otR/CskGN+hr/W5GvT1tMBjgWKZ1i4//emhA1JG1BbPzoLJQvyEotc03lXjTaCzv8mEbep8RqZ7a2CPsgRbuvTPBwcOMBBmuFeU88+FSBX6+7iP0il8b4Z0QFqIwwMHfs/L6K1vepuoxtGzi4CZ68zJpiq1UvSqTbFJjtbD4seiMHl"
    ]
    private static let anchors: [Data] = anchorBase64.compactMap { Data(base64Encoded: $0) }

    public static func requiresPinning(host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "huzhongsha.ccwu.cc" || lower == "hub.zxsos.codes"
            || lower.hasSuffix(".ccwu.cc") || lower.hasSuffix(".zxsos.codes")
    }

    private static func certificateChain(_ trust: SecTrust) -> [SecCertificate] {
        if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], !chain.isEmpty {
            return chain
        }
        return []
    }

    private static func pinnedEvaluation(trust: SecTrust, host: String) -> Bool {
        let chain = certificateChain(trust)
        guard !chain.isEmpty else { return false }
        for anchor in anchors {
            var pinnedTrust: SecTrust?
            let policy = SecPolicyCreateSSL(true, host as CFString)
            let status = SecTrustCreateWithCertificates(chain as CFArray, policy, &pinnedTrust)
            guard status == errSecSuccess, let candidate = pinnedTrust else { continue }
            let ok = anchor.withUnsafeBytes { raw -> Bool in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
                return mom_core_trust_evaluate_with_anchor(candidate, base, anchor.count)
            }
            if ok { return true }
        }
        return false
    }

    public static func evaluate(_ trust: SecTrust, host: String) -> MOMTrustDecision {
        var systemError: CFError?
        let systemOK = SecTrustEvaluateWithError(trust, &systemError)
        if !requiresPinning(host: host) {
            return systemOK ? .trusted : .failed
        }
        if pinnedEvaluation(trust: trust, host: host) { return .trusted }
        return systemOK ? .intercepted : .failed
    }
}

/// 统一 URLSession 证书校验代理：命中固定主机时走内置锚点校验，发现中间人证书立即上报抓包守卫。
public final class MOMTrustedSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    public static let shared = MOMTrustedSessionDelegate()

    private override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handle(challenge, host: challenge.protectionSpace.host, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = task.currentRequest?.url?.host ?? challenge.protectionSpace.host
        handle(challenge, host: host, completionHandler: completionHandler)
    }

    private func handle(
        _ challenge: URLAuthenticationChallenge,
        host: String,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        switch MOMTrustPolicy.evaluate(trust, host: host) {
        case .trusted:
            completionHandler(.useCredential, URLCredential(trust: trust))
        case .intercepted:
            MOMCaptureGuard.shared.reportInterception(host: host, detail: "TLS 证书链未命中内置固定锚点")
            completionHandler(.cancelAuthenticationChallenge, nil)
        case .failed:
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

// MARK: - 抓包环境检测与强制退出

/// 抓包检测（One 上游风格 + 系统代理补充）：
/// 1) 固定主机的 TLS 证书链未命中内置锚点但系统信任通过 -> 判定中间人证书拦截；
/// 2) 系统代理 / 自动代理（PAC）配置与代理环境变量作为补充检测。
/// 命中后弹出不可绕过的提示，用户点击「确定」立即终止进程；不把普通 VPN 误判为抓包。
public final class MOMCaptureGuard {
    public static let shared = MOMCaptureGuard()

    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var observer: NSObjectProtocol?
    private var presenting = false
    private var interceptionDetail: String?

    private init() {}

    /// TLS 拦截检测结果（URLSession / Hub 固定 TLS 校验失败时写入）。
    public func reportInterception(host: String, detail: String) {
        lock.lock()
        if interceptionDetail == nil {
            interceptionDetail = detail + "（" + host + "）"
        }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.inspectAndPresentIfNeeded() }
    }

    public func detectedInterceptionDetail() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return interceptionDetail
    }

    @inline(never)
    public func start() {
        lock.lock()
        if timer != nil {
            lock.unlock()
            return
        }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.timer != nil {
                self.lock.unlock()
                return
            }
            let source = DispatchSource.makeTimerSource(queue: .main)
            source.schedule(deadline: .now() + 0.6, repeating: 1.2)
            source.setEventHandler { [weak self] in self?.inspectAndPresentIfNeeded() }
            self.timer = source
            self.observer = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.inspectAndPresentIfNeeded() }
            self.lock.unlock()
            source.resume()
            self.inspectAndPresentIfNeeded()
        }
    }

    /// 是否存在系统代理、自动代理或显式代理环境变量。
    @inline(never)
    public func captureConfigurationDetected() -> Bool {
        if getenv("http_proxy") != nil || getenv("https_proxy") != nil
            || getenv("HTTP_PROXY") != nil || getenv("HTTPS_PROXY") != nil {
            return true
        }
        if let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() {
            let dictionary = raw as NSDictionary
            if let settings = dictionary as? [String: Any], Self.containsProxyConfiguration(settings) {
                return true
            }
        }
        return false
    }

    private static func containsProxyConfiguration(_ settings: [String: Any]) -> Bool {
        let enableKeys = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
        for key in enableKeys {
            if let number = settings[key] as? NSNumber, number.intValue != 0 { return true }
            if let value = settings[key] as? Int, value != 0 { return true }
        }
        for (_, value) in settings {
            if let nested = value as? [String: Any],
               nested["HTTPEnable"] != nil || nested["HTTPSEnable"] != nil || nested["SOCKSEnable"] != nil,
               containsProxyConfiguration(nested) {
                return true
            }
            if let nestedNumber = value as? NSDictionary,
               let nested = nestedNumber as? [String: Any],
               nested["HTTPEnable"] != nil || nested["HTTPSEnable"] != nil || nested["SOCKSEnable"] != nil,
               containsProxyConfiguration(nested) {
                return true
            }
        }
        return false
    }

    @inline(never)
    public func inspectAndPresentIfNeeded() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.inspectAndPresentIfNeeded() }
            return
        }
        let interception = detectedInterceptionDetail()
        let proxyDetected = interception == nil && captureConfigurationDetected()
        guard interception != nil || proxyDetected else { return }
        lock.lock()
        if presenting {
            lock.unlock()
            return
        }
        guard let top = Self.topViewController(), !(top is UIAlertController) else { return }
        presenting = true
        lock.unlock()

        let title = interception != nil ? "检测到抓包：请关闭对应的脚本后，重新打开 App" : "检测到网络抓包环境"
        let detail = interception ?? "检测到系统代理或自动代理配置"
        let alert = UIAlertController(
            title: title,
            message: detail + "。点击“确定”后应用将立即退出。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "确定", style: .destructive, handler: { _ in
            MOMCaptureGuard.terminateImmediately()
        }))
        top.present(alert, animated: true)
    }

    @inline(never)
    private static func terminateImmediately() -> Never {
        fflush(nil)
        _exit(0)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let keyWindow = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        return visibleController(from: keyWindow?.rootViewController)
    }

    private static func visibleController(from controller: UIViewController?) -> UIViewController? {
        guard let controller else { return nil }
        if let presented = controller.presentedViewController {
            return visibleController(from: presented)
        }
        if let navigation = controller as? UINavigationController {
            return visibleController(from: navigation.visibleViewController) ?? controller
        }
        if let tab = controller as? UITabBarController {
            return visibleController(from: tab.selectedViewController) ?? controller
        }
        return controller
    }
}

// MARK: - 可观察性收敛

enum MOMObservability {
    @inline(never)
    static func harden() {
        #if !DEBUG
        setenv("OS_ACTIVITY_MODE", "disable", 1)
        if let devNull = fopen("/dev/null", "w") {
            dup2(fileno(devNull), STDOUT_FILENO)
            dup2(fileno(devNull), STDERR_FILENO)
            fclose(devNull)
        }
        #endif
    }
}

// MARK: - 完整性校验

public extension Notification.Name {
    static let momIntegrityTampered = Notification.Name("mom.security.integrity.tampered")
}

public final class MOMIntegrityGuard {
    public static let shared = MOMIntegrityGuard()

    private let lock = NSLock()
    private var blocked = false
    private var blockedReason = ""
    private var lastFullAudit = Date.distantPast
    private var lastAuditResult = MOMAuditResult(ok: false, reason: "未校验")

    private init() {}

    public var isBlocked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return blocked
    }

    public var reason: String {
        lock.lock()
        defer { lock.unlock() }
        return blockedReason
    }

    public func markTampered(_ reason: String) {
        lock.lock()
        let wasBlocked = blocked
        blocked = true
        blockedReason = reason
        lock.unlock()
        if !wasBlocked {
            // 统一异步回主线程投递，避免资源读取发生在 SwiftUI body 求值期间时
            // 同步改 @State 触发未定义行为。
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .momIntegrityTampered, object: nil)
            }
        }
    }

    public func auditFull(force: Bool = false) -> MOMAuditResult {
        lock.lock()
        if !force, Date().timeIntervalSince(lastFullAudit) < 2.0 {
            let cached = lastAuditResult
            lock.unlock()
            return cached
        }
        lock.unlock()

        let environment = MOMRuntimeGuard.shared.checkEnvironment(denyAttach: false)
        if !environment.ok {
            markTampered(environment.reason)
            return remember(ok: false, reason: environment.reason)
        }
        if let failure = verifyBinaryText() {
            markTampered(failure)
            return remember(ok: false, reason: failure)
        }
        if let failure = verifyBundleSealAndFiles() {
            markTampered(failure)
            return remember(ok: false, reason: failure)
        }
        if isBlocked {
            return remember(ok: false, reason: reason)
        }
        return remember(ok: true, reason: "")
    }

    private func remember(ok: Bool, reason: String) -> MOMAuditResult {
        let result = MOMAuditResult(ok: ok, reason: reason)
        lock.lock()
        lastFullAudit = Date()
        lastAuditResult = result
        lock.unlock()
        return result
    }

    @inline(never)
    private static func sealedDigest(_ raw: String, marker: String) -> String? {
        var value = raw
        if value.hasPrefix(marker) {
            value.removeFirst(marker.count)
        }
        if value.count != 64 || value == String(repeating: "0", count: 64) { return nil }
        return value
    }

    @inline(never)
    private func verifyBinaryText() -> String? {
        guard let expected = Self.sealedDigest(MOMIntegritySeal.expectedTextHash,
                                               marker: "MOM_SEAL_TEXT_SHA256_") else { return "代码指纹未注入" }
        guard let executable = Bundle.main.executableURL,
              let data = try? Data(contentsOf: executable, options: [.mappedIfSafe]),
              let range = Self.machOSectionRange(data: data, segment: "__TEXT", section: "__text") else {
            return "可执行文件不可读"
        }
        let digest = MOMVaultCrypto.sha256Hex(data.subdata(in: range))
        if !MOMVaultCrypto.constantTimeEquals(digest, expected) { return "可执行代码校验失败" }
        return nil
    }

    @inline(never)
    private func verifyBundleSealAndFiles() -> String? {
        guard let expected = Self.sealedDigest(MOMIntegritySeal.expectedBundleHash,
                                               marker: "MOM_SEAL_BUNDLE_SHA256_") else { return "资源印记未注入" }
        let bundleURL = Bundle.main.bundleURL
        let sealURL = bundleURL.appendingPathComponent(MOMResourceManifest.sealPath)
        guard let sealPackage = try? Data(contentsOf: sealURL, options: [.mappedIfSafe]) else { return "资源封印缺失" }
        if !MOMVaultCrypto.constantTimeEquals(MOMVaultCrypto.sha256Hex(sealPackage), expected) { return "资源封印校验失败" }
        guard let sealData = MOMVaultCrypto.open(sealPackage),
              let root = try? JSONSerialization.jsonObject(with: sealData) as? [String: Any],
              let files = root["files"] as? [[String: Any]], files.count > 4 else {
            return "资源封印损坏"
        }
        var recorded = Set<String>()
        for item in files {
            guard let path = item["p"] as? String, let hash = item["h"] as? String else { return "资源封印字段异常" }
            recorded.insert(path)
            let url = bundleURL.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                  MOMVaultCrypto.sha256Hex(data) == hash else {
                return "文件校验失败:\(path)"
            }
        }
        recorded.insert(MOMResourceManifest.sealPath)
        let executableName = Bundle.main.executableURL?.lastPathComponent ?? "MOM"
        recorded.insert(executableName)
        let ignoredDirs: Set<String> = ["_CodeSignature", "SC_Info"]
        let ignoredFiles: Set<String> = [".DS_Store", "embedded.mobileprovision", "PkgInfo", "CodeResources"]
        guard let enumerator = FileManager.default.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return "资源目录不可枚举" }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let relative = url.path.replacingOccurrences(of: bundleURL.path + "/", with: "")
            let parts = relative.split(separator: "/").map(String.init)
            if let first = parts.first, ignoredDirs.contains(first) { continue }
            if let last = parts.last, ignoredFiles.contains(last) { continue }
            if relative.hasPrefix("._") { continue }
            if !recorded.contains(relative) { return "发现未登记文件:\(relative)" }
        }
        return nil
    }

    @inline(never)
    private static func machOSectionRange(data: Data, segment: String, section: String) -> Range<Int>? {
        guard data.count > 32 else { return nil }
        let magic: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        guard magic == 0xfeedfacf else { return nil }
        let ncmds: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: 16, as: UInt32.self) }
        var offset = 32
        var index: UInt32 = 0
        while index < ncmds, offset + 8 <= data.count {
            let cmd: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) }
            let cmdsize: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: offset + 4, as: UInt32.self) }
            if cmdsize < 8 || offset + Int(cmdsize) > data.count { return nil }
            if cmd == 0x19, cmdsize >= 72 {
                let nsects: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: offset + 64, as: UInt32.self) }
                var sectionOffset = offset + 72
                var s: UInt32 = 0
                while s < nsects, sectionOffset + 80 <= offset + Int(cmdsize) {
                    let sectName = Self.cString(data, at: sectionOffset, max: 16)
                    let segName = Self.cString(data, at: sectionOffset + 16, max: 16)
                    if sectName == section && segName == segment {
                        let size: UInt64 = data.withUnsafeBytes { $0.load(fromByteOffset: sectionOffset + 40, as: UInt64.self) }
                        let fileOffset: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: sectionOffset + 48, as: UInt32.self) }
                        let start = Int(fileOffset)
                        let end = start + Int(size)
                        guard start >= 0, end <= data.count, end > start else { return nil }
                        return start..<end
                    }
                    sectionOffset += 80
                    s += 1
                }
            }
            offset += Int(cmdsize)
            index += 1
        }
        return nil
    }

    private static func cString(_ data: Data, at offset: Int, max length: Int) -> String {
        let end = min(offset + length, data.count)
        guard offset < end else { return "" }
        let slice = data[offset..<end]
        let bytes = slice.prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }
}

// MARK: - 启动守卫界面

public struct MOMIntegrityGate<Content: View>: View {
    private let content: Content
    @State private var phase: Phase = .checking

    private enum Phase: Equatable {
        case checking
        case ready
        case blocked
    }

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ZStack {
            switch phase {
            case .checking:
                Color.black.ignoresSafeArea()
            case .ready:
                content
            case .blocked:
                MOMIntegrityBlockedView()
            }
        }
        .onAppear { runAudit() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            runAudit()
        }
        .onReceive(NotificationCenter.default.publisher(for: .momIntegrityTampered)) { _ in
            phase = .blocked
        }
    }

    private func runAudit() {
        if phase == .blocked { return }
        Task.detached(priority: .userInitiated) {
            let result = MOMIntegrityGuard.shared.auditFull()
            await MainActor.run {
                phase = result.ok ? .ready : .blocked
            }
        }
    }
}

public struct MOMIntegrityBlockedView: View {
    public init() {}

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.shield.fill")
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(Color.red)
                Text("应用完整性校验失败")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                Text("安装包或资源已被修改，已停止运行。请从官方渠道重新下载安装。")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .padding(.horizontal, 36)
                let reason = MOMIntegrityGuard.shared.reason
                if !reason.isEmpty {
                    Text("诊断信息：\(reason)")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color.white.opacity(0.45))
                        .padding(.horizontal, 36)
                }
            }
        }
    }
}
