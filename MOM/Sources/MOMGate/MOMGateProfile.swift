import Foundation
import WebKit
import UIKit

// MARK: - 站点过门档案（对齐 5.1 PeachSitePassProfile）

public enum MOMGateChallengeKind: String, Codable, Sendable {
    case none
    case managed
    case jsChallenge = "js_challenge"
    case interactive
    case unknown
}

public enum MOMGateFailureReason: String, Codable, Sendable {
    case none
    case noChallenge = "no_challenge"
    case noCheckbox = "no_checkbox"
    case clickMissed = "click_missed"
    case solveTimeout = "solve_timeout"
    case rejected
    case cooldown
    case noHostWindow = "no_host_window"
    case noCredential = "no_credential"
    case contentNotRecovered = "content_not_recovered"
}

public struct MOMGateProfile: Sendable, Equatable {
    public let host: String
    public let challengeKind: MOMGateChallengeKind
    public let timeout: TimeInterval
    public let pollInterval: TimeInterval
    public let requiresVisibleWebView: Bool
    public let skipAutomaticPass: Bool
    public let probeBeforePass: Bool

    public init(
        host: String,
        challengeKind: MOMGateChallengeKind = .unknown,
        timeout: TimeInterval = 32,
        pollInterval: TimeInterval = 0.8,
        requiresVisibleWebView: Bool = false,
        skipAutomaticPass: Bool = false,
        probeBeforePass: Bool = true
    ) {
        self.host = host
        self.challengeKind = challengeKind
        self.timeout = timeout
        self.pollInterval = pollInterval
        self.requiresVisibleWebView = requiresVisibleWebView
        self.skipAutomaticPass = skipAutomaticPass
        self.probeBeforePass = probeBeforePass
    }

    /// 5.1 交互式档案：需要真实浏览器完成 Turnstile 的 host。
    private static let interactiveHosts: [(String, TimeInterval)] = [
        ("ltxlib.dpdns.org", 90),
        ("ltxlib.com", 90),
        ("jable.tv", 75),
        ("javranking.cc", 75),
        ("javplaypro.cc", 75),
        ("fc2ppv-db.com", 75),
        ("javten.com", 75),
        ("javlibrary.com", 75),
    ]

    /// 5.1 免自动过门 host：页面/API 无 CF 挑战或属于视频资源/独立模块源。
    private static let skipHosts: [String] = [
        "api.video.dmm.co.jp", "r18.dev", "stashdb.org", "theporndb.net",
        "adult.contents.fc2.com", "seesaawiki.jp", "whos.tv", "dmm.co.jp",
        "1pondo.tv", "k-mib.com", "fc2cmadb.com", "avbase.net", "javbus.com",
        "vixen.com", "prestige-av.com", "mgstage.com", "faleno.jp", "dahlia-av.jp",
        "s1s1s1.com", "freejavbt.com", "airavmk.com", "javarchive.com",
        "javcosmos.com", "javday.app", "javday.one", "huangguoai.com", "51cg1.com",
        "javmenu.com", "xchina.co", "manko.fun", "sukebei.nyaa.si",
        "avscan.cc", "netflav.com", "pics.dmm.co.jp", "awsimgsrc.dmm.co.jp",
    ]

    public static func hostMatches(_ host: String, pattern: String) -> Bool {
        let h = host.lowercased()
        let p = pattern.lowercased()
        guard !h.isEmpty, !p.isEmpty else { return false }
        return h == p || h.hasSuffix("." + p)
    }

    public static func shouldSkipAutomaticPass(host: String) -> Bool {
        let h = host.lowercased()
        guard !h.isEmpty else { return false }
        if skipHosts.contains(where: { hostMatches(h, pattern: $0) }) { return true }
        if h.hasPrefix("api.") { return true }
        if h.hasSuffix(".dev") { return true }
        return false
    }

    public static func profile(forHost host: String) -> MOMGateProfile {
        let normalized = host.lowercased()
        if shouldSkipAutomaticPass(host: normalized) {
            return MOMGateProfile(
                host: normalized,
                challengeKind: .none,
                timeout: 32,
                pollInterval: 0.8,
                requiresVisibleWebView: false,
                skipAutomaticPass: true,
                probeBeforePass: false
            )
        }
        for (pattern, timeout) in interactiveHosts where hostMatches(normalized, pattern: pattern) {
            return MOMGateProfile(
                host: normalized,
                challengeKind: .interactive,
                timeout: timeout,
                pollInterval: 0.8,
                requiresVisibleWebView: true,
                skipAutomaticPass: false,
                probeBeforePass: false
            )
        }
        return MOMGateProfile(host: normalized)
    }
}

// MARK: - 统一真实 Safari 身份（不携带应用尾巴）

public enum MOMBrowserIdentity {
    /// 与 5.1 PeachSitePassProfile.safariUserAgentForHost 同口径：
    /// 使用系统真实版本生成 Safari UA，不拼接 Momo/MOM 等应用标识。
    public static var safariUserAgent: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let major = max(version.majorVersion, 15)
        let minor = max(version.minorVersion, 0)
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(major)_\(minor) like Mac OS X) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + "Version/\(major).\(minor) Mobile/15E148 Safari/604.1"
    }

    public static let acceptLanguage = "zh-CN,zh;q=0.9,en;q=0.8"

    public static func safariUserAgent(forHost host: String) -> String {
        _ = host
        return safariUserAgent
    }

    public static func headers(
        host: String,
        referer: String? = nil,
        accept: String = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    ) -> [String: String] {
        var result: [String: String] = [
            "User-Agent": safariUserAgent(forHost: host),
            "Accept": accept,
            "Accept-Language": acceptLanguage,
        ]
        if let referer, !referer.isEmpty {
            result["Referer"] = referer
        }
        return result
    }
}

/// 干净 WebKit 指纹：标准持久的 WKWebsiteDataStore + 系统原生 WKWebView，
/// 不修改 navigator、Canvas、WebGL、时区等指纹字段，隐藏/可见页面共用同一配置。
public enum MOMFingerprintPolicy {
    @MainActor
    public static func makeConfiguration(turnstileHandler: WKScriptMessageHandler? = nil, ephemeral: Bool = false) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = ephemeral ? .nonPersistent() : .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsInlineMediaPlayback = false
        configuration.allowsPictureInPictureMediaPlayback = false
        let controller = configuration.userContentController
        controller.addUserScript(MOMTurnstileSolver.userScript())
        controller.add(MOMGateMessageBridge(), name: "momGateBridge")
        if let turnstileHandler {
            controller.add(turnstileHandler, name: "momGate")
        }
        return configuration
    }

    @MainActor
    public static func makeWebView(host: String, turnstileHandler: WKScriptMessageHandler? = nil) -> WKWebView {
        let configuration = makeConfiguration(turnstileHandler: turnstileHandler)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        webView.customUserAgent = MOMBrowserIdentity.safariUserAgent(forHost: host)
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        return webView
    }
}

// MARK: - 错误类型

public enum MOMGateError: LocalizedError, Sendable {
    case challenge(host: String)
    case firewallBlocked(host: String)
    case http(status: Int, host: String)
    case timeout(host: String)
    case noHostWindow
    case noCredential(host: String)
    case contentNotRecovered(host: String)
    case heavyWorkPaused(host: String)
    case parse(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .challenge(let host):
            return "站点 \(host) 要求 Cloudflare 人机验证，请在该站点的过门验证页完成验证后重试"
        case .firewallBlocked(let host):
            return "站点 \(host) 拒绝当前出口访问（WAF 封禁），过门无法解决，请更换网络或代理节点后重试"
        case .http(let status, let host):
            return "站点 \(host) 返回 HTTP \(status)"
        case .timeout(let host):
            return "站点 \(host) 读取超时，请检查网络或代理后重试"
        case .noHostWindow:
            return "当前没有可用窗口，无法建立浏览器通道"
        case .noCredential(let host):
            return "站点 \(host) 尚未完成验证"
        case .contentNotRecovered(let host):
            return "站点 \(host) 过门后仍未读取到目标内容"
        case .heavyWorkPaused(let host):
            return "站点 \(host) 的隐藏浏览器过门被前台重任务暂停（未授权的后台通道）"
        case .parse(let message):
            return "页面解析失败：\(message)"
        case .network(let message):
            return "网络请求失败：\(message)"
        }
    }
}