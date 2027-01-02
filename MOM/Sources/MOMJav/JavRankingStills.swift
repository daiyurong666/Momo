import Foundation

/// JavRanking 详情页剧照（samples）提取器。
/// 只读取 `#preview-gallery` 内的 `a.preview-gallery__trigger[href]` / `img[src]`，
/// 不回退整页裸链接，避免抓到广告图或脚本里的静态样例；独立于 SwiftSoup，便于宿主机回归测试。
public enum JavRankingStillsParser {
    public static let maxCount = 20

    public static func parse(_ html: String, baseURL: URL) -> [String] {
        guard !html.isEmpty else { return [] }
        var scope = html
        var scoped = false
        if let galleryRange = html.range(of: "id=\"preview-gallery\"", options: [.caseInsensitive])
            ?? html.range(of: "id='preview-gallery'", options: [.caseInsensitive]) {
            scoped = true
            let tail = String(html[galleryRange.lowerBound...])
            if let sectionEnd = tail.range(of: "</section>", options: [.caseInsensitive]) {
                scope = String(tail[..<sectionEnd.lowerBound])
            } else {
                scope = String(tail.prefix(80_000))
            }
        } else if let gridRange = html.range(of: "preview-gallery__grid", options: [.caseInsensitive]) {
            scoped = true
            scope = String(html[gridRange.lowerBound...].prefix(40_000))
        }

        let tagPattern = "<(?:a|img)\\b[^>]*>"
        let tagRegex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive])
        let nsScope = scope as NSString
        let matches = tagRegex?.matches(in: scope, range: NSRange(location: 0, length: nsScope.length)) ?? []

        var anchors: [String] = []
        var images: [String] = []
        for match in matches {
            let tag = nsScope.substring(with: match.range)
            let className = attribute("class", in: tag) ?? ""
            let isTrigger = className.range(of: "preview-gallery__trigger", options: [.caseInsensitive]) != nil
            guard isTrigger || scoped else { continue }
            let lower = tag.lowercased()
            if isTrigger || lower.hasPrefix("<a") {
                if let href = attribute("href", in: tag), !href.isEmpty { anchors.append(href) }
                if let psrc = attribute("data-pswp-src", in: tag), !psrc.isEmpty { anchors.append(psrc) }
            }
            if isTrigger || lower.hasPrefix("<img") || scoped {
                if let src = attribute("src", in: tag), !src.isEmpty { images.append(src) }
                if let dataSrc = attribute("data-src", in: tag), !dataSrc.isEmpty { images.append(dataSrc) }
            }
        }

        var results: [String] = []
        var seen = Set<String>()
        func appendResolved(_ raw: String) {
            guard results.count < maxCount else { return }
            let cleaned = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, !cleaned.lowercased().hasPrefix("data:") else { return }
            guard let absolute = URL(string: cleaned, relativeTo: baseURL)?.absoluteURL else { return }
            guard let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
            let ext = absolute.pathExtension.lowercased()
            let allowed = ["jpg", "jpeg", "png", "webp", "gif", "avif"]
            guard allowed.contains(ext) || absolute.path.lowercased().contains("/samples/") else { return }
            let urlString = absolute.absoluteString
            guard seen.insert(urlString).inserted else { return }
            results.append(urlString)
        }
        for value in anchors { appendResolved(value) }
        if results.isEmpty {
            for value in images { appendResolved(value) }
        }
        return results
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?:^|\\s)\(NSRegularExpression.escapedPattern(for: name))\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsTag = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: nsTag.length)) else { return nil }
        for index in 1...3 where match.range(at: index).location != NSNotFound {
            return decodeEntities(nsTag.substring(with: match.range(at: index)))
        }
        return nil
    }

    private static func decodeEntities(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&amp;", with: "&", options: [.caseInsensitive])
            .replacingOccurrences(of: "&quot;", with: "\"", options: [.caseInsensitive])
            .replacingOccurrences(of: "&#39;", with: "'", options: [.caseInsensitive])
            .replacingOccurrences(of: "&#x2F;", with: "/", options: [.caseInsensitive])
            .replacingOccurrences(of: "&#x2f;", with: "/", options: [.caseInsensitive])
            .replacingOccurrences(of: "&lt;", with: "<", options: [.caseInsensitive])
            .replacingOccurrences(of: "&gt;", with: ">", options: [.caseInsensitive])
    }
}
