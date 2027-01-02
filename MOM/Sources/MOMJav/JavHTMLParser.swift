import Foundation
import SwiftSoup

// MARK: - 公共解析

public enum JavHTMLParser {
    private static let anchorRegex = try? NSRegularExpression(pattern: "<a\\b[^>]*>[\\s\\S]*?</a>", options: [.caseInsensitive])
    private static let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
    private static let commentRegex = try? NSRegularExpression(pattern: "<!--[\\s\\S]*?-->", options: [])
    private static let attrRegex = try? NSRegularExpression(pattern: "([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: [])

    public static func stripComments(_ html: String) -> String {
        guard let regex = commentRegex else { return html }
        return regex.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: "")
    }

    public static func decodeEntities(_ text: String) -> String {
        var result = text
        let basic: [String: String] = [
            "&amp;": "&", "&quot;": "\"", "&#039;": "'", "&#39;": "'", "&apos;": "'",
            "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "\\/": "/", "\\u0026": "&",
        ]
        for (key, value) in basic {
            result = result.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
        }
        return result
    }

    public static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        if let text = try? SwiftSoup.parse(html).text() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        guard let regex = tagRegex else { return decodeEntities(html) }
        let stripped = regex.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: " ")
        return decodeEntities(stripped)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func attributes(of tag: String) -> [String: String] {
        guard let regex = attrRegex else { return [:] }
        var result: [String: String] = [:]
        let matches = regex.matches(in: tag, range: NSRange(tag.startIndex..., in: tag))
        for match in matches {
            let ns = tag as NSString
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

    private static func resolveURL(_ value: String, base: URL) -> URL? {
        let decoded = decodeEntities(value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !decoded.isEmpty else { return nil }
        guard let url = URL(string: decoded, relativeTo: base)?.absoluteURL else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "https" || scheme == "http" ? url : nil
    }

    private static func sameSite(_ detail: URL, base: URL) -> Bool {
        let a = detail.host?.lowercased() ?? ""
        let b = base.host?.lowercased() ?? ""
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
    }

    public static func normalizeCode(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        value = value.replacingOccurrences(of: "＿", with: "-")
        value = value.replacingOccurrences(of: "－", with: "-")
        return value
    }

    /// 从标题前缀拆出番号（支持 FC2、纯数字、字母-数字）；无命中返回空串。
    public static func extractCode(fromTitle title: String) -> (code: String, remainder: String) {
        let patterns = [
            "^\\s*(FC2[-_. ]?(?:PPV)?[-_. ]?[0-9]{5,7})\\b",
            "^\\s*([0-9]{6,7})(?![0-9])",
            "^\\s*([A-Za-z0-9]{2,8}[-_. ][0-9]{2,5}[A-Za-z]{0,2})(?![A-Za-z0-9])",
            "^\\s*([A-Za-z]{2,8}[-_. ]?[0-9]{2,7}(?:[-_][A-Za-z0-9]{1,4})?)(?![A-Za-z0-9])",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = title as NSString
            guard let match = regex.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges > 1 else { continue }
            let range = match.range(at: 1)
            guard range.location != NSNotFound else { continue }
            let code = normalizeCode(ns.substring(with: range))
            guard !code.isEmpty else { continue }
            let remainder = ns.substring(from: NSMaxRange(range))
                .trimmingCharacters(in: CharacterSet(charactersIn: " -_.:\t\n\u{3000}"))
            return (code, remainder)
        }
        return ("", title)
    }

    private static func splitCodeFromTitle(_ title: String) -> (code: String, title: String, synopsis: String) {
        let extracted = extractCode(fromTitle: title)
        if !extracted.code.isEmpty && !extracted.remainder.isEmpty {
            return (extracted.code, extracted.remainder, extracted.remainder)
        }
        return (extracted.code, title, "")
    }

    private static func backgroundImageURL(from html: String, base: URL) -> URL? {
        guard let regex = try? NSRegularExpression(pattern: "background-image\\s*:\\s*url\\(([^)]+)\\)", options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        var raw = ns.substring(with: match.range(at: 1))
        raw = raw.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
        return resolveURL(raw, base: base)
    }

    private static func textFromClass(_ html: String, className: String) -> String {
        let pattern = "<[^>]*class=[\"'][^\"']*\\b\(NSRegularExpression.escapedPattern(for: className))\\b[^\"']*[\"'][^>]*>([\\s\\S]*?)</[^>]+>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return "" }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return "" }
        return stripHTML(ns.substring(with: match.range(at: 1)))
    }

    // MARK: - JavDay 列表

    public static func parseJavDayList(_ html: String, baseURL: URL) -> [JavItem] {
        let clean = stripComments(html)
        let mainHTML = javDayMainListHTML(clean)
        let primary = parseJavDayCards(mainHTML, baseURL: baseURL, strictClass: true)
        if !primary.isEmpty { return primary }
        let relaxed = parseJavDayCards(mainHTML, baseURL: baseURL, strictClass: false)
        if !relaxed.isEmpty { return relaxed }
        return parseJavDayTagOnly(clean, baseURL: baseURL)
    }

    /// 新版 javday.app：<div id="app" class="video-wrapper ...">；
    /// 旧版镜像 www.javday.one：<div class="video-wrapper index_M">。两者都按 .videoBox 卡片解析。
    private static func javDayMainListHTML(_ html: String) -> String {
        if let block = extractDivBlock(in: html, openingPattern: "<div\\b[^>]*\\bid\\s*=\\s*[\"']app[\"'][^>]*>", requiredClass: "video-wrapper") {
            return block
        }
        if let block = extractDivBlock(in: html, openingPattern: "<div\\b[^>]*\\bclass\\s*=\\s*[\"'][^\"']*\\bvideo-wrapper\\b[^\"']*[\"'][^>]*>", requiredClass: nil) {
            return block
        }
        return html
    }

    private static func extractDivBlock(in html: String, openingPattern: String, requiredClass: String?) -> String? {
        guard let openingRegex = try? NSRegularExpression(pattern: openingPattern, options: [.caseInsensitive]),
              let opening = openingRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(opening.range, in: html) else { return nil }
        let openingTag = String(html[range])
        if let requiredClass {
            let attrs = attributes(of: openingTag)
            guard (attrs["class"] ?? "").contains(requiredClass) else { return nil }
        }
        guard let tagRegex = try? NSRegularExpression(pattern: "<div\\b[^>]*>|</div\\s*>", options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        let matches = tagRegex.matches(in: html, range: NSRange(location: opening.range.location, length: ns.length - opening.range.location))
        var depth = 0
        for tag in matches {
            let text = ns.substring(with: tag.range)
            if text.hasPrefix("</") {
                depth -= 1
            } else if !text.hasSuffix("/>") {
                depth += 1
            }
            if depth == 0 {
                let length = NSMaxRange(tag.range) - opening.range.location
                return ns.substring(with: NSRange(location: opening.range.location, length: length))
            }
            if depth < 0 { break }
        }
        return nil
    }

    private static func parseJavDayCards(_ html: String, baseURL: URL, strictClass: Bool) -> [JavItem] {
        guard let anchorRegex else { return [] }
        let ns = html as NSString
        let matches = anchorRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var items: [JavItem] = []
        var seen = Set<String>()
        for match in matches {
            if items.count >= 120 { break }
            let anchor = ns.substring(with: match.range)
            guard let end = anchor.range(of: ">"),
                  let closing = anchor.range(of: "</a>", options: [.caseInsensitive, .backwards]),
                  end.upperBound <= closing.lowerBound else { continue }
            let opening = String(anchor[..<end.upperBound])
            let inner = String(anchor[end.upperBound..<closing.lowerBound])
            let attrs = attributes(of: opening)
            let href = attrs["href"] ?? ""
            let classes = (attrs["class"] ?? "").lowercased()
            let relation = (attrs["rel"] ?? "").lowercased()
            guard !href.isEmpty, !href.hasPrefix("#"), !relation.contains("sponsored") else { continue }
            guard href.lowercased().contains("/videos/") else { continue }
            if strictClass && !classes.contains("videobox") { continue }
            guard let detailURL = resolveURL(href, base: baseURL), sameSite(detailURL, base: baseURL) else { continue }
            let key = detailURL.absoluteString
            guard seen.insert(key).inserted else { continue }

            var coverURL: URL?
            if let imgRegex = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: [.caseInsensitive]),
               let imgMatch = imgRegex.firstMatch(in: inner, range: NSRange(inner.startIndex..., in: inner)),
               let imgRange = Range(imgMatch.range, in: inner) {
                let imgAttrs = attributes(of: String(inner[imgRange]))
                let candidate = imgAttrs["data-src"] ?? imgAttrs["data-original"] ?? imgAttrs["src"] ?? ""
                coverURL = resolveURL(candidate, base: baseURL)
            }
            if coverURL == nil { coverURL = backgroundImageURL(from: inner, base: baseURL) }
            guard let poster = coverURL else { continue }

            var title = attrs["title"] ?? ""
            if title.isEmpty { title = attrs["aria-label"] ?? "" }
            if title.isEmpty {
                if let imgRegex = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: [.caseInsensitive]),
                   let imgMatch = imgRegex.firstMatch(in: inner, range: NSRange(inner.startIndex..., in: inner)),
                   let imgRange = Range(imgMatch.range, in: inner) {
                    title = attributes(of: String(inner[imgRange]))["alt"] ?? ""
                }
            }
            if title.isEmpty { title = textFromClass(inner, className: "title") }
            if title.isEmpty { title = stripHTML(inner) }
            title = decodeEntities(title.trimmingCharacters(in: .whitespacesAndNewlines))
            if title.count > 500 { title = String(title.prefix(500)) }
            guard !title.isEmpty else { continue }
            if JavStreamFilter.isAdOrPreview(url: poster, raw: poster.absoluteString) { continue }

            let extracted = splitCodeFromTitle(title)
            var code = normalizeCode(attrs["data-movie-code"] ?? "")
            if code.isEmpty { code = extracted.code }
            let displayTitle = code.isEmpty ? title : (extracted.title.isEmpty ? title : extracted.title)
            let slug = detailURL.lastPathComponent
            let item = JavItem(
                source: .javday,
                identifier: slug.isEmpty ? detailURL.absoluteString : slug,
                title: displayTitle,
                code: code,
                detailURLString: detailURL.absoluteString,
                coverURLString: poster.absoluteString,
                releaseDate: "",
                synopsis: extracted.synopsis,
                previewOnly: false,
                detailLoaded: false
            )
            items.append(item)
        }
        return items
    }

    private static func parseJavDayTagOnly(_ html: String, baseURL: URL) -> [JavItem] {
        guard let anchorRegex else { return [] }
        let ns = html as NSString
        let matches = anchorRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var items: [JavItem] = []
        var seen = Set<String>()
        for match in matches {
            if items.count >= 120 { break }
            let anchor = ns.substring(with: match.range)
            guard let end = anchor.range(of: ">"),
                  let closing = anchor.range(of: "</a>", options: [.caseInsensitive, .backwards]),
                  end.upperBound <= closing.lowerBound else { continue }
            let opening = String(anchor[..<end.upperBound])
            let inner = String(anchor[end.upperBound..<closing.lowerBound])
            let attrs = attributes(of: opening)
            let href = attrs["href"] ?? ""
            let classes = (attrs["class"] ?? "").lowercased()
            guard classes.contains("videobox"), href.lowercased().contains("/videos/") else { continue }
            guard let detailURL = resolveURL(href, base: baseURL), sameSite(detailURL, base: baseURL) else { continue }
            let key = detailURL.absoluteString
            guard seen.insert(key).inserted else { continue }
            guard let poster = backgroundImageURL(from: inner, base: baseURL) else { continue }
            if JavStreamFilter.isAdOrPreview(url: poster, raw: poster.absoluteString) { continue }
            var intro = textFromClass(inner, className: "title")
            if intro.isEmpty { intro = stripHTML(stripComments(inner)) }
            intro = decodeEntities(intro)
            if intro.count > 500 { intro = String(intro.prefix(500)) }
            guard !intro.isEmpty else { continue }
            var release = ""
            if let dateRegex = try? NSRegularExpression(pattern: "videoBox-time[\"']?\\s*>\\s*([0-9]{4}-[0-9]{1,2}-[0-9]{1,2}|[0-9]{1,2}-[0-9]{1,2})", options: [.caseInsensitive]) {
                let innerNS = inner as NSString
                if let dm = dateRegex.firstMatch(in: inner, range: NSRange(location: 0, length: innerNS.length)), dm.numberOfRanges > 1 {
                    release = normalizeLongDate(innerNS.substring(with: dm.range(at: 1)))
                }
            }
            let slug = detailURL.lastPathComponent
            items.append(JavItem(
                source: .javday,
                identifier: slug.isEmpty ? detailURL.absoluteString : slug,
                title: intro,
                code: "",
                detailURLString: detailURL.absoluteString,
                coverURLString: poster.absoluteString,
                releaseDate: release,
                synopsis: intro,
                previewOnly: false,
                detailLoaded: false
            ))
        }
        return items
    }

    private static func normalizeLongDate(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: "-").map { Int($0) ?? 0 }
        if parts.count == 3, parts[0] >= 2000, parts[1] >= 1, parts[1] <= 12, parts[2] >= 1, parts[2] <= 31 {
            return String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2])
        }
        if parts.count == 2, parts[0] >= 1, parts[0] <= 12, parts[1] >= 1, parts[1] <= 31 {
            let calendar = Calendar(identifier: .gregorian)
            let now = calendar.dateComponents([.year, .month, .day], from: Date())
            var year = now.year ?? 2026
            let month = parts[0], day = parts[1]
            if month > (now.month ?? 1) || (month == (now.month ?? 1) && day > (now.day ?? 1)) {
                year -= 1
            }
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
        return text
    }

    // MARK: - JavDay 详情

    public static func parseJavDayDetail(_ html: String, item: JavItem, baseURL: URL) -> JavItem {
        let clean = stripComments(html)
        var result = item
        let doc = try? SwiftSoup.parse(clean)
        let heading = (try? doc?.select("h1").first()?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let metaTitle = metaContent(doc, property: "og:title")
        if !heading.isEmpty {
            result.title = decodeEntities(heading)
        } else if !metaTitle.isEmpty {
            result.title = decodeEntities(metaTitle)
        }
        let poster = metaContent(doc, property: "og:image")
        if let posterURL = resolveURL(poster, base: baseURL) {
            result.coverURLString = posterURL.absoluteString
        }
        let code = textFromClass(clean, className: "jpnum")
        if !code.isEmpty { result.code = normalizeCode(code) }
        if result.code.isEmpty { result.code = extractCode(fromTitle: result.title).code }

        var actors: [String] = []
        let actorText = textFromClass(clean, className: "vod_actor")
        if !actorText.isEmpty {
            let separators = CharacterSet(charactersIn: "·、,，/")
            actors = actorText.components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count <= 40 }
        }
        if actors.isEmpty {
            for label in ["女優", "女优", "出演者", "演員", "演员"] {
                let value = detailLabelValue(clean, label: label)
                if !value.isEmpty {
                    let separators = CharacterSet(charactersIn: "·、,，/")
                    actors = value.components(separatedBy: separators)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && $0.count <= 40 }
                    if !actors.isEmpty { break }
                }
            }
        }
        result.actors = actors

        let release = detailLabelValue(clean, label: "配信時間")
        if !release.isEmpty { result.releaseDate = release }

        var synopsisCandidates: [String] = []
        let desc = metaContent(doc, property: "description")
        let ogDesc = metaContent(doc, property: "og:description")
        if !desc.isEmpty { synopsisCandidates.append(stripHTML(desc)) }
        if !ogDesc.isEmpty { synopsisCandidates.append(stripHTML(ogDesc)) }
        for label in ["劇情介紹", "剧情介绍", "簡介", "简介", "內容", "内容", "紹介", "説明"] {
            let value = detailLabelValue(clean, label: label)
            if !value.isEmpty { synopsisCandidates.append(value) }
        }
        if let preferred = preferredSynopsis(synopsisCandidates) {
            result.synopsis = preferred
        }
        result.streams = parseJavDayStreams(clean, baseURL: baseURL)
        result.previewOnly = false
        result.detailLoaded = true
        return result
    }

    /// 使用调用方已经构建的同一份 DOM；保持 property 优先、name 回退的原有字段契约。
    private static func metaContent(_ doc: Document?, property: String) -> String {
        guard let doc else { return "" }
        for attr in ["property", "name"] {
            if let node = try? doc.select("meta[\(attr)=\(property)]").first(),
               let content = try? node.attr("content"), !content.isEmpty {
                return decodeEntities(content)
            }
        }
        return ""
    }

    private static func detailLabelValue(_ html: String, label: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: label)
        let pattern = "<p\\b[^>]*class=[\"'][^\"']*\\blist-item\\b[^\"']*[\"'][^>]*>\\s*<span\\b[^>]*>\\s*\(escaped)[\\s\u{3000}:&：]*</span>\\s*<span\\b[^>]*>([\\s\\S]*?)</span>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return "" }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return "" }
        return stripHTML(ns.substring(with: match.range(at: 1)))
    }

    private static func preferredSynopsis(_ candidates: [String]) -> String? {
        let cleaned = candidates.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        if let chinese = cleaned.first(where: { $0.range(of: "\\p{Han}", options: .regularExpression) != nil }) {
            return chinese
        }
        return cleaned.first
    }

    public static func parseJavDayStreams(_ html: String, baseURL: URL) -> [JavStream] {
        var streams: [JavStream] = []
        var seen = Set<String>()

        func add(title: String, raw: String) {
            guard streams.count < 24 else { return }
            guard let url = resolveURL(raw, base: baseURL), JavStreamFilter.isDirectMedia(url) else { return }
            let rawDecoded = decodeEntities(raw)
            let lowerQuery = url.query?.lowercased() ?? ""
            if lowerQuery.contains("line=") { return }
            if JavStreamFilter.isAdOrPreview(url: url, raw: rawDecoded) { return }
            guard seen.insert(url.absoluteString).inserted else { return }
            let ext = url.pathExtension.lowercased()
            streams.append(JavStream(
                id: url.absoluteString,
                title: title.isEmpty ? (ext == "m3u8" ? "视频流" : "MP4") : title,
                urlString: url.absoluteString,
                kind: ext
            ))
        }

        // 0) 旧版镜像详情页内联播放配置：window.__JD_PLAY = { url: "...index.m3u8", poster: "..." }
        if let regex = try? NSRegularExpression(pattern: "window\\.__JD_PLAY\\s*=\\s*\\{[^}]*?\\burl\\s*:\\s*[\"']([^\"']+)[\"']", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = html as NSString
            if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 1 {
                let range = match.range(at: 1)
                if range.location != NSNotFound {
                    add(title: "JavDay 正片", raw: ns.substring(with: range))
                }
            }
        }
        if !streams.isEmpty { return streams }

        // 1) 逐集按钮（JavDay 详情页）
        if let regex = try? NSRegularExpression(pattern: "<(?:button|a|li|span)\\b[^>]*class=[\"'][^\"']*episode-btn[^\"']*[\"'][^>]*>", options: [.caseInsensitive]) {
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let attrs = attributes(of: ns.substring(with: match.range))
                let name = attrs["data-name"] ?? attrs["title"] ?? ""
                for key in ["data-url", "data-src", "data-m3u8", "href"] {
                    if let value = attrs[key], !value.isEmpty { add(title: name, raw: value) }
                }
                if streams.count >= 24 { break }
            }
        }
        if !streams.isEmpty { return streams }

        // 2) media/source/button 标签属性
        if let regex = try? NSRegularExpression(pattern: "<(?:video|source|button)\\b[^>]*>", options: [.caseInsensitive]) {
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let attrs = attributes(of: ns.substring(with: match.range))
                let name = attrs["data-name"] ?? attrs["title"] ?? ""
                for key in ["src", "data-src", "data-url", "data-preview", "data-preview-video-mobile", "data-video", "data-m3u8", "data-mp4"] {
                    guard let value = attrs[key], !value.isEmpty else { continue }
                    if key.contains("preview") { continue }
                    add(title: name, raw: value)
                }
                if streams.count >= 24 { break }
            }
        }
        if !streams.isEmpty { return streams }

        // 3) 全文正则兜底（处理 JSON 转义 / 懒加载）
        let normalized = decodeEntities(html)
        if let regex = try? NSRegularExpression(pattern: "https?://[^\\s\"'<>\\\\]+?\\.(?:m3u8|mp4)(?:\\?[^\\s\"'<>\\\\]*)?", options: [.caseInsensitive]) {
            let ns = normalized as NSString
            for match in regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
                add(title: "视频流", raw: ns.substring(with: match.range))
                if streams.count >= 24 { break }
            }
        }
        return streams
    }

    // MARK: - JavRanking 列表

    public static func parseJavRankingCards(_ html: String, baseURL: URL) -> [JavItem] {
        guard let doc = try? SwiftSoup.parse(html) else { return [] }
        var items: [JavItem] = []
        var seen = Set<String>()

        if let cards = try? doc.select("article.video-card").array() {
            for card in cards {
                if items.count >= 120 { break }
                let classes = ((try? card.classNames()) ?? []).joined(separator: " ").lowercased()
                if classes.contains("spot-b-card") || classes.contains("sponsored") { continue }
                var coverAnchor: Element?
                if let anchor = try? card.select("a[data-video-card-cover]").first() {
                    coverAnchor = anchor
                } else if let anchor = try? card.select("a[href*=\"/zh-hans/videos/\"]").first() {
                    coverAnchor = anchor
                }
                guard let anchor = coverAnchor else { continue }
                let href = (try? anchor.attr("href")) ?? ""
                guard let identifier = rankIdentifier(fromHref: href), seen.insert(identifier).inserted else { continue }
                let detailURL = URL(string: "https://javranking.cc/zh-hans/videos/\(identifier)/")
                let code = normalizeCode((try? card.select("[data-video-card-code]").first()?.text()) ?? "")
                let titleText = (try? card.select("[data-video-card-title]").first()?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                var title = titleText
                if title.isEmpty { title = ((try? anchor.attr("aria-label")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                if title.isEmpty { title = code }
                guard !title.isEmpty else { continue }
                var cover = ""
                if let img = try? card.select(".cover-art img").first() ?? card.select("img").first(),
                   let src = imageSource(img), !src.isEmpty {
                    cover = resolveURL(src, base: baseURL)?.absoluteString ?? src
                }
                if cover.isEmpty { continue }
                if JavStreamFilter.isAdOrPreview(url: URL(string: cover), raw: cover) { continue }
                var date = ((try? card.attr("data-release-date")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if date.isEmpty, let time = try? card.select("time[datetime]").first() {
                    date = ((try? time.attr("datetime")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if date.isEmpty { date = ((try? time.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                let score = ((try? card.select("[data-video-card-score-value]").first()?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var actors: [String] = []
                if let links = try? card.select("[data-video-card-actors] a[href*=\"/actors/\"]").array() {
                    for link in links where JavRankingParser.actorGender(for: link) == "female" {
                        let name = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty, !actors.contains(name) { actors.append(name) }
                    }
                }
                let fullTitle = (!code.isEmpty && !title.uppercased().contains(code)) ? "\(code) \(title)" : title
                items.append(JavItem(
                    source: .javranking,
                    identifier: identifier,
                    title: titleText.isEmpty ? fullTitle : title,
                    code: code,
                    detailURLString: detailURL?.absoluteString ?? "",
                    coverURLString: cover,
                    releaseDate: date,
                    score: score,
                    actors: actors,
                    synopsis: title,
                    previewOnly: true,
                    detailLoaded: false
                ))
            }
        }
        if !items.isEmpty { return items }

        // 改版兜底：按 /zh-hans/videos/ 锚点向上找容器。
        if let anchors = try? doc.select("a[href*=\"/zh-hans/videos/\"]").array() {
            for anchor in anchors {
                if items.count >= 120 { break }
                let href = (try? anchor.attr("href")) ?? ""
                guard let identifier = rankIdentifier(fromHref: href), seen.insert(identifier).inserted else { continue }
                var container: Element = anchor
                for _ in 0..<3 {
                    guard let parent = container.parent(), container.tagName() != "article", container.tagName() != "li" else { break }
                    if container.tagName() == "div" { break }
                    container = parent
                }
                var title = ""
                for selector in ["h3", "h2", ".title", "[data-video-card-title]"] {
                    if let text = try? container.select(selector).first()?.text(), !text.isEmpty { title = text; break }
                }
                if title.isEmpty { title = ((try? anchor.attr("aria-label")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                if title.isEmpty { title = ((try? anchor.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                var cover = ""
                if let img = try? container.select("img").first(), let src = imageSource(img) {
                    cover = resolveURL(src, base: baseURL)?.absoluteString ?? src
                }
                guard !title.isEmpty, !cover.isEmpty else { continue }
                let parsed = extractCode(fromTitle: title)
                let detailURL = URL(string: "https://javranking.cc/zh-hans/videos/\(identifier)/")
                items.append(JavItem(
                    source: .javranking,
                    identifier: identifier,
                    title: title,
                    code: parsed.code,
                    detailURLString: detailURL?.absoluteString ?? "",
                    coverURLString: cover,
                    synopsis: title,
                    previewOnly: true,
                    detailLoaded: false
                ))
            }
        }
        return items
    }

    private static func imageSource(_ img: Element) -> String? {
        for name in ["src", "data-src", "data-lazy-src", "data-original"] {
            if let value = try? img.attr(name), !value.isEmpty, !value.hasPrefix("data:") { return value }
        }
        return nil
    }

    private static func rankIdentifier(fromHref href: String) -> String? {
        let full = href.hasPrefix("http") ? href : "https://javranking.cc" + (href.hasPrefix("/") ? "" : "/") + href
        guard let range = full.range(of: "/zh-hans/videos/") else { return nil }
        let tail = full[range.upperBound...]
        let identifier = tail.split(separator: "/").first.map(String.init) ?? ""
        guard !identifier.isEmpty, identifier.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        return identifier
    }

    // MARK: - JavRanking JSON 索引（兼容 schemaVersion 3 数组与旧字典）

    public static func parseJavRankingIndex(_ data: Data) -> [JavItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let videos = root["videos"] as? [Any] else { return [] }
        let cols = root["cols"] as? [String] ?? []
        var items: [JavItem] = []
        var seen = Set<String>()
        for raw in videos.prefix(160) {
            var row: [String: Any] = [:]
            if let dict = raw as? [String: Any] {
                row = dict
            } else if let array = raw as? [Any] {
                for (index, name) in cols.enumerated() where index < array.count {
                    row[name] = array[index]
                }
                if row["id"] == nil, array.count > 0 { row["id"] = array[0] }
            }
            guard !row.isEmpty else { continue }
            let identifier: String
            if let text = stringValue(row["videoId"]), !text.isEmpty {
                identifier = text
            } else if let number = (row["id"] as? NSNumber)?.intValue {
                identifier = String(number)
            } else if let text = stringValue(row["id"]), !text.isEmpty {
                identifier = text
            } else {
                continue
            }
            guard seen.insert(identifier).inserted else { continue }
            let code = normalizeCode(stringValue(row["code"]) ?? "")
            let title = stringValue(row["title"]) ?? code
            guard !title.isEmpty else { continue }
            var cover = stringValue(row["coverUrl"]) ?? stringValue(row["cover"]) ?? stringValue(row["cover_url"]) ?? ""
            // search-index.json 里大量新片的 cover 字段是布尔标记 1（不是 URL），
            // 官网封面规则为 https://static.javranking.cc/video/cover/<id>.webp；不还原会显示空白封面。
            if cover == "1" { cover = "https://static.javranking.cc/video/cover/\(identifier).webp" }
            if cover.hasPrefix("//") { cover = "https:" + cover }
            guard !cover.isEmpty else { continue }
            let date = stringValue(row["releaseDate"]) ?? stringValue(row["date"]) ?? ""
            let score = stringValue(row["score"]) ?? ""
            let detail = "https://javranking.cc/zh-hans/videos/\(identifier)/"
            items.append(JavItem(
                source: .javranking,
                identifier: identifier,
                title: title,
                code: code,
                detailURLString: detail,
                coverURLString: cover,
                releaseDate: date,
                score: score,
                synopsis: title,
                previewOnly: true,
                detailLoaded: false
            ))
        }
        return items
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    // MARK: - JavRanking 站内搜索（search-index.json 客户端检索，对齐官网搜索逻辑）

    /// 官网 `/zh-hans/search/` 结果由浏览器读取 `search-index.json` 后渲染，直连 HTML 不含卡片。
    /// 此方法直接解析官方索引并按官网同款规则检索：番号精确 > 番号包含 > 标题 / 演员 / 片商 / 导演包含；
    /// 同级按热度分排序，按番号去重，支持分页。
    public static func searchJavRankingIndex(
        _ data: Data,
        query: String,
        page: Int = 1,
        pageSize: Int = 20
    ) -> JavPage {
        let normalizedQuery = normalizeSearchText(query)
        let safePage = max(1, page)
        guard !normalizedQuery.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let videos = root["videos"] as? [Any] else {
            return JavPage(items: [], page: safePage, hasMore: false)
        }
        let cols = root["cols"] as? [String] ?? []
        func colIndex(_ name: String) -> Int? { cols.firstIndex(of: name) }
        let idIdx = colIndex("id")
        let codeIdx = colIndex("code")
        let titleIdx = colIndex("title")
        let scoreIdx = colIndex("score")
        let coverIdx = colIndex("cover")
        let dateIdx = colIndex("date")
        let actorsIdx = colIndex("actors")
        let makerIdx = colIndex("maker")
        let directorsIdx = colIndex("directors")

        // 命中实体：演员按 slug/名字，片商与导演按 entities 数组下标（与官网一致）。
        var matchedActors = Set<String>()
        var matchedMakers = Set<Int>()
        var matchedDirectors = Set<Int>()
        if let entities = root["entities"] as? [Any] {
            for (index, raw) in entities.enumerated() {
                guard let entity = raw as? [String: Any],
                      let kind = entity["kind"] as? String else { continue }
                let name = normalizeSearchText(stringValue(entity["name"]) ?? "")
                let aliases = (entity["aliases"] as? [Any] ?? []).compactMap {
                    normalizeSearchText(stringValue($0) ?? "")
                }
                let hit = name.contains(normalizedQuery) || aliases.contains { $0.contains(normalizedQuery) }
                guard hit else { continue }
                switch kind {
                case "actor":
                    if let slug = entity["slug"] as? String, !slug.isEmpty { matchedActors.insert(slug) }
                case "maker":
                    matchedMakers.insert(index)
                case "director":
                    matchedDirectors.insert(index)
                default:
                    break
                }
            }
        }

        struct SearchHit {
            let tier: Int
            let score: Double
            let order: Int
            let item: JavItem
        }
        var hits: [SearchHit] = []
        for (order, raw) in videos.enumerated() {
            guard let row = raw as? [Any] else { continue }
            func value(_ idx: Int?) -> Any? {
                guard let idx, idx >= 0, idx < row.count else { return nil }
                return row[idx]
            }
            let identifier = stringValue(value(idIdx)) ?? ""
            guard !identifier.isEmpty else { continue }
            let code = normalizeCode(stringValue(value(codeIdx)) ?? "")
            let title = stringValue(value(titleIdx)) ?? ""
            let normalizedCode = normalizeSearchText(code)
            let normalizedTitle = normalizeSearchText(title)

            var tier = 0
            if !normalizedCode.isEmpty && normalizedCode == normalizedQuery {
                tier = 3
            } else if !normalizedCode.isEmpty && normalizedCode.contains(normalizedQuery) {
                tier = 2
            } else {
                var matched = normalizedTitle.contains(normalizedQuery)
                if !matched, let actors = value(actorsIdx) as? [Any] {
                    for actor in actors {
                        if let arr = actor as? [Any], arr.count >= 2 {
                            let slug = stringValue(arr[0]) ?? ""
                            let actorName = normalizeSearchText(stringValue(arr[1]) ?? "")
                            if matchedActors.contains(slug) || actorName.contains(normalizedQuery) {
                                matched = true
                                break
                            }
                        } else if let dict = actor as? [String: Any] {
                            let slug = stringValue(dict["slug"]) ?? ""
                            let actorName = normalizeSearchText(
                                stringValue(dict["name"]) ?? stringValue(dict["alias"]) ?? ""
                            )
                            if matchedActors.contains(slug) || actorName.contains(normalizedQuery) {
                                matched = true
                                break
                            }
                        }
                    }
                }
                if !matched, let maker = value(makerIdx) as? NSNumber,
                   matchedMakers.contains(maker.intValue) {
                    matched = true
                }
                if !matched, let directors = value(directorsIdx) as? [Any] {
                    for director in directors {
                        if let number = director as? NSNumber,
                           matchedDirectors.contains(number.intValue) {
                            matched = true
                            break
                        }
                    }
                }
                if matched { tier = 1 }
            }
            guard tier > 0 else { continue }

            let rawCoverValue = value(coverIdx)
            var cover = stringValue(rawCoverValue) ?? ""
            let trimmedCover = cover.trimmingCharacters(in: .whitespacesAndNewlines)
            // 官方索引中部分记录的 cover 是数字 1 / 字符串 "1"，表示封面位于 static CDN 的 id 路径；
            // 不能直接当作 URL（否则识图跳转后的结果卡片没有封面）。
            let isNumericFlag = (rawCoverValue as? NSNumber)?.intValue == 1
                || trimmedCover == "1"
            if isNumericFlag || trimmedCover.isEmpty || !(trimmedCover.hasPrefix("http") || trimmedCover.hasPrefix("//")) {
                cover = "https://static.javranking.cc/video/cover/\(identifier).webp"
            } else if cover.hasPrefix("//") {
                cover = "https:" + cover
            }
            let date = stringValue(value(dateIdx)) ?? ""
            let score = (value(scoreIdx) as? NSNumber)?.doubleValue ?? 0
            let scoreText = stringValue(value(scoreIdx)) ?? ""
            var actors: [String] = []
            if let rawActors = value(actorsIdx) as? [Any] {
                for actor in rawActors {
                    if let arr = actor as? [Any], arr.count >= 2 {
                        let genderFlag = arr.count > 2 ? (arr[2] as? NSNumber)?.intValue : nil
                        guard genderFlag == 1 else { continue }
                        let name = stringValue(arr[1]) ?? ""
                        if !name.isEmpty, !actors.contains(name) { actors.append(name) }
                    } else if let dict = actor as? [String: Any] {
                        let gender = (stringValue(dict["gender"]) ?? "").lowercased()
                        let genderFlag = (dict["gender"] as? NSNumber)?.intValue
                        guard gender == "female" || genderFlag == 1 else { continue }
                        let name = stringValue(dict["name"]) ?? ""
                        if !name.isEmpty, !actors.contains(name) { actors.append(name) }
                    }
                }
            }
            let detail = "https://javranking.cc/zh-hans/videos/\(identifier)/"
            let item = JavItem(
                source: .javranking,
                identifier: identifier,
                title: title.isEmpty ? code : title,
                code: code,
                detailURLString: detail,
                coverURLString: cover,
                releaseDate: date,
                score: scoreText,
                actors: actors,
                synopsis: title,
                previewOnly: true,
                detailLoaded: false
            )
            hits.append(SearchHit(tier: tier, score: score, order: order, item: item))
        }

        hits.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }

        var unique: [JavItem] = []
        var seenCodes = Set<String>()
        var seenIDs = Set<String>()
        for hit in hits {
            let codeKey = hit.item.code.uppercased()
            if !codeKey.isEmpty {
                guard seenCodes.insert(codeKey).inserted else { continue }
            }
            guard seenIDs.insert(hit.item.id).inserted else { continue }
            unique.append(hit.item)
        }

        let size = max(1, pageSize)
        let start = (safePage - 1) * size
        guard start < unique.count else {
            return JavPage(items: [], page: safePage, hasMore: false)
        }
        let end = min(unique.count, start + size)
        return JavPage(items: Array(unique[start..<end]), page: safePage, hasMore: end < unique.count)
    }

    private static func normalizeSearchText(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let joined = folded.components(separatedBy: .whitespacesAndNewlines).joined()
        return joined
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    // MARK: - JavRanking 详情

    public static func parseJavRankingDetail(_ html: String, identifier: String, baseURL: URL) -> JavItem? {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        guard let h1 = try? doc.select("h1").first() else { return nil }
        let rawTitle = ((try? h1.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTitle.isEmpty, !rawTitle.contains("影片详情"), rawTitle != "JavRanking" else { return nil }
        let title = decodeEntities(rawTitle)

        var code = ""
        if let nodes = try? doc.select("[data-code]").array() {
            for node in nodes {
                let value = normalizeCode((try? node.attr("data-code")) ?? "")
                if !value.isEmpty { code = value; break }
            }
        }
        if code.isEmpty { code = extractCode(fromTitle: title).code }

        let cover = metaContent(doc, property: "og:image")
        let desc = metaContent(doc, property: "description")
        let synopsis = (desc.isEmpty || desc.contains("权威 JAV 影片数据")) ? title : desc

        var release = ""
        if let times = try? doc.select("time[datetime]").array() {
            for time in times {
                var insideCard = false
                var cursor: Element? = time
                while let node = cursor {
                    if node.tagName() == "article", ((try? node.classNames()) ?? []).contains("video-card") {
                        insideCard = true
                        break
                    }
                    cursor = node.parent()
                }
                if insideCard { continue }
                let value = ((try? time.attr("datetime")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                release = value.isEmpty ? ((try? time.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : value
                if !release.isEmpty { break }
            }
        }

        var actors: [String] = []
        if let links = try? doc.select("a[href*=\"/actress/\"], a[href*=\"/actresses/\"], a.actor-female, .actor-female a").array() {
            for link in links {
                let name = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, name.count <= 60, !actors.contains(name) { actors.append(name) }
            }
        }
        let castLinks = (try? doc.select(".video-mobile-cast a[href*=\"/actors/\"], .video-cast a[href*=\"/actors/\"]").array()) ?? []
        let fallbackActorLinks = castLinks.isEmpty
            ? ((try? doc.select("a.entity-link[href*=\"/actors/\"]").array()) ?? [])
            : castLinks
        for link in fallbackActorLinks where JavRankingParser.actorGender(for: link) == "female" {
            let name = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name.count <= 60, !actors.contains(name) { actors.append(name) }
        }

        let magnetEntries = parseJavRankingMagnetEntries(html, document: doc)
        let stills = JavRankingStillsParser.parse(html, baseURL: baseURL)
        let reviews = JavRankingReviewsParser.parse(html)
        let detailURL = URL(string: "https://javranking.cc/zh-hans/videos/\(identifier)/") ?? baseURL
        return JavItem(
            source: .javranking,
            identifier: identifier,
            title: title,
            code: code,
            detailURLString: detailURL.absoluteString,
            coverURLString: resolveURL(cover, base: baseURL)?.absoluteString ?? cover,
            stills: stills.isEmpty ? nil : stills,
            reviews: reviews.isEmpty ? nil : reviews,
            releaseDate: release,
            actors: actors,
            synopsis: synopsis,
            magnets: magnetEntries.links,
            magnetTags: magnetEntries.tags.isEmpty ? nil : magnetEntries.tags,
            previewOnly: true,
            detailLoaded: false
        )
    }

    /// 仅提取 JavRanking 详情页「磁力资源区」（.magnet-list / #panel-magnets）里的 magnet 与 ed2k 链接，
    /// 同时保留每条链接旁的标签（如「LTX 去码」「无码」「无码破解」），供 115 云播按标签选链。
    /// 评论区、脚本模板里的链接一律不进入结果；完全去掉整页裸正则兜底，避免误抓用户评论。
    public static func parseJavRankingMagnetEntries(_ html: String) -> (links: [String], tags: [String: [String]]) {
        guard let doc = try? SwiftSoup.parse(html) else { return ([], [:]) }
        return parseJavRankingMagnetEntries(html, document: doc)
    }

    /// 详情入口复用已经解析的文档；独立公开入口仍保留原有解析与失败语义。
    private static func parseJavRankingMagnetEntries(_ html: String, document doc: Document) -> (links: [String], tags: [String: [String]]) {
        var results: [String] = []
        var tagMap: [String: [String]] = [:]
        var identities = Set<String>()
        func cleaned(_ raw: String) -> String {
            var value = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            while value.hasSuffix(",") || value.hasSuffix(";") || value.hasSuffix(".") {
                value.removeLast()
            }
            return value
        }
        func identity(_ value: String) -> String? {
            let lower = value.lowercased()
            if lower.hasPrefix("magnet:?") {
                guard let hash = firstCapture("urn:(?:btih|btmh):([A-Fa-f0-9]{40}|[A-Za-z2-7]{32}|[A-Fa-f0-9]{64})", in: value, options: [.caseInsensitive]) else { return nil }
                return "m:" + hash.lowercased()
            }
            if lower.hasPrefix("ed2k://") {
                guard let hash = firstCapture("^ed2k://\\|file\\|[^|]+\\|\\d+\\|([A-Fa-f0-9]{32})\\|/?", in: value, options: [.caseInsensitive]) else { return nil }
                return "e:" + hash.lowercased()
            }
            return nil
        }
        func add(_ raw: String, tags: [String]) {
            let value = cleaned(raw)
            guard let key = identity(value), identities.insert(key).inserted else { return }
            results.append(value)
            let cleanTags = tags.map(cleaned).filter { tag in
                guard !tag.isEmpty, !tag.contains("{label}") else { return false }
                let lower = tag.lowercased()
                if lower == "ed2k" || lower == "magnet" || lower == "pikpak" { return false }
                if tag.range(of: "^\\d+(\\.\\d+)?\\s*[GMKT]?B$", options: [.regularExpression, .caseInsensitive]) != nil { return false }
                return true
            }
            if !cleanTags.isEmpty, tagMap[value] == nil {
                tagMap[value] = Array(NSOrderedSet(array: cleanTags).compactMap { $0 as? String })
            }
        }
        func isExcluded(_ node: Element) -> Bool {
            var current: Element? = node
            while let element = current {
                let tag = element.tagName().lowercased()
                if ["script", "style", "noscript", "template", "textarea"].contains(tag) { return true }
                let idText = element.id().lowercased()
                let classText = ((try? element.className()) ?? "").lowercased()
                let marker = idText + " " + classText
                if marker.contains("review") || marker.contains("comment") || marker.contains("user-content") { return true }
                if element.hasAttr("data-review") || element.hasAttr("data-comment") { return true }
                current = element.parent()
            }
            return false
        }
        // 优先按资源区条目解析，逐条读取链接旁的标签；兼容 magnet 与 ed2k。
        let itemSelectors = [
            "#panel-magnets li.magnet-item",
            "[data-tab-panel=\"magnets\"] li.magnet-item",
            ".magnet-list li.magnet-item",
        ]
        var itemNodes: [Element] = []
        for selector in itemSelectors {
            if let nodes = try? doc.select(selector).array(), !nodes.isEmpty {
                itemNodes = nodes
                break
            }
        }
        if !itemNodes.isEmpty {
            for li in itemNodes where !isExcluded(li) {
                var raw = ""
                if let node = try? li.select("[data-copy-magnet]").first() {
                    raw = ((try? node.attr("data-copy-magnet")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if raw.isEmpty, let node = try? li.select("a.magnet-item__name").first() {
                    raw = ((try? node.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if raw.isEmpty, let node = try? li.select("a[href^=\"magnet:\"], a[href^=\"ed2k://\"]").first() {
                    raw = ((try? node.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !raw.isEmpty else { continue }
                var tags: [String] = []
                if let tagNodes = try? li.select(".magnet-tag").array() {
                    tags = tagNodes.compactMap { (try? $0.text())?.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                add(raw, tags: tags)
                if results.count >= 32 { break }
            }
            return (Array(results.prefix(32)), tagMap)
        }
        func collect(from nodes: [Element]) {
            for node in nodes {
                if isExcluded(node) { continue }
                let copyValue = ((try? node.attr("data-copy-magnet")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let href = ((try? node.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                add(copyValue.isEmpty ? href : copyValue, tags: [])
                if results.count >= 32 { return }
            }
        }
        let scopedSelectors = [
            ".magnet-list a[href^=\"magnet:\"]",
            ".magnet-list a[href^=\"ed2k://\"]",
            ".magnet-list [data-copy-magnet]",
            "#panel-magnets a[href^=\"magnet:\"]",
            "#panel-magnets a[href^=\"ed2k://\"]",
            "#panel-magnets [data-copy-magnet]",
            "[data-tab-panel=\"magnets\"] a[href^=\"magnet:\"]",
            "[data-tab-panel=\"magnets\"] a[href^=\"ed2k://\"]",
            "[data-tab-panel=\"magnets\"] [data-copy-magnet]",
        ]
        var collectedScoped = false
        for selector in scopedSelectors {
            guard let nodes = try? doc.select(selector).array(), !nodes.isEmpty else { continue }
            collectedScoped = true
            collect(from: nodes)
            if results.count >= 32 { break }
        }
        if !collectedScoped {
            // 页面结构变化时只在非评论/非脚本区域兜底寻找链接；脚本/评论内容由 isExcluded 排除。
            let fallbackSelectors = ["[data-copy-magnet]", "a[href^=\"magnet:\"]", "a[href^=\"ed2k://\"]"]
            for selector in fallbackSelectors {
                guard let nodes = try? doc.select(selector).array(), !nodes.isEmpty else { continue }
                collect(from: nodes)
                if results.count >= 32 { break }
            }
        }
        return (Array(results.prefix(32)), tagMap)
    }

    public static func parseJavRankingMagnets(_ html: String) -> [String] {
        parseJavRankingMagnetEntries(html).links
    }

    private static func firstCapture(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 1 else { return nil }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    // MARK: - JavRanking 动态榜单目录

    public static func parseRankingCategories(_ html: String) -> [JavCategory] {
        guard let doc = try? SwiftSoup.parse(html),
              let anchors = try? doc.select("a[href]").array() else { return [] }
        var result: [JavCategory] = []
        var seen = Set<String>()
        for anchor in anchors {
            guard let href = try? anchor.attr("href") else { continue }
            guard href.range(of: "^/zh-hans/rankings/[a-z0-9-]+/?$", options: .regularExpression) != nil else { continue }
            let cleanPath = href.hasSuffix("/") ? href : href + "/"
            let full = "https://javranking.cc" + cleanPath
            guard seen.insert(full).inserted else { continue }
            var title = ((try? anchor.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = ((try? anchor.attr("title")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            if title.isEmpty { title = cleanPath.split(separator: "/").last.map(String.init) ?? "榜单" }
            if title.count > 40 { title = String(title.prefix(40)) }
            result.append(JavCategory(source: .javranking, title: title, urlString: full))
            if result.count >= 60 { break }
        }
        return result
    }
}
