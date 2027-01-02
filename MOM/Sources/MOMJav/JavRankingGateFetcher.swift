import Foundation
import MOMDesign
import MOMGate

/// JavRanking 站点统一取数：直连优先；遇到 Cloudflare 挑战或年龄门时，
/// 自动复用 MOMGate 隐藏浏览器通道静默过门（自动确认「我已满 18 岁并同意」），
/// 随后用凭据重试直连，仍受限时改走同源浏览器 fetch。用户无需再进入「设置 → 过门能力」手动验证。
@MainActor
enum JavRankingGateFetcher {
    private static let siteHost = "javranking.cc"
    private static let homeURL = URL(string: "https://javranking.cc/zh-hans/")!

    static func fetchHTML(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 40
    ) async throws -> String {
        do {
            return try await MOMDirectHTTP.fetchText(url: url, headers: headers, timeout: timeout)
        } catch {
            guard shouldAutoPass(after: error), !isFirewallBlocked(error) else { throw error }
            let passed = await autoPass(host: url.host?.lowercased() ?? siteHost, after: error, path: url.path)
            if passed {
                do {
                    let html = try await MOMDirectHTTP.fetchText(url: url, headers: headers, timeout: timeout)
                    MOMRuntimeLog.log("[Jav] JavRanking 静默过门后直连成功 path=\(url.path)")
                    return html
                } catch {
                    MOMRuntimeLog.log("[Jav] JavRanking 过门后直连仍受限，切换浏览器通道 path=\(url.path) reason=\(error.localizedDescription)")
                }
            }
            let document = try await MOMCloudflareBypass.shared.loadDocument(url: url, timeout: max(timeout, 75))
            MOMRuntimeLog.log("[Jav] JavRanking 浏览器通道读取成功 path=\(url.path) bytes=\(document.html.utf8.count)")
            return document.html
        }
    }

    static func fetchJSONData(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 60
    ) async throws -> Data {
        do {
            let data = try await fetchDirectJSON(url: url, headers: headers, timeout: timeout)
            return data
        } catch {
            guard shouldAutoPass(after: error), !isFirewallBlocked(error) else { throw error }
            let passed = await autoPass(host: url.host?.lowercased() ?? siteHost, after: error, path: url.path)
            if passed {
                do {
                    let data = try await fetchDirectJSON(url: url, headers: headers, timeout: timeout)
                    MOMRuntimeLog.log("[Jav] JavRanking 静默过门后 JSON 直连成功 path=\(url.path) bytes=\(data.count)")
                    return data
                } catch {
                    MOMRuntimeLog.log("[Jav] JavRanking 过门后 JSON 直连仍受限，切换浏览器通道 path=\(url.path) reason=\(error.localizedDescription)")
                }
            }
            let browserData = try await MOMCloudflareBypass.shared.fetchJSON(url: url, timeout: max(timeout, 75))
            guard looksLikeJSON(browserData) else {
                throw MOMGateError.contentNotRecovered(host: url.host?.lowercased() ?? siteHost)
            }
            MOMRuntimeLog.log("[Jav] JavRanking 浏览器通道 JSON 成功 path=\(url.path) bytes=\(browserData.count)")
            return browserData
        }
    }

    /// 主动触发一次静默过门（解析为空等年龄门兜底场景使用），凭据有效时直接复用不启动 WebView。
    static func ensureSitePass() async -> Bool {
        let passed = await MOMCloudflareBypass.shared.ensurePass(host: siteHost, sourceURL: homeURL)
        MOMRuntimeLog.log("[Jav] JavRanking 主动静默过门 passed=\(passed)")
        return passed
    }

    static func looksLikeJSON(_ data: Data) -> Bool {
        guard let first = data.first(where: { byte in
            !(byte == 9 || byte == 10 || byte == 13 || byte == 32)
        }) else { return false }
        return first == 0x7B || first == 0x5B
    }

    private static func fetchDirectJSON(
        url: URL,
        headers: [String: String],
        timeout: TimeInterval
    ) async throws -> Data {
        let (data, _) = try await MOMDirectHTTP.fetchData(url: url, headers: headers, timeout: timeout)
        guard looksLikeJSON(data) else {
            throw MOMGateError.challenge(host: url.host?.lowercased() ?? siteHost)
        }
        return data
    }

    private static func autoPass(host: String, after error: Error, path: String) async -> Bool {
        let targetHost = host.isEmpty ? siteHost : host
        MOMRuntimeLog.log("[Jav] JavRanking 直连需过门，启动静默过门 host=\(targetHost) path=\(path) reason=\(error.localizedDescription)")
        let passed = await MOMCloudflareBypass.shared.ensurePass(host: targetHost, sourceURL: homeURL)
        MOMRuntimeLog.log("[Jav] JavRanking 静默过门结束 host=\(targetHost) passed=\(passed)")
        return passed
    }

    private static func shouldAutoPass(after error: Error) -> Bool {
        guard let gate = error as? MOMGateError else { return false }
        switch gate {
        case .challenge:
            return true
        case .http(let status, _):
            return status == 403 || status == 429 || status == 503
        case .contentNotRecovered:
            return true
        default:
            return false
        }
    }

    private static func isFirewallBlocked(_ error: Error) -> Bool {
        guard let gate = error as? MOMGateError else { return false }
        if case .firewallBlocked = gate { return true }
        return false
    }
}