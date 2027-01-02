import Foundation

/// 片商作品页图库提取（纯 Foundation，可被 Linux 夹具直接编译）。
/// 作品页通常把封面与全部剧照放在同一个 `p-slider` / swiper 容器中；
/// 旧实现每个容器只匹配第一张 `swiper-lazy`，导致后续剧照全部丢失，
/// 并在只有一张图时派生低清 `-ps.jpg` 缩略图充数。
public enum PeachMakerArtworkExtractor {
    public static let maxSliderImages = 12

    public static func sliderImageURLs(in html: String, base: URL?) -> [String] {
        guard !html.isEmpty else { return [] }
        let region: String
        if let range = html.range(of: "p-slider") {
            region = String(html[range.lowerBound...])
        } else {
            region = html
        }
        let imgPattern = "(?i)(<img\\b[^>]*>)"
        guard let regex = try? NSRegularExpression(pattern: imgPattern) else { return [] }
        let ns = region as NSString
        let matches = regex.matches(in: region, range: NSRange(location: 0, length: ns.length))
        let tags = matches.map { ns.substring(with: $0.range(at: 1)) }

        // 优先只收 swiper-lazy 图，避免把页脚/头像等懒加载图混进剧照；
        // 页面没有 swiper-lazy 标记时再退回到任意带 data-src 的图片。
        var chosen = tags.filter { tag in
            let lower = tag.lowercased()
            return lower.contains("swiper-lazy") || lower.contains("swiper-slide")
        }
        if chosen.isEmpty {
            chosen = tags.filter { $0.lowercased().contains("data-src") }
        }

        var urls: [String] = []
        for tag in chosen {
            var raw = ""
            for name in ["data-src", "data-original", "data-lazy-src", "src"] {
                raw = attribute(name, in: tag)
                if !raw.isEmpty { break }
            }
            guard !raw.isEmpty else { continue }
            let decoded = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decoded.isEmpty, !decoded.hasPrefix("data:") else { continue }
            let resolved: String
            if let base {
                resolved = URL(string: decoded, relativeTo: base)?.absoluteURL.absoluteString ?? decoded
            } else {
                resolved = decoded
            }
            if !urls.contains(resolved) { urls.append(resolved) }
            if urls.count >= maxSliderImages { break }
        }
        return urls
    }

    private static func attribute(_ name: String, in tag: String) -> String {
        let pattern = "\\b\(name)\\s*=\\s*[\"']([^\"']*)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return "" }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 1 else { return "" }
        return ns.substring(with: match.range(at: 1))
    }

    private static func decodeEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}