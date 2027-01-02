import Foundation
import MOMDesign
import MOMGate

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 123AV 站点统一取数：直连优先；遇到 Cloudflare 挑战、openresty 404 伪装页或年龄门时，
/// 自动复用 MOMGate 隐藏浏览器通道静默过门，再重试直连，仍受限时走同源浏览器文档读取。
/// 123AV-FC2 列表、详情以及需要过门的 123AV 页面都从这里进入，避免各处散落直连逻辑。
@MainActor
enum Jav123AVGateFetcher {
    static let siteHost = "123av.com"
    static let homeURL = URL(string: "https://123av.com/cn/")!

    static func fetchHTML(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 25,
        isUsable: ((String) -> Bool)? = nil
    ) async throws -> String {
        let host = url.host?.lowercased() ?? siteHost
        var mergedHeaders = headers
        if mergedHeaders["Referer"] == nil && mergedHeaders["referer"] == nil {
            mergedHeaders["Referer"] = "https://123av.com/cn/"
        }
        if mergedHeaders["Accept"] == nil && mergedHeaders["accept"] == nil {
            mergedHeaders["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        }

        var lastError: Error?
        do {
            let html = try await MOMDirectHTTP.fetchText(url: url, headers: mergedHeaders, timeout: timeout)
            if isUsable?(html) ?? true {
                return html
            }
            lastError = JavError.empty("123AV 页面未返回可用内容")
        } catch {
            lastError = error
        }

        MOMRuntimeLog.log("[Jav] 123AV 直连受限，启动自动过门 host=\(host) path=\(url.path) reason=\(lastError?.localizedDescription ?? "-")")
        let passed = await MOMCloudflareBypass.shared.ensurePass(host: host, sourceURL: homeURL)
        if passed {
            do {
                let html = try await MOMDirectHTTP.fetchText(url: url, headers: mergedHeaders, timeout: timeout)
                if isUsable?(html) ?? true {
                    MOMRuntimeLog.log("[Jav] 123AV 静默过门后直连成功 host=\(host) path=\(url.path)")
                    return html
                }
            } catch {
                lastError = error
            }
        }
        do {
            let document = try await MOMCloudflareBypass.shared.loadDocument(url: url, timeout: max(timeout, 45))
            if isUsable?(document.html) ?? true {
                MOMRuntimeLog.log("[Jav] 123AV 浏览器通道读取成功 host=\(host) path=\(url.path) bytes=\(document.html.utf8.count)")
                return document.html
            }
            lastError = JavError.empty("123AV 浏览器通道仍未返回有效页面")
        } catch {
            lastError = error
        }
        if let lastError { throw lastError }
        throw JavError.http(403, host)
    }
}