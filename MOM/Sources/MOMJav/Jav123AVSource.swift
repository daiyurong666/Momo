import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 123AV 独立播放源解析器（不依赖 MOMHub / 订阅运行时）。
/// 流程：番号搜索 → 详情页解析 player episodes → 嵌入页换取 stream JSON → 拉取 HLS master 解析全部清晰度。
public struct Jav123AVEpisode: Equatable, Sendable {
    public let number: Int
    public let name: String
    public let url: URL

    public init(number: Int, name: String, url: URL) {
        self.number = number
        self.name = name
        self.url = url
    }
}

public struct Jav123AVVariant: Equatable, Sendable {
    public let url: URL
    public let bandwidth: Int?
    public let resolution: String
    public let quality: String

    public init(url: URL, bandwidth: Int?, resolution: String, quality: String) {
        self.url = url
        self.bandwidth = bandwidth
        self.resolution = resolution
        self.quality = quality
    }
}

public enum Jav123AVParser {
    public static let origin = "https://123av.com"
    public static let baseURL = URL(string: "https://123av.com/cn/")!

    private static let anchorRegex = try? NSRegularExpression(
        pattern: #"<a\b([^>]*href\s*=\s*["'][^"']*/cn/v/[^"']+["'][^>]*)>([\s\S]*?)</a>"#,
        options: [.caseInsensitive]
    )
    private static let attrRegex = try? NSRegularExpression(
        pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: []
    )
    private static let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [])
    private static let playerRegex = try? NSRegularExpression(
        pattern: #"x-data\s*=\s*"player\(JSON\.parse\('([\s\S]*?)'\)"#,
        options: [.caseInsensitive]
    )
    private static let iframePathRegex = try? NSRegularExpression(
        pattern: #"https?://[^"'\s<>]+/e/[A-Za-z0-9_-]+(?:\?[^"'\s<>]*)?"#,
        options: [.caseInsensitive]
    )
    private static let streamInfRegex = try? NSRegularExpression(
        pattern: #"#EXT-X-STREAM-INF:([^\r\n]+)"#,
        options: [.caseInsensitive]
    )

    // MARK: URL

    public static func normalizedCode(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    public static func codeKey(_ text: String) -> String {
        text.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    public static func searchURL(for code: String) -> URL? {
        let normalized = normalizedCode(code)
        guard !normalized.isEmpty else { return nil }
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? normalized
        return URL(string: "\(origin)/cn/search?keyword=\(encoded)")
    }

    public static func detailURL(forSlug slug: String) -> URL? {
        let clean = slug.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
        guard !clean.isEmpty else { return nil }
        let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
        return URL(string: "\(origin)/cn/v/\(encoded)")
    }

    // MARK: 搜索

    /// 从 123AV 搜索结果中挑出与番号最匹配的作品；优先 slug 精确匹配，其次标题以番号开头，再其次包含番号。
    public static func matchSearchSlug(_ html: String, code: String) -> String? {
        let normalized = normalizedCode(code)
        let key = codeKey(normalized)
        guard !key.isEmpty else { return nil }
        let ns = html as NSString
        let matches = anchorRegex?.matches(in: html, range: NSRange(location: 0, length: ns.length)) ?? []
        var best: (slug: String, score: Int)?
        for match in matches where match.numberOfRanges > 2 {
            let attrs = attributes(of: ns.substring(with: match.range(at: 1)))
            guard let rawHref = attrs["href"],
                  let href = rawHref.removingPercentEncoding ?? Optional(rawHref),
                  let range = href.range(of: "/cn/v/", options: .caseInsensitive) else { continue }
            let slug = String(href[range.upperBound...]).components(separatedBy: CharacterSet(charactersIn: "/?#")).first ?? ""
            guard !slug.isEmpty else { continue }
            let title = cleanText(ns.substring(with: match.range(at: 2)))
            let slugKey = codeKey(slug)
            let codePattern = "(?<![A-Z0-9])" + NSRegularExpression.escapedPattern(for: normalized) + "(?![A-Z0-9])"
            let titleExactPrefix = title.range(of: "^" + codePattern, options: [.regularExpression, .caseInsensitive]) != nil
            let titleHasCode = title.range(of: codePattern, options: [.regularExpression, .caseInsensitive]) != nil
            let slugHasCode = slug.range(of: codePattern, options: [.regularExpression, .caseInsensitive]) != nil
            var score = 0
            if slugKey == key { score += 100 }
            else if slugKey.hasPrefix(key) { score += 70 }
            if titleExactPrefix { score += 60 }
            else if titleHasCode { score += 45 }
            if slugHasCode { score += 20 }
            guard score > 0 else { continue }
            if best == nil || score > best!.score {
                best = (slug, score)
            }
            if score >= 160 { break }
        }
        return best?.slug
    }

    // MARK: 详情页 episodes

    public static func parseEpisodes(fromDetailHTML html: String) -> [Jav123AVEpisode] {
        let ns = html as NSString
        if let match = playerRegex?.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges > 1 {
            let rawJS = ns.substring(with: match.range(at: 1))
            let decoded = unescapeJSString(rawJS)
            if let data = decoded.data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                var episodes: [Jav123AVEpisode] = []
                for (index, item) in array.enumerated() {
                    guard let rawURL = item["url"] as? String,
                          let url = resolveURL(rawURL, base: baseURL) else { continue }
                    let number = (item["number"] as? NSNumber)?.intValue ?? (index + 1)
                    let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    episodes.append(Jav123AVEpisode(number: number, name: (name?.isEmpty ?? true) ? "\(number)" : name!, url: url))
                }
                if !episodes.isEmpty { return episodes }
            }
        }
        // 兜底：详情 HTML 中直接出现的 /e/<hash> 嵌入地址。
        let matches = iframePathRegex?.matches(in: html, range: NSRange(location: 0, length: ns.length)) ?? []
        var episodes: [Jav123AVEpisode] = []
        var seen = Set<String>()
        for match in matches {
            let raw = ns.substring(with: match.range).replacingOccurrences(of: "\\/", with: "/")
            guard let url = resolveURL(raw, base: baseURL), seen.insert(url.absoluteString).inserted else { continue }
            episodes.append(Jav123AVEpisode(number: episodes.count + 1, name: "\(episodes.count + 1)", url: url))
        }
        return episodes
    }

    // MARK: 嵌入页 → stream JSON

    public static func streamEndpoint(for iframeURL: URL) -> URL? {
        guard let scheme = iframeURL.scheme, let host = iframeURL.host,
              let components = URLComponents(url: iframeURL, resolvingAgainstBaseURL: false) else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        guard let last = parts.last, !last.isEmpty else { return nil }
        let hashId = last == "e" ? (parts.dropLast().last ?? last) : last
        var queryItems = [URLQueryItem(name: "id", value: hashId)]
        if let existing = components.queryItems {
            queryItems.append(contentsOf: existing.filter { $0.name.lowercased() != "id" })
        }
        var streamComponents = URLComponents()
        streamComponents.scheme = scheme
        streamComponents.host = host
        streamComponents.port = components.port
        streamComponents.path = "/stream"
        streamComponents.queryItems = queryItems
        return streamComponents.url
    }

    public static func parseStreamResponse(_ data: Data, baseURL: URL) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let status = root["status"] as? String, status.lowercased() != "ok" { return nil }
        let media = root["media"] as? [String: Any] ?? root
        for key in ["stream", "url", "hls", "m3u8"] {
            if let raw = media[key] as? String, let url = resolveURL(raw, base: baseURL) { return url }
        }
        return nil
    }

    // MARK: HLS master 清晰度

    public static func parseMasterPlaylist(_ text: String, baseURL: URL) -> [Jav123AVVariant] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var variants: [Jav123AVVariant] = []
        var seen = Set<String>()
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.uppercased().hasPrefix("#EXT-X-STREAM-INF:") {
                let attrsText = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
                let attrs = parseAttributeList(attrsText)
                let resolution = attrs["RESOLUTION"] ?? ""
                let bandwidth = attrs["BANDWIDTH"].flatMap { Int($0) }
                var next = index + 1
                while next < lines.count && (lines[next].isEmpty || lines[next].hasPrefix("#")) { next += 1 }
                if next < lines.count, let url = resolveURL(lines[next], base: baseURL), seen.insert(url.absoluteString).inserted {
                    let quality = qualityLabel(resolution: resolution, bandwidth: bandwidth)
                    variants.append(Jav123AVVariant(url: url, bandwidth: bandwidth, resolution: resolution, quality: quality))
                }
                index = max(next, index + 1)
                continue
            }
            index += 1
        }
        if variants.isEmpty && (text.uppercased().contains("#EXTINF") || text.uppercased().contains("#EXT-X-TARGETDURATION")) {
            let quality = qualityFromURL(baseURL) ?? "未知"
            variants.append(Jav123AVVariant(url: baseURL, bandwidth: nil, resolution: "", quality: quality))
        }
        return variants.sorted { lhs, rhs in
            let lh = resolutionHeight(lhs.resolution)
            let rh = resolutionHeight(rhs.resolution)
            if lh != rh { return lh > rh }
            return (lhs.bandwidth ?? 0) > (rhs.bandwidth ?? 0)
        }
    }

    public static func parseAttributeList(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        let pattern = #"([A-Z0-9-]+)=("[^"]*"|[^,]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return result }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 2 {
            let key = ns.substring(with: match.range(at: 1)).uppercased()
            var value = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    public static func resolutionHeight(_ resolution: String) -> Int {
        let parts = resolution.lowercased().split(separator: "x")
        guard parts.count >= 2, let height = Int(parts[1]) else { return 0 }
        return height
    }

    public static func qualityLabel(resolution: String, bandwidth: Int?) -> String {
        let height = resolutionHeight(resolution)
        if height >= 2160 { return "4K" }
        if height >= 1440 { return "1440P" }
        if height >= 1080 { return "1080P" }
        if height >= 720 { return "720P" }
        if height >= 480 { return "480P" }
        if height >= 360 { return "360P" }
        if height > 0 { return "\(height)P" }
        return "未知"
    }

    private static func qualityFromURL(_ url: URL) -> String? {
        let lower = url.absoluteString.lowercased()
        if lower.contains("2160") || lower.contains("4k") { return "4K" }
        if lower.contains("1440") { return "1440P" }
        if lower.contains("1080") { return "1080P" }
        if lower.contains("720") { return "720P" }
        if lower.contains("480") { return "480P" }
        if lower.contains("360") { return "360P" }
        return nil
    }

    // MARK: 工具

    public static func resolveURL(_ raw: String, base: URL) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "\\/", with: "/")
        value = value.replacingOccurrences(of: "&amp;", with: "&")
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") { value = "https:" + value }
        guard let url = URL(string: value, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    public static func cleanText(_ html: String) -> String {
        let text = tagRegex?.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: " ") ?? html
        return decodeEntities(text)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func decodeEntities(_ text: String) -> String {
        var result = text
        let map = [
            "&amp;": "&", "&quot;": "\"", "&#039;": "'", "&#39;": "'", "&apos;": "'",
            "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "\\/": "/", "\\u0026": "&",
            "\\u0022": "\"",
        ]
        for (key, value) in map {
            result = result.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
        }
        return result
    }

    private static func attributes(of tag: String) -> [String: String] {
        guard let regex = attrRegex else { return [:] }
        let ns = tag as NSString
        var result: [String: String] = [:]
        for match in regex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            var value = ""
            for idx in 2...4 where idx < match.numberOfRanges && match.range(at: idx).location != NSNotFound {
                let candidate = ns.substring(with: match.range(at: idx))
                if !candidate.isEmpty { value = candidate; break }
            }
            if !value.isEmpty { result[key] = value }
        }
        return result
    }

    /// 还原 HTML 内联单引号 JS 字符串字面量（\\ → \、\/ → /、\uXXXX → Unicode）。
    private static func unescapeJSString(_ input: String) -> String {
        let chars = Array(input)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c != "\\" {
                out.append(c)
                i += 1
                continue
            }
            guard i + 1 < chars.count else { break }
            let next = chars[i + 1]
            switch next {
            case "\\":
                out.append("\\")
                i += 2
            case "/":
                out.append("/")
                i += 2
            case "\"":
                out.append("\"")
                i += 2
            case "'":
                out.append("'")
                i += 2
            case "n":
                out.append("\n")
                i += 2
            case "r":
                out.append("\r")
                i += 2
            case "t":
                out.append("\t")
                i += 2
            case "u":
                if i + 5 < chars.count {
                    let hex = String(chars[(i + 2)...(i + 5)])
                    if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                        out.unicodeScalars.append(scalar)
                        i += 6
                        continue
                    }
                }
                out.append(next)
                i += 2
            default:
                out.append(next)
                i += 2
            }
        }
        return out
    }
}

// MARK: - 网络解析器（项目实际调用，同时供 Linux 实测复用）

public final class Jav123AVResolver: @unchecked Sendable {
    public static let shared = Jav123AVResolver()

    public struct ResolveResult: Sendable {
        public let slug: String
        public let episodeCount: Int
        public let streams: [JavStream]
    }

    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"

    public init(timeout: TimeInterval = 18, proxy: [AnyHashable: Any]? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = max(timeout * 2, 30)
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let proxy { configuration.connectionProxyDictionary = proxy }
        self.session = URLSession(configuration: configuration)
    }

    public func resolve(code: String, referer: String = "https://123av.com/cn/") async throws -> ResolveResult {
        let displayCode = Jav123AVParser.normalizedCode(code)
        guard !displayCode.isEmpty, let searchURL = Jav123AVParser.searchURL(for: displayCode) else {
            throw JavError.noPlayback("缺少番号，无法向 123AV 解析正片")
        }
        let searchHTML = try await fetchText(
            url: searchURL,
            headers: [
                "Referer": referer,
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            ]
        )
        guard let slug = Jav123AVParser.matchSearchSlug(searchHTML, code: displayCode),
              let detailURL = Jav123AVParser.detailURL(forSlug: slug) else {
            throw JavError.noPlayback("123AV 未检索到 \(displayCode) 的番号结果")
        }
        let detailHTML = try await fetchText(
            url: detailURL,
            headers: [
                "Referer": searchURL.absoluteString,
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            ]
        )
        return try await resolveFromDetailHTML(detailHTML, detailURL: detailURL, code: displayCode, slug: slug)
    }

    /// 直接用已通过自动过门取得的详情 HTML 解析正片，避免 FC2 番号再走搜索接口或二次过门。
    public func resolveFromDetailHTML(
        _ detailHTML: String,
        detailURL: URL,
        code: String,
        slug: String? = nil
    ) async throws -> ResolveResult {
        let displayCode = Jav123AVParser.normalizedCode(code)
        let episodes = Jav123AVParser.parseEpisodes(fromDetailHTML: detailHTML)
        guard !episodes.isEmpty else {
            throw JavError.noPlayback("123AV 详情页未解析到 \(displayCode) 的播放器地址")
        }
        let resolvedSlug = slug ?? detailURL.pathComponents.last ?? displayCode.lowercased()
        var streams: [JavStream] = []
        var seenStreams = Set<String>()
        for episode in episodes.prefix(6) {
            guard let streamEndpoint = Jav123AVParser.streamEndpoint(for: episode.url) else { continue }
            let streamData = try await fetchData(
                url: streamEndpoint,
                headers: [
                    "Referer": detailURL.absoluteString,
                    "Accept": "application/json, text/plain, */*",
                ]
            )
            guard let mediaURL = Jav123AVParser.parseStreamResponse(streamData, baseURL: streamEndpoint) else {
                continue
            }
            let iframeOrigin = "\(episode.url.scheme ?? "https")://\(episode.url.host ?? "")"
            let playlistHeaders: [String: String] = [
                "Referer": iframeOrigin + "/",
                "Origin": iframeOrigin,
                "Accept": "*/*",
            ]
            let playlistText = try await fetchText(url: mediaURL, headers: playlistHeaders)
            let variants = Jav123AVParser.parseMasterPlaylist(playlistText, baseURL: mediaURL)
            guard !variants.isEmpty else { continue }
            for variant in variants {
                guard seenStreams.insert(variant.url.absoluteString).inserted else { continue }
                var headers = MOMBrowserHeaders.base(userAgent: userAgent, referer: iframeOrigin + "/")
                headers["Origin"] = iframeOrigin
                headers["Accept"] = "*/*"
                let suffix = episodes.count > 1 ? "线路 \(episode.number)" : "正片"
                let quality = variant.quality
                let stream = JavStream(
                    id: variant.url.absoluteString + ":123av",
                    title: "123AV \(suffix) · \(quality)",
                    urlString: variant.url.absoluteString,
                    kind: variant.url.pathExtension.lowercased().isEmpty ? "m3u8" : variant.url.pathExtension.lowercased(),
                    container: "",
                    headers: headers,
                    preview: false,
                    playbackSource: .av123,
                    quality: quality
                )
                streams.append(stream)
                if streams.count >= 16 { break }
            }
            if streams.count >= 16 { break }
        }
        guard !streams.isEmpty else {
            throw JavError.noPlayback("123AV 未返回 \(displayCode) 的可播放清晰度线路")
        }
        return ResolveResult(slug: resolvedSlug, episodeCount: episodes.count, streams: streams)
    }

    // MARK: HTTP

    private func fetchData(url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 18
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw JavError.network("123AV 返回非 HTTP 响应")
                }
                guard (200...299).contains(http.statusCode) else {
                    throw JavError.http(http.statusCode, url.host ?? "123av.com")
                }
                return data
            } catch let error as JavError {
                lastError = error
                if case .http = error { throw error }
            } catch {
                lastError = error
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        if let error = lastError as? JavError { throw error }
        throw JavError.network("123AV 请求失败：\(lastError?.localizedDescription ?? "未知网络错误")")
    }

    private func fetchText(url: URL, headers: [String: String]) async throws -> String {
        let data = try await fetchData(url: url, headers: headers)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .unicode) else {
            throw JavError.parse("123AV 返回内容不是 UTF-8 文本")
        }
        return text
    }
}

private enum MOMBrowserHeaders {
    static func base(userAgent: String, referer: String) -> [String: String] {
        [
            "User-Agent": userAgent,
            "Referer": referer,
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
        ]
    }
}