import Foundation

// MARK: - 链接提取与 URL 过滤（对齐 Scrapling LinkExtractor）

public struct PeachLinkExtractorConfiguration: Sendable, Equatable {
    public var allowPatterns: [String]
    public var denyPatterns: [String]
    public var allowDomains: [String]
    public var denyDomains: [String]
    public var tags: [String]
    public var attributes: [String]
    public var canonicalize: Bool
    public var keepFragment: Bool
    public var denyExtensions: Set<String>
    public var maxLinks: Int?

    public init(
        allowPatterns: [String] = [],
        denyPatterns: [String] = [],
        allowDomains: [String] = [],
        denyDomains: [String] = [],
        tags: [String] = ["a", "area"],
        attributes: [String] = ["href"],
        canonicalize: Bool = true,
        keepFragment: Bool = false,
        denyExtensions: Set<String>? = nil,
        maxLinks: Int? = nil
    ) {
        self.allowPatterns = allowPatterns
        self.denyPatterns = denyPatterns
        self.allowDomains = allowDomains.map { $0.lowercased() }
        self.denyDomains = denyDomains.map { $0.lowercased() }
        self.tags = tags.map { $0.lowercased() }
        self.attributes = attributes.map { $0.lowercased() }
        self.canonicalize = canonicalize
        self.keepFragment = keepFragment
        self.denyExtensions = denyExtensions ?? PeachLinkExtractor.ignoredExtensions
        self.maxLinks = maxLinks
    }
}

public enum PeachLinkExtractor {
    public static let ignoredExtensions: Set<String> = [
        "7z", "7zip", "bz2", "rar", "tar", "tar.gz", "xz", "zip",
        "mng", "pct", "bmp", "gif", "jpg", "jpeg", "png", "pst", "psp", "tif", "tiff", "ai", "drw", "dxf", "eps", "ps", "svg", "cdr", "ico", "webp",
        "mp3", "wma", "ogg", "wav", "ra", "aac", "mid", "au", "aiff",
        "3gp", "asf", "asx", "avi", "mov", "mp4", "mpg", "qt", "rm", "swf", "wmv", "m4a", "m4v", "flv", "webm",
        "xls", "xlsm", "xlsx", "xltm", "xltx", "potm", "potx", "ppt", "pptm", "pptx", "pps", "doc", "docb", "docm", "docx", "dotm", "dotx", "odt", "ods", "odg", "odp",
        "css", "pdf", "exe", "bin", "rss", "dmg", "iso", "apk", "jar", "sh", "rb", "js", "hta", "bat", "cpl", "msi", "msp", "py",
    ]

    private static let attributeRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "([A-Za-z_:][A-Za-z0-9_:.\\-]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))",
        options: []
    )

    public static func extract(
        from html: String,
        baseURL: URL?,
        configuration: PeachLinkExtractorConfiguration = PeachLinkExtractorConfiguration()
    ) -> [String] {
        guard !html.isEmpty, !configuration.tags.isEmpty, !configuration.attributes.isEmpty else { return [] }
        let tagPattern = "<\\s*(" + configuration.tags.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")\\b([^>]*)>"
        guard let tagRegex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = tagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var results: [String] = []
        var seen = Set<String>()
        for match in matches {
            guard match.numberOfRanges > 2 else { continue }
            let attrText = ns.substring(with: match.range(at: 2))
            let attrs = parseAttributes(attrText)
            for attribute in configuration.attributes {
                guard let raw = attrs[attribute] else { continue }
                let cleaned = sanitize(raw)
                guard !cleaned.isEmpty, let resolved = resolve(cleaned, baseURL: baseURL) else { continue }
                guard let accepted = filterAndNormalize(resolved, configuration: configuration) else { continue }
                if seen.insert(accepted).inserted {
                    results.append(accepted)
                    if let maxLinks = configuration.maxLinks, results.count >= maxLinks {
                        return results
                    }
                }
            }
        }
        return results
    }

    public static func matches(urlString: String, configuration: PeachLinkExtractorConfiguration = PeachLinkExtractorConfiguration()) -> Bool {
        let cleaned = sanitize(urlString)
        guard !cleaned.isEmpty, let url = URL(string: cleaned) else { return false }
        return filterAndNormalize(url, configuration: configuration) != nil
    }

    public static func canonicalize(_ url: URL, keepFragment: Bool = false) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let scheme = components.scheme?.lowercased()
        components.scheme = scheme
        components.host = components.host?.lowercased()
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        if !keepFragment { components.fragment = nil }
        let rawPath = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        let normalizedPath = rawPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .reduce(into: [String]()) { partial, segment in
                if segment == "." {
                    return
                } else if segment == ".." {
                    if partial.count > 1 { partial.removeLast() }
                } else {
                    partial.append(String(segment))
                }
            }
            .joined(separator: "/")
        components.percentEncodedPath = normalizedPath.isEmpty ? "/" : normalizedPath
        if let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty {
            let sorted = rawQuery.split(separator: "&", omittingEmptySubsequences: false).map(String.init).sorted()
            components.percentEncodedQuery = sorted.joined(separator: "&")
        }
        return components.url
    }

    // MARK: - URL 过滤

    private static func filterAndNormalize(_ url: URL, configuration: PeachLinkExtractorConfiguration) -> String? {
        let normalized = configuration.canonicalize ? (canonicalize(url, keepFragment: configuration.keepFragment) ?? url) : url
        guard let scheme = normalized.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = normalized.host?.lowercased(), !host.isEmpty else { return nil }
        let absolute = normalized.absoluteString
        let path = normalized.path
        if !configuration.denyExtensions.isEmpty && hasDeniedExtension(path: path, extensions: configuration.denyExtensions) {
            return nil
        }
        if !configuration.allowPatterns.isEmpty {
            guard configuration.allowPatterns.contains(where: { patternMatches($0, text: absolute) }) else { return nil }
        }
        if !configuration.denyPatterns.isEmpty {
            guard !configuration.denyPatterns.contains(where: { patternMatches($0, text: absolute) }) else { return nil }
        }
        if !configuration.allowDomains.isEmpty {
            guard configuration.allowDomains.contains(where: { domainMatches(host: host, domain: $0) }) else { return nil }
        }
        if !configuration.denyDomains.isEmpty {
            guard !configuration.denyDomains.contains(where: { domainMatches(host: host, domain: $0) }) else { return nil }
        }
        return absolute
    }

    private static func domainMatches(host: String, domain: String) -> Bool {
        let normalizedDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        guard !normalizedDomain.isEmpty else { return false }
        return host == normalizedDomain || host.hasSuffix("." + normalizedDomain)
    }

    private static func hasDeniedExtension(path: String, extensions: Set<String>) -> Bool {
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        guard last.contains(".") else { return false }
        let parts = last.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return false }
        for index in 1..<parts.count {
            let suffix = parts[index...].joined(separator: ".")
            if extensions.contains(suffix) { return true }
        }
        return false
    }

    private static func patternMatches(_ pattern: String, text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }

    // MARK: - HTML 属性解析与基础实体解码

    private static func parseAttributes(_ raw: String) -> [String: String] {
        guard let regex = attributeRegex else { return [:] }
        let ns = raw as NSString
        var result: [String: String] = [:]
        for match in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 5 else { continue }
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            var value = ""
            for group in 2...4 where match.range(at: group).location != NSNotFound {
                value = ns.substring(with: match.range(at: group))
                break
            }
            result[name] = decodeEntities(value)
        }
        return result
    }

    private static func sanitize(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\u{0C}"))
    }

    private static func decodeEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var result = raw
        let named: [(String, String)] = [
            ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
        ]
        for (entity, replacement) in named {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        guard result.contains("&#") else { return result }
        guard let regex = try? NSRegularExpression(pattern: "&#(x[0-9A-Fa-f]+|[0-9]+);", options: []) else { return result }
        let ns = result as NSString
        var output = ""
        var cursor = 0
        for match in regex.matches(in: result, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let token = ns.substring(with: match.range(at: 1)).lowercased()
            let scalarValue: UInt32?
            if token.hasPrefix("x") {
                scalarValue = UInt32(token.dropFirst(), radix: 16)
            } else {
                scalarValue = UInt32(token, radix: 10)
            }
            if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                output.append(Character(scalar))
            } else {
                output += ns.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length { output += ns.substring(from: cursor) }
        return output
    }

    private static func resolve(_ raw: String, baseURL: URL?) -> URL? {
        if let direct = URL(string: raw), direct.scheme != nil { return direct }
        guard let baseURL else { return nil }
        if let relative = URL(string: raw, relativeTo: baseURL) { return relative.absoluteURL }
        var cleaned = raw.replacingOccurrences(of: " ", with: "%20")
        cleaned = cleaned.replacingOccurrences(of: "\t", with: "")
        cleaned = cleaned.replacingOccurrences(of: "\n", with: "")
        cleaned = cleaned.replacingOccurrences(of: "\r", with: "")
        return URL(string: cleaned, relativeTo: baseURL)?.absoluteURL
    }
}