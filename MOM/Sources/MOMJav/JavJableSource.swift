import Foundation

/// Jable 独立播放源解析器（从内置 com.hghubx.jable.tv 1.1.2 源脚本复刻）
/// 只负责搜索 / 详情页的纯 HTML 解析，方便在 iOS 与 Linux 抽测工具中共用同一份代码。
public struct JavJableVideoCard: Equatable, Sendable {
    public let slug: String
    public let title: String
    public let code: String
    public let detailURL: URL
    public let coverURLString: String

    public init(slug: String, title: String, code: String, detailURL: URL, coverURLString: String) {
        self.slug = slug
        self.title = title
        self.code = code
        self.detailURL = detailURL
        self.coverURLString = coverURLString
    }
}

public enum JavJableParser {
    public static let origin = "https://jable.tv"
    public static let baseURL = URL(string: "https://jable.tv/")!

    private static let anchorRegex = try? NSRegularExpression(
        pattern: #"<a\b([^>]*)>([\s\S]*?)</a>"#,
        options: [.caseInsensitive]
    )
    private static let cardStartRegex = try? NSRegularExpression(
        pattern: #"<div\b[^>]*class\s*=\s*["'][^"']*video-img-box[^"']*["'][^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let attrRegex = try? NSRegularExpression(
        pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: []
    )
    private static let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [])
    private static let slugRegex = try? NSRegularExpression(
        pattern: #"/videos/([A-Za-z0-9][A-Za-z0-9._-]{0,127})(?:[/?#]|$)"#,
        options: [.caseInsensitive]
    )
    private static let titleAnchorRegex = try? NSRegularExpression(
        pattern: #"<a\b[^>]*href\s*=\s*["'][^"']*/videos/[^"']+["'][^>]*>([\s\S]*?)</a>"#,
        options: [.caseInsensitive]
    )
    private static let imgRegex = try? NSRegularExpression(pattern: #"<img\b([^>]*)>"#, options: [.caseInsensitive])
    private static let hlsPatterns: [NSRegularExpression] = [
        #"(?:var|let|const)?\s*hlsUrl\s*=\s*['"]([^'"]+\.m3u8[^'"]*)['"]"#,
        #"['"]hlsUrl['"]\s*:\s*['"]([^'"]+\.m3u8[^'"]*)['"]"#,
        #"<source[^>]+src=['"]([^'"]+\.(?:m3u8|mp4)[^'"]*)['"]"#,
        #"(https?:\/\/[^"'\s<>]+\.m3u8[^"'\s<>]*)"#,
        #"(https?:\/\/[^"'\s<>]+\.mp4[^"'\s<>]*)"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    // MARK: URL

    /// Jable 站内搜索统一用小写番号（与旧 Peach 刮削器一致；站点搜索本身大小写不敏感）。
    public static func normalizedSearchTerm(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func searchURL(for code: String) -> URL? {
        let term = normalizedSearchTerm(code)
        guard !term.isEmpty else { return nil }
        let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? term
        return URL(string: "\(origin)/search/\(encoded)/")
    }

    public static func detailURL(forSlug slug: String) -> URL? {
        let clean = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
        return URL(string: "\(origin)/videos/\(encoded)/")
    }

    // MARK: 卡片解析

    public static func parseVideoCards(_ html: String) -> [JavJableVideoCard] {
        let source = html as NSString
        let cardStarts = cardStartRegex?.matches(in: html, range: NSRange(location: 0, length: source.length)) ?? []
        var segments: [String] = []
        if !cardStarts.isEmpty {
            for (index, match) in cardStarts.enumerated() {
                let start = match.range.location
                let limit = index + 1 < cardStarts.count ? cardStarts[index + 1].range.location : source.length
                let end = min(limit, source.length, start + 12_000)
                guard end > start else { continue }
                segments.append(source.substring(with: NSRange(location: start, length: end - start)))
            }
        } else {
            // 兜底：没有 video-img-box 容器时，按页面里的 /videos/ 链接逐段解析。
            let anchorMatches = anchorRegex?.matches(in: html, range: NSRange(location: 0, length: source.length)) ?? []
            for match in anchorMatches {
                let start = match.range.location
                let end = min(source.length, match.range.location + match.range.length + 600)
                segments.append(source.substring(with: NSRange(location: start, length: max(0, end - start))))
            }
        }

        var cards: [JavJableVideoCard] = []
        var seen = Set<String>()
        for segment in segments {
            guard let card = parseCard(segment: segment), seen.insert(card.slug.lowercased()).inserted else { continue }
            cards.append(card)
        }
        return cards
    }

    private static func parseCard(segment: String) -> JavJableVideoCard? {
        let ns = segment as NSString
        guard let slugMatch = slugRegex?.firstMatch(in: segment, range: NSRange(location: 0, length: ns.length)),
              slugMatch.numberOfRanges > 1 else { return nil }
        let slug = ns.substring(with: slugMatch.range(at: 1)).lowercased()
        guard let detailURL = detailURL(forSlug: slug) else { return nil }

        var titles: [String] = []
        if let titleMatches = titleAnchorRegex?.matches(in: segment, range: NSRange(location: 0, length: ns.length)) {
            for match in titleMatches where match.numberOfRanges > 1 {
                let text = cleanText(ns.substring(with: match.range(at: 1)))
                if !text.isEmpty { titles.append(text) }
            }
        }
        if let anchorMatches = anchorRegex?.matches(in: segment, range: NSRange(location: 0, length: ns.length)) {
            for match in anchorMatches where match.numberOfRanges > 2 {
                let attrs = attributes(of: ns.substring(with: match.range(at: 1)))
                if let title = attrs["title"], !title.isEmpty { titles.append(cleanText(title)) }
                let text = cleanText(ns.substring(with: match.range(at: 2)))
                if !text.isEmpty && text.lowercased() != "play" { titles.append(text) }
            }
        }
        var title = ""
        // 优先带番号的标题，其次最长的标题文本。
        if let coded = titles.first(where: { !(extractCode(fromTitle: $0) ?? "").isEmpty }) {
            title = coded
        } else if let longest = titles.max(by: { $0.count < $1.count }) {
            title = longest
        }
        var cover = ""
        if let imgMatches = imgRegex?.matches(in: segment, range: NSRange(location: 0, length: ns.length)) {
            for match in imgMatches where match.numberOfRanges > 1 {
                let attrs = attributes(of: ns.substring(with: match.range(at: 1)))
                for key in ["data-src", "data-original", "data-lazy-src", "data-webp", "src"] {
                    guard let raw = attrs[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
                    let lower = raw.lowercased()
                    if lower.hasPrefix("data:") || lower.hasPrefix("blob:") || lower.contains("blank.gif") || lower.contains("placeholder") || lower.contains("loading.") { continue }
                    if let resolved = URL(string: decodeEntities(raw), relativeTo: baseURL)?.absoluteURL,
                       let scheme = resolved.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                        cover = resolved.absoluteString
                        break
                    }
                }
                if !cover.isEmpty { break }
            }
        }
        if title.isEmpty {
            title = extractCode(fromTitle: slug) ?? slug.uppercased()
        }
        let code = extractCode(fromTitle: title) ?? extractCode(fromTitle: slug) ?? ""
        return JavJableVideoCard(
            slug: slug,
            title: title,
            code: code,
            detailURL: detailURL,
            coverURLString: cover
        )
    }

    /// 按番号匹配搜索结果：标题或 slug 必须包含规范化番号，找不到返回 nil，避免把推荐位误当正片。
    public static func matchSearchResult(_ html: String, code: String) -> JavJableVideoCard? {
        let key = codeKey(code)
        guard !key.isEmpty else { return nil }
        let cards = parseVideoCards(html)
        if let exact = cards.first(where: { codeKey($0.title) == key || codeKey($0.slug) == key }) {
            return exact
        }
        return cards.first(where: {
            let titleKey = codeKey($0.title)
            let slugKey = codeKey($0.slug)
            return titleKey.contains(key) || slugKey.contains(key)
        })
    }

    // MARK: 详情页 HLS 提取

    /// 与 Jable 1.1.2 源脚本 extractHlsUrl 保持一致：依次匹配 hlsUrl 赋值、JSON 字段、
    /// `<source src>`、裸 m3u8 / mp4，并把转义的 `\/` 还原成 `/`。
    public static func extractHLSURL(from html: String) -> String? {
        let normalized = html
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u002F", with: "/", options: .caseInsensitive)
        let ns = normalized as NSString
        for regex in hlsPatterns {
            guard let match = regex.firstMatch(in: normalized, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges > 1 else { continue }
            let raw = ns.substring(with: match.range(at: 1))
            if let resolved = resolveMediaURL(raw) {
                return resolved
            }
        }
        return nil
    }

    public static func resolveMediaURL(_ raw: String) -> String? {
        var value = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "\\/", with: "/")
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") { value = "https:" + value }
        guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL else { return nil }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url.absoluteString
    }

    // MARK: 番号 / 文本工具

    public static func extractCode(fromTitle title: String) -> String? {
        let cleaned = cleanText(title)
        guard !cleaned.isEmpty else { return nil }
        let patterns = [
            #"^\s*(FC2[-_. ]?(?:PPV)?[-_. ]?[0-9]{5,7})\b"#,
            #"^\s*([0-9]{6,7})(?![0-9])"#,
            #"^\s*([A-Za-z0-9]{2,8}[-_. ][0-9]{2,5}[A-Za-z]{0,2})(?![A-Za-z0-9])"#,
            #"^\s*([A-Za-z]{2,8}[-_. ]?[0-9]{2,7}(?:[-_][A-Za-z0-9]{1,4})?)(?![A-Za-z0-9])"#,
            #"\b([A-Za-z]{2,6}-[0-9]{2,5})\b"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = cleaned as NSString
            guard let match = regex.firstMatch(in: cleaned, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges > 1 else { continue }
            let raw = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
                .replacingOccurrences(of: " ", with: "-")
                .replacingOccurrences(of: "_", with: "-")
            if !raw.isEmpty { return raw }
        }
        return nil
    }

    public static func codeKey(_ text: String) -> String {
        text.uppercased().replacingOccurrences(of: "[^A-Z0-9]", with: "", options: .regularExpression)
    }

    private static func cleanText(_ value: String) -> String {
        let stripped: String
        if let tagRegex {
            stripped = tagRegex.stringByReplacingMatches(
                in: value,
                range: NSRange(value.startIndex..., in: value),
                withTemplate: " "
            )
        } else {
            stripped = value
        }
        return decodeEntities(stripped)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func attributes(of tag: String) -> [String: String] {
        guard let attrRegex else { return [:] }
        var result: [String: String] = [:]
        let ns = tag as NSString
        for match in attrRegex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            var value = ""
            for idx in 2...4 where match.range(at: idx).location != NSNotFound {
                let candidate = ns.substring(with: match.range(at: idx))
                if !candidate.isEmpty { value = candidate; break }
            }
            if !key.isEmpty { result[key] = decodeEntities(value) }
        }
        return result
    }

    public static func decodeEntities(_ text: String) -> String {
        var result = text
        let basic: [String: String] = [
            "&amp;": "&", "&quot;": "\"", "&#039;": "'", "&#39;": "'", "&#x27;": "'",
            "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "\\/": "/",
        ]
        for (key, value) in basic {
            result = result.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
        }
        // 还原数字实体（如 &#12304;）。
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9a-fA-F]+);"#, options: []) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length)).reversed()
            var mutable = result
            for match in matches {
                let token = ns.substring(with: match.range(at: 1))
                let scalarValue: UInt32?
                if token.lowercased().hasPrefix("x") {
                    scalarValue = UInt32(token.dropFirst(), radix: 16)
                } else {
                    scalarValue = UInt32(token, radix: 10)
                }
                guard let value = scalarValue, let scalar = UnicodeScalar(value) else { continue }
                if let range = Range(match.range, in: mutable) {
                    mutable.replaceSubrange(range, with: String(Character(scalar)))
                }
            }
            result = mutable
        }
        return result
    }
}