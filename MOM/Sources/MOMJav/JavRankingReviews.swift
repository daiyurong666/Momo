import Foundation

/// JavRanking 详情页源站评论提取器（Foundation-only，便于宿主机回归测试）。
/// 优先读取 `<script id="static-reviews-json">` 的全量评论 JSON（字段 reviewId / author / rating / likeCount / content / date）；
/// 页面缺少脚本时回退解析已渲染的 `<li class="review-item">` 前 30 条。不会读取磁力资源区之外的链接。
public enum JavRankingReviewsParser {
    public static let maxCount = 300

    public static func parse(_ html: String) -> [JavReview] {
        guard !html.isEmpty else { return [] }
        if let body = scriptBody(in: html) {
            if let data = body.data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                var output: [JavReview] = []
                var seen = Set<String>()
                for raw in array {
                    guard let review = normalize(raw) else { continue }
                    guard seen.insert(review.id).inserted else { continue }
                    output.append(review)
                    if output.count >= maxCount { break }
                }
                return output
            }
        }
        return parseHTMLFallback(html)
    }

    private static func scriptBody(in html: String) -> String? {
        let idPatterns = ["id=\"static-reviews-json\"", "id='static-reviews-json'"]
        var idRange: Range<String.Index>?
        for pattern in idPatterns {
            if let found = html.range(of: pattern, options: [.caseInsensitive]) {
                idRange = found
                break
            }
        }
        guard let marker = idRange else { return nil }
        let afterId = html[marker.upperBound...]
        guard let openEnd = afterId.firstIndex(of: ">") else { return nil }
        let bodyStart = afterId.index(after: openEnd)
        guard let closeRange = html[bodyStart...].range(of: "</script>", options: [.caseInsensitive]) else { return nil }
        return String(html[bodyStart..<closeRange.lowerBound])
    }

    private static func normalize(_ raw: [String: Any]) -> JavReview? {
        let content = cleanText(stringValue(raw["content"]) ?? "")
        guard !content.isEmpty else { return nil }
        let author = cleanText(stringValue(raw["author"]) ?? "")
        let date = cleanText(stringValue(raw["date"]) ?? "")
        let rawID = (stringValue(raw["reviewId"]) ?? stringValue(raw["id"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = rawID.isEmpty ? "\(author)-\(date)-\(String(content.prefix(24)))" : rawID
        let ratingValue = doubleValue(raw["rating"])
        let rating = ratingValue.map { ($0 > 0 ? ($0 * 10).rounded() / 10 : nil) } ?? nil
        let likesValue = doubleValue(raw["likeCount"]) ?? doubleValue(raw["likes"]) ?? 0
        let likes = max(0, Int(likesValue.rounded()))
        return JavReview(
            id: id,
            author: author.isEmpty ? "匿名用户" : author,
            rating: rating,
            likes: likes,
            content: String(content.prefix(4000)),
            date: date
        )
    }

    private static func parseHTMLFallback(_ html: String) -> [JavReview] {
        let itemPattern = "<li\\b[^>]*class=[\"'][^\"']*\\breview-item\\b[^\"']*[\"'][^>]*>([\\s\\S]*?)</li>"
        guard let itemRegex = try? NSRegularExpression(pattern: itemPattern, options: [.caseInsensitive]) else { return [] }
        let nsHTML = html as NSString
        let matches = itemRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var output: [JavReview] = []
        var seen = Set<String>()
        for match in matches {
            guard match.numberOfRanges > 1 else { continue }
            let item = nsHTML.substring(with: match.range(at: 1))
            guard let content = firstCapture(in: item, pattern: "<p\\b[^>]*class=[\"'][^\"']*\\breview-item__content\\b[^\"']*[\"'][^>]*>([\\s\\S]*?)</p>") else { continue }
            let cleanedContent = cleanText(content)
            guard !cleanedContent.isEmpty else { continue }
            let author = cleanText(firstCapture(in: item, pattern: "class=[\"'][^\"']*\\breview-author\\b[^\"']*[\"'][^>]*>([\\s\\S]*?)</span>") ?? "")
            let date = cleanText(firstCapture(in: item, pattern: "<time\\b[^>]*datetime=[\"']([^\"']+)[\"']") ?? "")
            let ratingText = cleanText(firstCapture(in: item, pattern: "class=[\"'][^\"']*\\breview-rating\\b[^\"']*[\"'][^>]*>([\\s\\S]*?)</span>") ?? "")
            let likesText = cleanText(firstCapture(in: item, pattern: "class=[\"'][^\"']*\\bvote-count\\b[^\"']*[\"'][^>]*>([\\s\\S]*?)</span>") ?? "")
            let id = "\(author)-\(date)-\(String(cleanedContent.prefix(24)))"
            guard seen.insert(id).inserted else { continue }
            output.append(JavReview(
                id: id,
                author: author.isEmpty ? "匿名用户" : author,
                rating: Double(ratingText),
                likes: max(0, Int(likesText) ?? 0),
                content: String(cleanedContent.prefix(4000)),
                date: date
            ))
            if output.count >= 30 { break }
        }
        return output
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)),
              match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound else { return nil }
        return nsText.substring(with: match.range(at: 1))
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func cleanText(_ raw: String) -> String {
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let decoded = withoutTags
            .replacingOccurrences(of: "&amp;", with: "&", options: [.caseInsensitive])
            .replacingOccurrences(of: "&quot;", with: "\"", options: [.caseInsensitive])
            .replacingOccurrences(of: "&#39;", with: "'", options: [.caseInsensitive])
            .replacingOccurrences(of: "&lt;", with: "<", options: [.caseInsensitive])
            .replacingOccurrences(of: "&gt;", with: ">", options: [.caseInsensitive])
            .replacingOccurrences(of: "&nbsp;", with: " ", options: [.caseInsensitive])
            .replacingOccurrences(of: "\r\n", with: "\n")
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
