import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 在线字幕候选。来源与 5.1 对齐：SubtitleCat / 迅雷字幕。
public struct MOMSubtitleCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let language: String
    public let releaseName: String
    public let downloadURL: URL
    public let sourceName: String

    public init(
        id: String,
        fileName: String,
        language: String,
        releaseName: String,
        downloadURL: URL,
        sourceName: String
    ) {
        self.id = id
        self.fileName = fileName
        self.language = language
        self.releaseName = releaseName
        self.downloadURL = downloadURL
        self.sourceName = sourceName
    }

    public var languagePriority: Int {
        let lower = (language + " " + fileName).lowercased()
        if lower.contains("zh-cn") || lower.contains("chs") || lower.contains("简体") { return 5 }
        if lower.contains("zh-tw") || lower.contains("cht") || lower.contains("繁体") { return 4 }
        if lower.contains("zh") || lower.contains("中文") { return 3 }
        if lower.contains("en") || lower.contains("英文") { return 1 }
        return 2
    }
}

/// 在线字幕搜索与下载。移植 5.1 `PeachSubtitleSearchService` 的两个免 Key 源：
/// SubtitleCat（搜索页 → 详情页 → 中文/英文直链）与迅雷字幕 JSON。
/// 不包含 ltxlib 的隐藏 WKWebView 源；该源依赖网页人机校验，不适合放进公共播放器内核。
public final class MOMSubtitleService: @unchecked Sendable {
    public static let shared = MOMSubtitleService()

    private let session: URLSession
    private let maxBytes = 4 * 1024 * 1024
    private let timeout: TimeInterval = 15

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    // MARK: - 搜索

    /// 从标题/文件名中提取番号（如 SNOS-334、START-271、200GANA-2245）。
    public static func extractCode(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let patterns = [
            #"(?i)(?<![A-Z0-9])([A-Z]{2,10})[-_ ]?(\d{2,5})(?![0-9])"#,
            #"(?i)(?<![A-Z0-9])(\d{2,4})([A-Z]{2,10})[-_ ]?(\d{2,5})(?![0-9])"#,
        ]
        for (index, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
                  let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(trimmed.startIndex..., in: trimmed)) else { continue }
            if index == 0, match.numberOfRanges >= 3,
               let a = Range(match.range(at: 1), in: trimmed),
               let b = Range(match.range(at: 2), in: trimmed) {
                return "\(trimmed[a].uppercased())-\(trimmed[b])"
            }
            if index == 1, match.numberOfRanges >= 4,
               let a = Range(match.range(at: 1), in: trimmed),
               let b = Range(match.range(at: 2), in: trimmed),
               let c = Range(match.range(at: 3), in: trimmed) {
                return "\(trimmed[a])\(trimmed[b].uppercased())-\(trimmed[c])"
            }
        }
        return nil
    }

    private static func looksLikeCode(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 20, !trimmed.contains(" ") else { return false }
        return extractCode(from: trimmed) != nil
            || trimmed.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    public func search(code: String, title: String) async -> [MOMSubtitleCandidate] {
        let rawCodeInput = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let extracted = Self.extractCode(from: rawCodeInput) ?? Self.extractCode(from: trimmedTitle)
        let normalizedInput = rawCodeInput.isEmpty ? trimmedTitle : rawCodeInput
        let lookupCode: String
        if let extracted {
            lookupCode = extracted
        } else if !rawCodeInput.isEmpty, rawCodeInput.count <= 24 {
            lookupCode = rawCodeInput
        } else {
            lookupCode = trimmedTitle
        }
        let subtitleCatQuery = rawCodeInput.count >= 3 ? rawCodeInput : trimmedTitle
        let xunleiQuery = extracted ?? (Self.looksLikeCode(normalizedInput) ? normalizedInput : subtitleCatQuery)
        guard subtitleCatQuery.count >= 3 || xunleiQuery.count >= 3 else { return [] }

        async let subtitleCat = subtitleCatCandidates(query: subtitleCatQuery, code: lookupCode)
        async let xunlei = xunleiCandidates(code: xunleiQuery)
        let merged = await (subtitleCat + xunlei)
        var seen = Set<String>()
        return merged
            .filter { seen.insert($0.downloadURL.absoluteString).inserted }
            .sorted {
                if $0.languagePriority == $1.languagePriority {
                    return $0.fileName < $1.fileName
                }
                return $0.languagePriority > $1.languagePriority
            }
    }

    // MARK: - SubtitleCat

    private struct CatLink {
        let url: URL
        let title: String
    }

    private func subtitleCatCandidates(query: String, code: String) async -> [MOMSubtitleCandidate] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://www.subtitlecat.com/index.php?search=\(encoded)"),
              let html = await fetchText(searchURL, accept: "text/html") else { return [] }

        guard let tableHTML = firstMatch(
            pattern: #"(?is)<table[^>]*class="[^"]*sub-table[^"]*"[^>]*>(.*?)</table>"#,
            in: html
        ) else { return [] }

        var links: [CatLink] = []
        var seen = Set<String>()
        for match in matches(pattern: #"(?is)<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>"#, in: tableHTML) {
            guard match.numberOfRanges >= 3,
                  let hrefRange = Range(match.range(at: 1), in: tableHTML),
                  let textRange = Range(match.range(at: 2), in: tableHTML) else { continue }
            let href = String(tableHTML[hrefRange])
            let title = cleanHTML(String(tableHTML[textRange]))
            guard let absolute = absoluteURL(href, base: URL(string: "https://www.subtitlecat.com/")!),
                  let validated = validateSubtitleCat(absolute, suffix: ".html") else { continue }
            guard code.isEmpty || !Self.looksLikeCode(code) || titleMatchesCode(title, code: code) else { continue }
            guard seen.insert(validated.absoluteString).inserted else { continue }
            links.append(CatLink(url: validated, title: title))
            if links.count >= 12 { break }
        }

        var candidates: [MOMSubtitleCandidate] = []
        for link in links {
            guard let detail = await fetchText(link.url, accept: "text/html") else { continue }
            let suffixes: [(String, String)] = [
                ("-zh-CN.srt", "简体中文"),
                ("-zh-TW.srt", "繁体中文"),
                ("-en.srt", "English"),
            ]
            var taken = Set<String>()
            for match in matches(pattern: #"(?is)<a[^>]+href="([^"]+)"[^>]*>"#, in: detail) {
                guard let hrefRange = Range(match.range(at: 1), in: detail) else { continue }
                let href = String(detail[hrefRange])
                for (suffix, language) in suffixes where !taken.contains(suffix) {
                    guard href.lowercased().hasSuffix(suffix.lowercased()),
                          let absolute = absoluteURL(href, base: link.url),
                          let validated = validateSubtitleCat(absolute, suffix: suffix) else { continue }
                    taken.insert(suffix)
                    let fileName = validated.lastPathComponent.removingPercentEncoding ?? validated.lastPathComponent
                    candidates.append(MOMSubtitleCandidate(
                        id: validated.absoluteString,
                        fileName: fileName,
                        language: language,
                        releaseName: link.title,
                        downloadURL: validated,
                        sourceName: "subtitlecat"
                    ))
                }
                if candidates.count >= 8 { break }
            }
        }
        return candidates
    }

    private func absoluteURL(_ href: String, base: URL) -> URL? {
        if let url = URL(string: href, relativeTo: base) { return url }
        guard let encoded = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: encoded, relativeTo: base)
    }

    private func validateSubtitleCat(_ url: URL, suffix: String) -> URL? {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "www.subtitlecat.com",
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let path = url.path.removingPercentEncoding ?? url.path
        guard path.hasPrefix("/subs/") else { return nil }
        let pieces = path.components(separatedBy: "/")
        guard pieces.count == 4, !pieces[2].isEmpty, pieces[2].allSatisfy({ $0.isNumber }) else { return nil }
        guard !suffix.isEmpty ? path.lowercased().hasSuffix(suffix.lowercased()) : true else { return nil }
        return url
    }

    private func titleMatchesCode(_ title: String, code: String) -> Bool {
        let normalizedCode = normalizeCode(code)
        guard !normalizedCode.isEmpty else { return false }
        if normalizeCode(title).contains(normalizedCode) { return true }
        let letter = String(code.prefix { $0.isLetter })
        let digits = String(code.filter { $0.isNumber })
        guard !letter.isEmpty, !digits.isEmpty else { return false }
        let pattern = "(?i)(?<![A-Za-z0-9])\(NSRegularExpression.escapedPattern(for: letter))[-_ ]?\(digits)(?![A-Za-z0-9])"
        return firstMatch(pattern: pattern, in: title) != nil
    }

    private func normalizeCode(_ value: String) -> String {
        value.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - 迅雷

    private func xunleiCandidates(code: String) async -> [MOMSubtitleCandidate] {
        guard code.count >= 3,
              let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api-shoulei-ssl.xunlei.com/oracle/subtitle?name=\(encoded)"),
              let data = await fetchData(url, accept: "application/json"),
              data.count <= maxBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { return [] }

        var candidates: [MOMSubtitleCandidate] = []
        var seen = Set<String>()
        for row in rows {
            guard let name = (row["name"] as? String) ?? (row["simple_name"] as? String), !name.isEmpty,
                  let rawURL = row["url"] as? String,
                  let parsed = URL(string: rawURL),
                  let validated = validateXunlei(parsed) else { continue }
            if Self.looksLikeCode(code) {
                guard titleMatchesCode(name, code: code) else { continue }
            }
            guard seen.insert(validated.absoluteString).inserted else { continue }
            let simpleName = (row["simple_name"] as? String) ?? ""
            let languages = (row["languages"] as? [String] ?? []).joined(separator: " ")
            let label = (name + " " + simpleName + " " + languages).lowercased()
            let language: String
            if label.contains("zh-tw") || label.contains("cht") || label.contains("繁体") || label.contains("繁體") {
                language = "繁体中文"
            } else if label.contains("zh") || label.contains("chs") || label.contains("简体") || label.contains("簡體") || label.contains("中文") || label.contains("简") {
                language = "简体中文"
            } else if label.contains("eng") || label.contains("英文") {
                language = "English"
            } else {
                language = "字幕"
            }
            let displayName = name.lowercased().hasSuffix(".srt") || name.lowercased().hasSuffix(".ass") || name.lowercased().hasSuffix(".vtt") ? name : "\(name).srt"
            candidates.append(MOMSubtitleCandidate(
                id: validated.absoluteString,
                fileName: displayName,
                language: language,
                releaseName: simpleName.isEmpty ? displayName : simpleName,
                downloadURL: validated,
                sourceName: "xunlei"
            ))
            if candidates.count >= 8 { break }
        }
        return candidates
    }

    private func validateXunlei(_ url: URL) -> URL? {
        let lowerPath = url.path.lowercased()
        let allowed = [".srt", ".ass", ".ssa", ".vtt"]
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "subtitle.v.geilijiasu.com",
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              allowed.contains(where: { lowerPath.hasSuffix($0) }),
              url.path.count > 4 else { return nil }
        return url
    }

    /// 内容级中文检测：迅雷源个别字幕未标注语言（languages 为空），
    /// 下载后以中日文混排字幕中的简体/汉字行确认可安全作为中文字幕挂载。
    public static func containsChineseText(_ text: String) -> Bool {
        var cjk = 0
        var hangulOrKanaOnly = 0
        var total = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            guard value > 0x20, !CharacterSet.punctuationCharacters.contains(scalar), !CharacterSet.whitespacesAndNewlines.contains(scalar) else { continue }
            total += 1
            if (0x4E00...0x9FFF).contains(value) { cjk += 1 }
            else if (0x3040...0x30FF).contains(value) || (0xAC00...0xD7AF).contains(value) { hangulOrKanaOnly += 1 }
        }
        guard cjk >= 8 else { return false }
        // 中日双语字幕：汉字数量通常不少于假名/韩文；纯日文或韩文字幕拒绝自动挂载。
        return cjk >= hangulOrKanaOnly
    }

    // MARK: - 下载

    public func download(_ candidate: MOMSubtitleCandidate) async throws -> String {
        guard let data = await fetchData(candidate.downloadURL, accept: "*/*"),
              data.count <= maxBytes,
              let text = MOMCaptionRenderer.captionText(from: data),
              MOMCaptionRenderer.fileExtension(for: text) != nil else {
            throw NSError(domain: "MOM.Subtitles", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "字幕下载失败，或返回内容不是可识别的字幕"
            ])
        }
        return text
    }

    // MARK: - HTTP

    private func fetchText(_ url: URL, accept: String) async -> String? {
        guard let data = await fetchData(url, accept: accept) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private func fetchData(_ url: URL, accept: String) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.6", forHTTPHeaderField: "Accept-Language")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= maxBytes else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - 正则

    private func matches(pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        return regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    }

    private func firstMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private func cleanHTML(_ value: String) -> String {
        let stripped = value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")
        ]
        var result = stripped
        for (needle, replacement) in entities {
            result = result.replacingOccurrences(of: needle, with: replacement, options: .caseInsensitive)
        }
        return result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}