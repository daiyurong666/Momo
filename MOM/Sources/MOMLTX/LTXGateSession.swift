import Foundation
import Combine
import MOMGate

public struct LTXGateCredentials: Sendable, Equatable {
    public let cookieHeader: String
    public let userAgent: String
    public let capturedAt: Date
}

/// LTX 过门凭证管理：只接受用户可见 WKWebView 手动过门写入的 Cookie。
/// 不再创建隐藏 WKWebView，也不执行自动点击；API / 封面请求可由项目代理池转发。
/// `isVerified` 统一驱动封面列表与详情页的过门状态，手动过门成功后立即刷新，不保留滞后的「未过门」。
@MainActor
public final class LTXGateSession: ObservableObject {
    public static let host = "ltxlib.dpdns.org"
    public static let origin = "https://ltxlib.dpdns.org/"
    public static let verifiedAtDefaultsKey = "mom.ltx.gate.verifiedAt.v2"
    public static let shared = LTXGateSession()

    @Published public private(set) var isVerified: Bool = false

    private static let verifiedTTL: TimeInterval = 12 * 60 * 60

    private init() {
        isVerified = storedCredentials() != nil
    }

    /// 重新读取 12h TTL 与凭证库状态；页面出现或回到前台时调用，避免过期后仍显示已过门。
    public func refreshVerificationState() {
        let next = storedCredentials() != nil
        if next != isVerified { isVerified = next }
    }

    public func storedCredentials() -> LTXGateCredentials? {
        let verifiedAt = UserDefaults.standard.double(forKey: Self.verifiedAtDefaultsKey)
        guard verifiedAt > 0, Date().timeIntervalSince1970 - verifiedAt < Self.verifiedTTL else { return nil }
        let header = MOMGateCredentialVault.shared.cookieHeader(forHost: Self.host) ?? ""
        guard Self.hasSessionCookie(header) else { return nil }
        let ua = MOMBrowserIdentity.safariUserAgent(forHost: Self.host)
        return LTXGateCredentials(cookieHeader: header, userAgent: ua, capturedAt: Date(timeIntervalSince1970: verifiedAt))
    }

    @discardableResult
    public func markManualVerified(cookieHeader: String) -> Bool {
        let header = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.hasSessionCookie(header) else { return false }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.verifiedAtDefaultsKey)
        isVerified = true
        return true
    }

    public func clear() {
        UserDefaults.standard.removeObject(forKey: Self.verifiedAtDefaultsKey)
        MOMGateCredentialVault.shared.removeCredential(forHost: Self.host)
        isVerified = false
    }

    public static func hasSessionCookie(_ cookieHeader: String) -> Bool {
        !cookieNameList(cookieHeader).isEmpty
    }

    static func cookieNameList(_ header: String) -> String {
        header.split(separator: ";").compactMap { part -> String? in
            let name = part.split(separator: "=").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.isEmpty ? nil : name
        }.joined(separator: ",")
    }
}