import Foundation

/// 5.1 `PeachBuyGuaService.m` 的 Swift 移植：
/// - 列表卡片解析（article .post-card / /archives/<id>/ / 标题 / 封面 / 日期与时间排序）
/// - 正文定界（itemprop="articleBody" 深度配对 + 尾部标记截断）
/// - 正文走查（广告/推广子树跳过、段落文本 flush、正文图片、data-video_id 播放器登记）
/// - 点播现解析（data-config JSON → video.url）
/// - 路由到站点路径（推荐 / category / tags / 搜索 / 翻页）
public enum BuyGuaHTMLParser {

    // MARK: - 静态正则

    private static let articleRegex = try! NSRegularExpression(
        pattern: "<article[\\s\\S]*?</article>", options: []
    )
    private static let archiveRegex = try! NSRegularExpression(
        pattern: "/archives/([1-9][0-9]{0,14})", options: []
    )
    private static let titlePrimaryRegex = try! NSRegularExpression(
        pattern: "post-card-bottom-title[^>]*>([\\s\\S]*?)</", options: []
    )
    private static let titleFallbackRegex = try! NSRegularExpression(
        pattern: "<h2\\b[^>]*>([\\s\\S]*?)</h2>", options: [.caseInsensitive]
    )
    private static let scriptStyleRegex = try! NSRegularExpression(
        pattern: "<(script|style)\\b[\\s\\S]*?</\\1>", options: [.caseInsensitive]
    )
    private static let tagStripRegex = try! NSRegularExpression(
        pattern: "<[^>]+>", options: []
    )

    private static let ignoredTags: Set<String> = [
        "script", "style", "iframe", "nav", "form", "template", "noscript", "svg"
    ]
    private static let ignoredClasses: Set<String> = [
        "post-actions", "post-near", "hot-news-section", "content-tabs",
        "tags", "article-download", "article-ads-btn", "txt-apps"
    ]
    private static let paragraphTags: Set<String> = [
        "p", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "li", "figcaption"
    ]
    private static let voidTags: Set<String> = [
        "img", "br", "hr", "meta", "input", "link", "source",
        "area", "base", "col", "embed", "param", "track", "wbr"
    ]
    private static let tailMarkers: [String] = [
        "class=\"post-actions", "class=\"post-near", "class=\"hot-news-section",
        "class=\"content-tabs", "class=\"tags", "id=\"comments"
    ]

    // MARK: - 路由

    /// 5.1 1.61：URLComponents 把 `buygua://category/rdsj` 的 host 当成 `category`，
    /// 路径只剩 `/rdsj`。这里把 host 并回路径，还原真实路由形态。
    public static func routePath(route: String, query: String, page: Int) -> String {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = URLComponents(string: route)
        var schemePath = (components?.path.isEmpty == false ? components?.path : route) ?? route
        if let host = components?.host, !host.isEmpty {
            schemePath = "/\(host)\(components?.path ?? "")"
        }
        if !trimmedQuery.isEmpty {
            let encoded = trimmedQuery.addingPercentEncoding(withAllowedCharacters: queryPathAllowed) ?? trimmedQuery
            let suffix = page > 1 ? "\(page)/" : ""
            return "/search/\(encoded)/\(suffix)"
        }
        if schemePath.contains("/category/") {
            let slug = schemePath.split(separator: "/").last.map(String.init) ?? ""
            return page > 1 ? "/category/\(slug)/page/\(page)/" : "/category/\(slug)/"
        }
        if schemePath.contains("/tag") {
            return page > 1 ? "/tags/\(page)/" : "/tags.html"
        }
        return page > 1 ? "/page/\(page)/" : "/"
    }

    public static func isRecommendFeed(route: String, query: String) -> Bool {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedQuery.isEmpty else { return false }
        let components = URLComponents(string: route)
        var schemePath = (components?.path.isEmpty == false ? components?.path : route) ?? route
        if let host = components?.host, !host.isEmpty {
            schemePath = "/\(host)\(components?.path ?? "")"
        }
        return !schemePath.contains("/category/") && !schemePath.contains("/tag")
    }

    private static var queryPathAllowed: CharacterSet {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "/?#&=")
        return set
    }

    public static func hasNextPage(html: String, page: Int) -> Bool {
        let next = "/page/\(page + 1)/"
        if html.contains(next) { return true }
        // 某些分类页下一页是相对路径 `page/2/` 或 `?page=2`
        if html.contains("page/\(page + 1)/") { return true }
        if html.range(of: "class=\"[^\"]*\\bnext\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    // MARK: - 列表解析

    public static func cards(fromHTML html: String, home: String, sortByTime: Bool) -> [BuyGuaItem] {
        guard !html.isEmpty else { return [] }
        let ns = html as NSString
        let full = NSRange(location: 0, length: ns.length)
        var items: [BuyGuaItem] = []
        var seen = Set<String>()

        for match in articleRegex.matches(in: html, options: [], range: full) {
            let chunk = ns.substring(with: match.range)
            guard chunk.contains("post-card") else { continue }
            guard let identifier = capture(chunk, regex: archiveRegex, group: 1), !identifier.isEmpty else { continue }
            guard !seen.contains(identifier) else { continue }

            var title = capture(chunk, regex: titlePrimaryRegex, group: 1) ?? ""
            if title.isEmpty { title = capture(chunk, regex: titleFallbackRegex, group: 1) ?? "" }
            title = plainText(title)
            guard !title.isEmpty else { continue }

            var cover = ""
            for attr in ["x-bg-loader-url", "z-bg-loader-url", "z-image-loader-url", "data-src", "data-original"] {
                let candidate = attributeValue(chunk, attribute: attr)
                if candidate.hasPrefix("http") { cover = candidate; break }
            }
            if cover.isEmpty {
                if let imgSrc = firstCapture(chunk, pattern: "<img[^>]+src=\"(https?://[^\"]+)\""),
                   !imgSrc.isEmpty {
                    cover = imgSrc
                }
            }
            cover = resolveURL(cover, home: home)
            let rawDate = rawPublishedValue(chunk)
            let item = BuyGuaItem(
                id: identifier,
                title: title,
                coverRemote: cover,
                dateText: dateText(fromRaw: rawDate),
                publishedRaw: rawDate,
                publishedTimestamp: publishTimestamp(fromRaw: rawDate),
                detailURLString: "\(home)/archives/\(identifier)/",
                detailPath: "/archives/\(identifier)/"
            )
            seen.insert(identifier)
            items.append(item)
        }

        if sortByTime {
            items = items.enumerated().sorted { lhs, rhs in
                if lhs.element.publishedTimestamp != rhs.element.publishedTimestamp {
                    return lhs.element.publishedTimestamp > rhs.element.publishedTimestamp
                }
                return lhs.offset < rhs.offset
            }.map { $0.element }
        }
        return items
    }

    private static func rawPublishedValue(_ chunk: String) -> String {
        for pattern in [
            "itemprop=\"datePublished\"[^>]*content=\"([^\"]+)\"",
            "content=\"([^\"]+)\"[^>]*itemprop=\"datePublished\"",
            "<time[^>]*datetime=\"([^\"]+)\"",
            "datetime=\"([^\"]+)\"[^>]*itemprop=\"datePublished\""
        ] {
            if let value = firstCapture(chunk, pattern: pattern), !value.isEmpty { return value }
        }
        return ""
    }

    private static func dateText(fromRaw raw: String) -> String {
        let parts = raw.components(separatedBy: "-")
        guard parts.count >= 3 else { return "" }
        guard let year = Int(parts[0]), let month = Int(parts[1]) else { return "" }
        let dayString = String(parts[2].prefix(2))
        guard let day = Int(dayString) else { return "" }
        guard year >= 1900, (1...12).contains(month), (1...31).contains(day) else { return "" }
        return "\(year)年\(month)月\(day)日"
    }

    private static func publishTimestamp(fromRaw raw: String) -> Double {
        guard !raw.isEmpty else { return 0 }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date.timeIntervalSince1970 }
        // 兼容没有冒号的时区偏移，例如 +0000
        let isoNoColon = ISO8601DateFormatter()
        isoNoColon.formatOptions = [.withInternetDateTime]
        if let date = isoNoColon.date(from: raw.replacingOccurrences(of: "+0000", with: "+00:00")) {
            return date.timeIntervalSince1970
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if let date = formatter.date(from: String(raw.prefix(10))) { return date.timeIntervalSince1970 }
        return 0
    }

    // MARK: - 正文解析

    public static func detail(fromHTML html: String, home: String) -> BuyGuaDetailResult {
        guard !html.isEmpty else {
            return BuyGuaDetailResult(blocks: [], hasVideoBlock: false, videoID: nil, home: home, rawBodyLength: 0)
        }
        guard var scope = articleScope(html) else {
            return BuyGuaDetailResult(blocks: [], hasVideoBlock: false, videoID: nil, home: home, rawBodyLength: 0)
        }
        if let end = scope.range(of: "data-reading-content-end") {
            scope = String(scope[..<end.lowerBound])
        }
        let blocks = walkBlocks(scope, home: home)
        let videoBlock = blocks.first { $0.kind == .video }
        return BuyGuaDetailResult(
            blocks: blocks,
            hasVideoBlock: videoBlock != nil,
            videoID: videoBlock?.value,
            home: home,
            rawBodyLength: scope.utf16.count
        )
    }

    /// 按 itemprop="articleBody" 容器做同名标签深度配对；配平失败时以正文后首个容器标记截断。
    public static func articleScope(_ html: String) -> String? {
        let ns = html as NSString
        let attrRange = ns.range(of: "itemprop=\"articleBody\"")
        guard attrRange.location != NSNotFound else { return nil }
        let openRange = ns.range(of: "<", options: .backwards, range: NSRange(location: 0, length: attrRange.location))
        guard openRange.location != NSNotFound else { return nil }
        let closeRange = ns.range(of: ">", options: [], range: NSRange(location: openRange.location, length: ns.length - openRange.location))
        guard closeRange.location != NSNotFound else { return nil }
        let tagText = ns.substring(with: NSRange(location: openRange.location + 1, length: closeRange.location - openRange.location - 1))
        let name = tagName(tagText)
        guard !name.isEmpty else { return nil }
        let contentStart = closeRange.location + 1
        if tagText.hasSuffix("/") || voidTags.contains(name) { return nil }

        // 1) 同名标签深度配对
        var depth = 1
        var cursor = contentStart
        while cursor < ns.length {
            let nextOpen = ns.range(of: "<", options: [], range: NSRange(location: cursor, length: ns.length - cursor))
            if nextOpen.location == NSNotFound { break }
            let nextClose = ns.range(of: ">", options: [], range: NSRange(location: nextOpen.location, length: ns.length - nextOpen.location))
            if nextClose.location == NSNotFound { break }
            let inner = ns.substring(with: NSRange(location: nextOpen.location + 1, length: nextClose.location - nextOpen.location - 1))
            let innerName = tagName(inner)
            if innerName == name {
                if inner.hasPrefix("/") {
                    depth -= 1
                } else if !inner.hasSuffix("/") && !voidTags.contains(name) {
                    depth += 1
                }
            }
            if depth == 0 {
                return ns.substring(with: NSRange(location: contentStart, length: nextOpen.location - contentStart))
            }
            cursor = nextClose.location + 1
        }

        // 2) 配平失败：按正文后容器标记截断
        var limit = ns.length
        for marker in tailMarkers {
            let found = ns.range(of: marker, options: [], range: NSRange(location: contentStart, length: ns.length - contentStart))
            if found.location != NSNotFound && found.location < limit { limit = found.location }
        }
        return ns.substring(with: NSRange(location: contentStart, length: limit - contentStart))
    }

    private static func walkBlocks(_ scope: String, home: String) -> [BuyGuaBlock] {
        let ns = scope as NSString
        let n = ns.length
        var blocks: [BuyGuaBlock] = []
        var pending = ""
        var stack: [String] = []
        var ignored: [String] = []
        var i = 0
        var blockIndex = 0

        func inParagraph() -> Bool {
            stack.contains { paragraphTags.contains($0) }
        }
        func appendBlock(kind: BuyGuaBlockKind, value: String, alt: String = "") {
            let block = BuyGuaBlock(id: "\(blockIndex)-\(kind.rawValue)", kind: kind, value: value, alt: alt)
            blockIndex += 1
            blocks.append(block)
        }
        func flush() {
            let text = plainText(pending)
            pending = ""
            guard !text.isEmpty else { return }
            // 站点推广 / 最新地址 / 创作者招募不进正文
            if text.contains("51吃瓜最新地址") || text.contains("创作者入驻") ||
                text.contains("chigua.com@") || text.contains("平台内容创作者") { return }
            // 页脚导航 / 版权行兜底
            if text.hasPrefix("Copyright ©") || text.contains("Powered by") ||
                text.hasPrefix("备用主页") || text == "回家的路" { return }
            // 站外「点击下载视频」外链文案；播放/下载由置顶玻璃按钮承载
            if text.contains("点击下载视频") && text.count <= 16 { return }
            appendBlock(kind: .text, value: text)
        }

        while i < n {
            if ns.character(at: i) != 60 { // '<'
                let nextTag = ns.range(of: "<", options: [], range: NSRange(location: i, length: n - i))
                let end = nextTag.location == NSNotFound ? n : nextTag.location
                if ignored.isEmpty && inParagraph() {
                    pending += ns.substring(with: NSRange(location: i, length: end - i))
                }
                i = end
                continue
            }
            if i + 4 <= n && ns.substring(with: NSRange(location: i, length: 4)) == "<!--" {
                let commentEnd = ns.range(of: "-->", options: [], range: NSRange(location: i, length: n - i))
                i = commentEnd.location == NSNotFound ? n : commentEnd.location + 3
                continue
            }
            let closing = ns.range(of: ">", options: [], range: NSRange(location: i, length: n - i))
            if closing.location == NSNotFound { break }
            let raw = ns.substring(with: NSRange(location: i + 1, length: closing.location - i - 1))
            i = closing.location + 1
            let isClose = raw.hasPrefix("/")
            let body = isClose ? String(raw.dropFirst()) : raw
            let name = tagName(body)
            guard !name.isEmpty else { continue }
            let selfClosing = body.hasSuffix("/")
            let voidTag = voidTags.contains(name)

            if isClose {
                if !ignored.isEmpty {
                    if ignored.last == name { ignored.removeLast() }
                    continue
                }
                if let last = stack.last, last == name {
                    stack.removeLast()
                    if paragraphTags.contains(name) { flush() }
                } else if let idx = stack.lastIndex(of: name) {
                    stack.removeSubrange(idx...)
                }
                continue
            }
            if !ignored.isEmpty {
                if !voidTag && !selfClosing { ignored.append(name) }
                continue
            }
            let classTokens = classTokens(body)
            if ignoredTags.contains(name) || !classTokens.isDisjoint(with: ignoredClasses) {
                if !voidTag && !selfClosing { ignored.append(name) }
                continue
            }
            if name == "div" && (!attributeValue(body, attribute: "data-video_id").isEmpty ||
                                 !attributeValue(body, attribute: "data-config").isEmpty) {
                flush()
                let videoID = attributeValue(body, attribute: "data-video_id")
                if !videoID.isEmpty {
                    let title = attributeValue(body, attribute: "data-video_title")
                    appendBlock(kind: .video, value: videoID, alt: title.isEmpty ? "原站视频" : title)
                }
                if !selfClosing { ignored.append(name) }
                continue
            }
            if name == "img" {
                let allowed = inParagraph() || stack.isEmpty || stack.contains("figure")
                if allowed {
                    let url = contentImageURL(body, home: home)
                    if !url.isEmpty {
                        appendBlock(kind: .image, value: url, alt: attributeValue(body, attribute: "alt"))
                    }
                }
                continue
            }
            if name == "br" && inParagraph() {
                pending += " "
                continue
            }
            if paragraphTags.contains(name) { flush() }
            if !voidTag && !selfClosing { stack.append(name) }
        }
        flush()
        return blocks
    }

    // MARK: - 点播视频地址

    public static func resolveVideo(inHTML html: String, videoID: String, home: String) -> BuyGuaResolvedVideo? {
        guard !html.isEmpty, !videoID.isEmpty else { return nil }
        guard let anchorRange = html.range(of: "data-video_id=\"\(videoID)\"") else { return nil }
        let anchorOffset = html.utf16.distance(from: html.utf16.startIndex, to: anchorRange.lowerBound)
        let ns = html as NSString
        let from = anchorOffset > 4000 ? anchorOffset - 4000 : 0
        let length = min(24000, ns.length - from)
        guard length > 0 else { return nil }
        let window = ns.substring(with: NSRange(location: from, length: length))
        var configJSON = firstCapture(window, pattern: "data-config='(\\{[\\s\\S]*?\\})'") ?? ""
        if configJSON.isEmpty {
            configJSON = firstCapture(window, pattern: "data-config=\"(\\{[\\s\\S]*?\\})\"") ?? ""
        }
        guard !configJSON.isEmpty, let data = configJSON.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let video = root["video"] as? [String: Any],
              let rawURL = video["url"] as? String else { return nil }
        let resolved = resolveURL(decodeEntities(rawURL), home: home)
        guard resolved.hasPrefix("http"), let url = URL(string: resolved) else { return nil }
        let ext = url.pathExtension.lowercased()
        let format: String
        if ext == "m3u8" || resolved.lowercased().contains(".m3u8") {
            format = "hls"
        } else if ext == "mp4" || resolved.lowercased().contains(".mp4") {
            format = "mp4"
        } else {
            format = ""
        }
        return BuyGuaResolvedVideo(url: url, videoID: videoID, format: format)
    }

    public static func videoID(inHTML html: String) -> String? {
        guard let range = html.range(of: "data-video_id=\"") else { return nil }
        let rest = html[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    // MARK: - 纯文本 / 实体 / 属性

    public static func decodeEntities(_ input: String) -> String {
        var out = input
        for _ in 0..<2 {
            out = out.replacingOccurrences(of: "&amp;", with: "&")
            out = out.replacingOccurrences(of: "&#38;", with: "&")
            out = out.replacingOccurrences(of: "&#x26;", with: "&")
            out = out.replacingOccurrences(of: "&quot;", with: "\"")
            out = out.replacingOccurrences(of: "&#34;", with: "\"")
            out = out.replacingOccurrences(of: "&#39;", with: "'")
            out = out.replacingOccurrences(of: "&apos;", with: "'")
            out = out.replacingOccurrences(of: "&ldquo;", with: "“")
            out = out.replacingOccurrences(of: "&rdquo;", with: "”")
            out = out.replacingOccurrences(of: "&lsquo;", with: "‘")
            out = out.replacingOccurrences(of: "&rsquo;", with: "’")
            out = out.replacingOccurrences(of: "&hellip;", with: "…")
            out = out.replacingOccurrences(of: "&mdash;", with: "—")
            out = out.replacingOccurrences(of: "&ndash;", with: "–")
            out = out.replacingOccurrences(of: "&nbsp;", with: " ")
            out = out.replacingOccurrences(of: "&lt;", with: "<")
            out = out.replacingOccurrences(of: "&gt;", with: ">")
            out = decodeNumericEntities(out)
        }
        return out
    }

    private static func decodeNumericEntities(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);", options: []) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = input
        for match in matches.reversed() {
            guard match.numberOfRanges >= 3 else { continue }
            let hexFlag = ns.substring(with: match.range(at: 1))
            let digits = ns.substring(with: match.range(at: 2))
            let value = UInt32(digits, radix: hexFlag.isEmpty ? 10 : 16) ?? 0
            guard let scalar = Unicode.Scalar(value), let swiftRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(swiftRange, with: String(Character(scalar)))
        }
        return result
    }

    public static func plainText(_ fragment: String) -> String {
        guard !fragment.isEmpty else { return "" }
        var stripped = scriptStyleRegex.stringByReplacingMatches(
            in: fragment, options: [], range: NSRange(location: 0, length: (fragment as NSString).length), withTemplate: " "
        )
        stripped = tagStripRegex.stringByReplacingMatches(
            in: stripped, options: [], range: NSRange(location: 0, length: (stripped as NSString).length), withTemplate: " "
        )
        var decoded = decodeEntities(stripped)
        decoded = decoded.replacingOccurrences(of: "\u{00A0}", with: " ")
        if let whitespace = try? NSRegularExpression(pattern: "\\s+", options: []) {
            decoded = whitespace.stringByReplacingMatches(
                in: decoded, options: [], range: NSRange(location: 0, length: (decoded as NSString).length), withTemplate: " "
            )
        }
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstCapture(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        return capture(text, regex: regex, group: 1)
    }

    private static func capture(_ text: String, regex: NSRegularExpression, group: Int) -> String? {
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > group else { return nil }
        let range = match.range(at: group)
        guard range.location != NSNotFound, range.location + range.length <= ns.length else { return nil }
        return ns.substring(with: range)
    }

    public static func attributeValue(_ tagBody: String, attribute: String) -> String {
        guard !tagBody.isEmpty, !attribute.isEmpty else { return "" }
        let pattern = "\\b\(NSRegularExpression.escapedPattern(for: attribute))\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return "" }
        let ns = tagBody as NSString
        guard let match = regex.firstMatch(in: tagBody, options: [], range: NSRange(location: 0, length: ns.length)) else { return "" }
        if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
            return ns.substring(with: match.range(at: 1))
        }
        if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
            return ns.substring(with: match.range(at: 2))
        }
        return ""
    }

    private static func classTokens(_ tagBody: String) -> Set<String> {
        let value = attributeValue(tagBody, attribute: "class")
        guard !value.isEmpty else { return [] }
        return Set(value.components(separatedBy: .whitespaces).filter { !$0.isEmpty })
    }

    public static func resolveURL(_ urlString: String, home: String) -> String {
        guard !urlString.isEmpty else { return "" }
        let decoded = decodeEntities(urlString).trimmingCharacters(in: .whitespacesAndNewlines)
        if decoded.hasPrefix("//") { return "https:" + decoded }
        if decoded.hasPrefix("/") { return home + decoded }
        if decoded.hasPrefix("http://") || decoded.hasPrefix("https://") { return decoded }
        return "\(home)/\(decoded)"
    }

    private static func contentImageURL(_ tagBody: String, home: String) -> String {
        for attr in ["x-bg-loader-url", "z-bg-loader-url", "z-image-loader-url", "data-src", "data-original", "src"] {
            let candidate = resolveURL(attributeValue(tagBody, attribute: attr), home: home)
            if !candidate.hasPrefix("http") { continue }
            if candidate.contains("/usr/themes/") || candidate.contains("/usr/plugins/") { continue }
            return candidate
        }
        return ""
    }

    private static func tagName(_ tagText: String) -> String {
        guard !tagText.isEmpty else { return "" }
        var name = ""
        for ch in tagText {
            if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "/" { break }
            name.append(ch)
        }
        return name.lowercased()
    }
}