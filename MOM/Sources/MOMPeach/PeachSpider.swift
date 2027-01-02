import Foundation
import SwiftSoup

// MARK: - Spider 调度框架（对齐 Scrapling Spider API：并发 / 深度 / 去重 / 重试 / 隐身回退 / 流式 / 断点 / 导出 / 模板）

public struct PeachSpiderRequest: Codable, Equatable, Sendable {
    public let urlString: String
    public let method: String
    public let headers: [String: String]
    public let body: Data?
    public let depth: Int
    public let priority: Int
    public let sessionID: String

    public init(
        urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        depth: Int = 0,
        priority: Int = 0,
        sessionID: String = "default"
    ) {
        self.urlString = urlString
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.depth = depth
        self.priority = priority
        self.sessionID = sessionID
    }
}

public struct PeachSpiderResponse: Sendable {
    public let request: PeachSpiderRequest
    public let finalURL: URL?
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data
    public let text: String
    public let usedBrowserFallback: Bool
    public let fromCache: Bool
    public let retryCount: Int

    public init(
        request: PeachSpiderRequest,
        finalURL: URL?,
        statusCode: Int,
        headers: [String: String],
        data: Data,
        text: String,
        usedBrowserFallback: Bool = false,
        fromCache: Bool = false,
        retryCount: Int = 0
    ) {
        self.request = request
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
        self.text = text
        self.usedBrowserFallback = usedBrowserFallback
        self.fromCache = fromCache
        self.retryCount = retryCount
    }
}

public struct PeachSpiderExtractedItem: Codable, Equatable, Sendable {
    public let url: String
    public let title: String?
    public let fields: [String: String]

    public init(url: String, title: String? = nil, fields: [String: String] = [:]) {
        self.url = url
        self.title = title
        self.fields = fields
    }
}

public struct PeachSpiderParseOutput: Sendable {
    public var items: [PeachSpiderExtractedItem]
    public var links: [String]

    public init(items: [PeachSpiderExtractedItem] = [], links: [String] = []) {
        self.items = items
        self.links = links
    }
}

public typealias PeachSpiderParseHandler = @Sendable (PeachSpiderResponse) async throws -> PeachSpiderParseOutput

public protocol PeachSpiderFetcher: Sendable {
    func fetch(request: PeachSpiderRequest) async throws -> PeachSpiderResponse
    func fetchStealth(request: PeachSpiderRequest) async throws -> PeachSpiderResponse
}

public extension PeachSpiderFetcher {
    func fetchStealth(request: PeachSpiderRequest) async throws -> PeachSpiderResponse {
        throw PeachSpiderError.stealthUnavailable
    }
}

public enum PeachSpiderError: LocalizedError, Equatable, Sendable {
    case stealthUnavailable
    case cancelled
    case invalidStartURL(String)

    public var errorDescription: String? {
        switch self {
        case .stealthUnavailable: return "未配置隐身浏览器会话"
        case .cancelled: return "Spider 已取消"
        case .invalidStartURL(let url): return "无效起始地址：\(url)"
        }
    }
}

public struct PeachSpiderConfiguration: Codable, Equatable, Sendable {
    public var concurrency: Int
    public var maxDepth: Int
    public var maxPages: Int
    public var maxRetries: Int
    public var maxItems: Int
    public var allowedDomains: [String]
    public var deniedDomains: [String]
    public var respectRobotsTxt: Bool
    public var blockedStatusCodes: [Int]
    public var blockedBodyMarkers: [String]
    public var stealthFallback: Bool
    public var autoThrottle: Bool
    public var crawlDelay: TimeInterval
    public var leaseDuration: TimeInterval
    public var exportDirectory: URL?

    public init(
        concurrency: Int = 8,
        maxDepth: Int = 2,
        maxPages: Int = 500,
        maxRetries: Int = 2,
        maxItems: Int = 10000,
        allowedDomains: [String] = [],
        deniedDomains: [String] = [],
        respectRobotsTxt: Bool = true,
        blockedStatusCodes: [Int] = [403, 429, 503],
        blockedBodyMarkers: [String] = ["Just a moment...", "Attention Required!", "cf-chl", "challenge-platform", "Enable JavaScript and cookies to continue"],
        stealthFallback: Bool = false,
        autoThrottle: Bool = false,
        crawlDelay: TimeInterval = 0,
        leaseDuration: TimeInterval = 120,
        exportDirectory: URL? = nil
    ) {
        self.concurrency = max(1, concurrency)
        self.maxDepth = max(0, maxDepth)
        self.maxPages = max(1, maxPages)
        self.maxRetries = max(0, maxRetries)
        self.maxItems = max(1, maxItems)
        self.allowedDomains = allowedDomains.map { $0.lowercased() }
        self.deniedDomains = deniedDomains.map { $0.lowercased() }
        self.respectRobotsTxt = respectRobotsTxt
        self.blockedStatusCodes = blockedStatusCodes
        self.blockedBodyMarkers = blockedBodyMarkers
        self.stealthFallback = stealthFallback
        self.autoThrottle = autoThrottle
        self.crawlDelay = max(0, crawlDelay)
        self.leaseDuration = max(1, leaseDuration)
        self.exportDirectory = exportDirectory
    }
}

public struct PeachSpiderDefinition: Sendable {
    public let name: String
    public let startURLs: [String]
    public let configuration: PeachSpiderConfiguration
    public let linkConfiguration: PeachLinkExtractorConfiguration?
    public let parse: PeachSpiderParseHandler?

    public init(
        name: String,
        startURLs: [String],
        configuration: PeachSpiderConfiguration = PeachSpiderConfiguration(),
        linkConfiguration: PeachLinkExtractorConfiguration? = nil,
        parse: PeachSpiderParseHandler? = nil
    ) {
        self.name = name
        self.startURLs = startURLs
        self.configuration = configuration
        self.linkConfiguration = linkConfiguration
        self.parse = parse
    }
}

public struct PeachSpiderStats: Codable, Equatable, Sendable {
    public let requests: Int
    public let completed: Int
    public let failed: Int
    public let blocked: Int
    public let retries: Int
    public let skipped: Int
    public let queued: Int
    public let extractedItems: Int
    public let stealthRequests: Int
    public let fromCache: Int
    public let scheduled: Int
    public let frontierPending: Int
    public let frontierInFlight: Int
    public let frontierDone: Int
    public let frontierFailed: Int
    public let elapsedMs: Int
}

public struct PeachSpiderCheckpoint: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let name: String
    public let completed: Int
    public let failed: Int
    public let extractedItems: Int
    public let frontier: PeachFrontierCheckpoint?
}

public enum PeachSpiderEvent: Sendable {
    case started(url: String, depth: Int)
    case fetched(url: String, statusCode: Int, durationMs: Int, usedStealth: Bool)
    case item(PeachSpiderExtractedItem)
    case linkQueued(url: String, depth: Int)
    case retry(url: String, attempt: Int, error: String)
    case blocked(url: String, statusCode: Int)
    case failed(url: String, error: String)
    case skipped(url: String, reason: String)
    case finished(PeachSpiderStats)
}

public enum PeachSpiderExportFormat: String, Codable, Sendable {
    case json
    case jsonl
    case csv
    case xml

    public var fileExtension: String {
        switch self {
        case .json: return "json"
        case .jsonl: return "jsonl"
        case .csv: return "csv"
        case .xml: return "xml"
        }
    }
}

// MARK: - 真实抓取 Fetcher（PeachHTTPClient + 可选隐身浏览器会话）

public final class PeachSpiderHTTPFetcher: PeachSpiderFetcher, @unchecked Sendable {
    private let client: PeachHTTPClient
    private let stealthSession: PeachStealthBrowserSession?

    public init(client: PeachHTTPClient = .shared, stealthSession: PeachStealthBrowserSession? = nil) {
        self.client = client
        self.stealthSession = stealthSession
    }

    public func fetch(request: PeachSpiderRequest) async throws -> PeachSpiderResponse {
        let response = try await client.fetch(
            urlString: request.urlString,
            method: request.method,
            headers: request.headers,
            body: request.body,
            allowBrowserFallback: true
        )
        return convert(response, request: request)
    }

    public func fetchStealth(request: PeachSpiderRequest) async throws -> PeachSpiderResponse {
        guard let stealthSession else { throw PeachSpiderError.stealthUnavailable }
        let response = try await stealthSession.fetch(
            urlString: request.urlString,
            method: request.method,
            headers: request.headers,
            body: request.body
        )
        return convert(response, request: request)
    }

    private func convert(_ response: PeachHTTPResponse, request: PeachSpiderRequest) -> PeachSpiderResponse {
        PeachSpiderResponse(
            request: request,
            finalURL: response.finalURL,
            statusCode: response.statusCode,
            headers: response.headers,
            data: response.data,
            text: response.text,
            usedBrowserFallback: response.usedBrowserFallback,
            fromCache: response.fromCache,
            retryCount: response.retryCount
        )
    }
}

// MARK: - 导出器（JSON / JSONL / CSV / XML）

public enum PeachSpiderExporter {
    public static func export(
        items: [PeachSpiderExtractedItem],
        format: PeachSpiderExportFormat,
        name: String = "spider-results",
        directory: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = name.isEmpty ? "spider-results" : name.replacingOccurrences(of: "/", with: "_")
        let url = directory.appendingPathComponent("\(safeName).\(format.fileExtension)")
        let data: Data
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(items)
        case .jsonl:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var lines: [String] = []
            for item in items {
                let encoded = try encoder.encode(item)
                lines.append(String(data: encoded, encoding: .utf8) ?? "{}")
            }
            data = Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8)
        case .csv:
            data = Data(buildCSV(items).utf8)
        case .xml:
            data = Data(buildXML(items).utf8)
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    public static func buildCSV(_ items: [PeachSpiderExtractedItem]) -> String {
        var fieldKeys = Set<String>()
        for item in items { fieldKeys.formUnion(item.fields.keys) }
        let sortedFields = fieldKeys.sorted()
        var rows: [String] = []
        rows.append((["url", "title"] + sortedFields).map(csvEscape).joined(separator: ","))
        for item in items {
            var row = [item.url, item.title ?? ""]
            for key in sortedFields { row.append(item.fields[key] ?? "") }
            rows.append(row.map(csvEscape).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private static func xmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    public static func buildXML(_ items: [PeachSpiderExtractedItem]) -> String {
        var lines: [String] = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<items>"]
        for item in items {
            lines.append("  <item>")
            lines.append("    <url>\(xmlEscape(item.url))</url>")
            if let title = item.title { lines.append("    <title>\(xmlEscape(title))</title>") }
            for key in item.fields.keys.sorted() {
                let safeKey = key.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                let tag = safeKey.isEmpty ? "field" : safeKey
                lines.append("    <field name=\"\(xmlEscape(tag))\">\(xmlEscape(item.fields[key] ?? ""))</field>")
            }
            lines.append("  </item>")
        }
        lines.append("</items>")
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Sitemap / RSS / Atom / CSV Feed 解析与 Spider 模板

public enum PeachSitemapParser {
    public struct Result: Equatable, Sendable {
        public let isIndex: Bool
        public let urls: [String]
    }

    public static func parse(xml: String, baseURL: URL?) throws -> Result {
        let document = try SwiftSoup.parse(xml, "", Parser.xmlParser())
        let locs = try document.select("loc").array().compactMap { try? $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let isIndex = !(try document.select("sitemapindex").isEmpty())
        var resolved: [String] = []
        var seen = Set<String>()
        for loc in locs {
            let absolute: String
            if let baseURL, let url = URL(string: loc, relativeTo: baseURL)?.absoluteURL { absolute = url.absoluteString } else { absolute = loc }
            if seen.insert(absolute).inserted { resolved.append(absolute) }
        }
        return Result(isIndex: isIndex, urls: resolved)
    }

    public static func discoverFromRobots(_ robotsText: String, baseURL: URL?) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for line in robotsText.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "sitemap" else { continue }
            let raw = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let absolute: String
            if let baseURL, let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL { absolute = url.absoluteString } else { absolute = raw }
            if seen.insert(absolute).inserted { result.append(absolute) }
        }
        return result
    }
}

public enum PeachFeedParser {
    public static func parse(xml: String, baseURL: URL?) throws -> [PeachSpiderExtractedItem] {
        let document = try SwiftSoup.parse(xml, "", Parser.xmlParser())
        var entries: [Element] = try document.select("item").array()
        if entries.isEmpty { entries = try document.select("entry").array() }
        var results: [PeachSpiderExtractedItem] = []
        var seen = Set<String>()
        for entry in entries {
            var link = try entry.select("link").first().map { try $0.text().trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if link.isEmpty, let href = try entry.select("link").first()?.attr("href"), !href.isEmpty { link = href }
            if link.isEmpty, let guid = try entry.select("guid").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines), guid.hasPrefix("http") { link = guid }
            if link.isEmpty { continue }
            if let baseURL, let resolved = URL(string: link, relativeTo: baseURL)?.absoluteURL { link = resolved.absoluteString }
            guard seen.insert(link).inserted else { continue }
            let title = try entry.select("title").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines)
            var fields: [String: String] = [:]
            if let description = try entry.select("description").first()?.text() ?? entry.select("summary").first()?.text() {
                let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { fields["description"] = String(trimmed.prefix(1000)) }
            }
            if let published = try entry.select("pubDate").first()?.text() ?? entry.select("published").first()?.text() ?? entry.select("updated").first()?.text() {
                let trimmed = published.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { fields["published"] = trimmed }
            }
            if let guid = try entry.select("guid").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty {
                fields["guid"] = guid
            }
            results.append(PeachSpiderExtractedItem(url: link, title: title?.isEmpty == false ? title : nil, fields: fields))
        }
        return results
    }
}

public enum PeachCSVFeedParser {
    public static func parse(text: String, baseURL: URL?, urlColumn: String = "url", titleColumn: String = "title") -> [PeachSpiderExtractedItem] {
        let rows = parseRows(text)
        guard let header = rows.first, !header.isEmpty else { return [] }
        let lowered = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard let urlIndex = lowered.firstIndex(of: urlColumn.lowercased()) else { return [] }
        let titleIndex = lowered.firstIndex(of: titleColumn.lowercased())
        var results: [PeachSpiderExtractedItem] = []
        var seen = Set<String>()
        for row in rows.dropFirst() {
            guard urlIndex < row.count else { continue }
            var link = row[urlIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !link.isEmpty else { continue }
            if let baseURL, let resolved = URL(string: link, relativeTo: baseURL)?.absoluteURL { link = resolved.absoluteString }
            guard seen.insert(link).inserted else { continue }
            var title: String?
            if let titleIndex, titleIndex < row.count {
                let value = row[titleIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { title = value }
            }
            var fields: [String: String] = [:]
            for (index, key) in lowered.enumerated() where index < row.count && index != urlIndex && index != titleIndex {
                if !key.isEmpty { fields[key] = row[index].trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            results.append(PeachSpiderExtractedItem(url: link, title: title, fields: fields))
        }
        return results
    }

    private static func parseRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if inQuotes {
                if char == "\"" {
                    if index + 1 < chars.count && chars[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(char)
                }
            } else {
                if char == "\"" {
                    inQuotes = true
                } else if char == "," {
                    row.append(field)
                    field = ""
                } else if char == "\n" {
                    row.append(field)
                    field = ""
                    if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                    row = []
                } else if char == "\r" {
                    // skip; handled by \n
                } else {
                    field.append(char)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
        }
        return rows
    }
}

public enum PeachSpiderTemplates {
    public static func crawlSpider(
        name: String,
        startURLs: [String],
        configuration: PeachSpiderConfiguration = PeachSpiderConfiguration(),
        allowPatterns: [String] = [],
        denyPatterns: [String] = [],
        allowDomains: [String] = [],
        itemSelector: String? = nil,
        titleSelector: String? = nil,
        linkSelector: String = "a[href]",
        fieldSelectors: [String: String] = [:],
        maxLinks: Int = 200
    ) -> PeachSpiderDefinition {
        var config = configuration
        if config.allowedDomains.isEmpty && !allowDomains.isEmpty { config.allowedDomains = allowDomains.map { $0.lowercased() } }
        let linkConfig = PeachLinkExtractorConfiguration(
            allowPatterns: allowPatterns,
            denyPatterns: denyPatterns,
            allowDomains: allowDomains.isEmpty ? configuration.allowedDomains : allowDomains,
            maxLinks: maxLinks
        )
        let parse: PeachSpiderParseHandler = { response in
            let document = try SwiftSoup.parse(response.text)
            let base = response.finalURL ?? URL(string: response.request.urlString)
            var items: [PeachSpiderExtractedItem] = []
            let pageURL = response.finalURL?.absoluteString ?? response.request.urlString
            if let itemSelector, !itemSelector.isEmpty {
                for element in try document.select(itemSelector).array() {
                    let href = try element.select("a[href]").first()?.absUrl("href") ?? element.absUrl("href")
                    let resolvedHref = href.isEmpty ? pageURL : href
                    let title: String?
                    if let titleSelector, !titleSelector.isEmpty {
                        title = try element.select(titleSelector).first()?.text().trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        title = try element.text().trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    var fields: [String: String] = [:]
                    for (key, selector) in fieldSelectors {
                        if let value = try element.select(selector).first()?.text().trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                            fields[key] = value
                        }
                    }
                    items.append(PeachSpiderExtractedItem(url: resolvedHref, title: (title?.isEmpty ?? true) ? nil : title, fields: fields))
                }
            } else {
                let title = try document.title().trimmingCharacters(in: .whitespacesAndNewlines)
                var fields: [String: String] = [:]
                for (key, selector) in fieldSelectors {
                    if let value = try document.select(selector).first()?.text().trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                        fields[key] = value
                    }
                }
                items.append(PeachSpiderExtractedItem(url: pageURL, title: title.isEmpty ? nil : title, fields: fields))
            }
            var links: [String] = []
            if !linkSelector.isEmpty {
                for element in try document.select(linkSelector).array() {
                    let raw = try element.attr("href").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty else { continue }
                    if let base, let resolved = URL(string: raw, relativeTo: base)?.absoluteURL { links.append(resolved.absoluteString) } else { links.append(raw) }
                }
            }
            return PeachSpiderParseOutput(items: items, links: links)
        }
        return PeachSpiderDefinition(name: name, startURLs: startURLs, configuration: config, linkConfiguration: linkConfig, parse: parse)
    }

    public static func sitemapSpider(
        name: String,
        sitemapURLs: [String],
        configuration: PeachSpiderConfiguration = PeachSpiderConfiguration(),
        fetchPages: Bool = false
    ) -> PeachSpiderDefinition {
        let parse: PeachSpiderParseHandler = { response in
            let base = response.finalURL ?? URL(string: response.request.urlString)
            let parsed = try PeachSitemapParser.parse(xml: response.text, baseURL: base)
            if parsed.isIndex || parsed.urls.allSatisfy({ $0.contains(".xml") || $0.contains("sitemap") }) {
                return PeachSpiderParseOutput(items: [], links: parsed.urls)
            }
            let items = parsed.urls.map { PeachSpiderExtractedItem(url: $0, title: nil, fields: ["source": "sitemap"]) }
            return PeachSpiderParseOutput(items: fetchPages ? [] : items, links: fetchPages ? parsed.urls : [])
        }
        return PeachSpiderDefinition(name: name, startURLs: sitemapURLs, configuration: configuration, linkConfiguration: nil, parse: parse)
    }

    public static func feedSpider(
        name: String,
        feedURLs: [String],
        configuration: PeachSpiderConfiguration = PeachSpiderConfiguration(),
        followItemLinks: Bool = false
    ) -> PeachSpiderDefinition {
        let parse: PeachSpiderParseHandler = { response in
            let base = response.finalURL ?? URL(string: response.request.urlString)
            let items = try PeachFeedParser.parse(xml: response.text, baseURL: base)
            return PeachSpiderParseOutput(items: followItemLinks ? [] : items, links: followItemLinks ? items.map(\.url) : [])
        }
        return PeachSpiderDefinition(name: name, startURLs: feedURLs, configuration: configuration, linkConfiguration: nil, parse: parse)
    }

    public static func csvFeedSpider(
        name: String,
        feedURLs: [String],
        configuration: PeachSpiderConfiguration = PeachSpiderConfiguration(),
        urlColumn: String = "url",
        titleColumn: String = "title",
        followItemLinks: Bool = false
    ) -> PeachSpiderDefinition {
        let parse: PeachSpiderParseHandler = { response in
            let base = response.finalURL ?? URL(string: response.request.urlString)
            let items = PeachCSVFeedParser.parse(text: response.text, baseURL: base, urlColumn: urlColumn, titleColumn: titleColumn)
            return PeachSpiderParseOutput(items: followItemLinks ? [] : items, links: followItemLinks ? items.map(\.url) : [])
        }
        return PeachSpiderDefinition(name: name, startURLs: feedURLs, configuration: configuration, linkConfiguration: nil, parse: parse)
    }
}

// MARK: - Spider 引擎（并发工作池 / 过滤 / 深度 / 自动重试 / 隐身回退 / 持久化 / 断点 / 流式）

public actor PeachSpiderEngine {
    private struct Job: Sendable {
        let url: String
        let method: String
        let headers: [String: String]
        let body: Data?
        let depth: Int
        let priority: Int
        let sessionID: String
        let frontierID: String?
        let maxRetries: Int
        var retries: Int
        var availableAt: TimeInterval
    }

    public nonisolated let definition: PeachSpiderDefinition
    private let fetcher: PeachSpiderFetcher
    private let frontier: PeachCrawlFrontier?
    private let allowedDomains: [String]
    private let deniedDomains: [String]

    private var inMemory: [Job] = []
    private var activeCount = 0
    private var visited = Set<String>()
    private var scheduledCount = 0
    private var completedCount = 0
    private var failedCount = 0
    private var blockedCount = 0
    private var retryCount = 0
    private var skippedCount = 0
    private var stealthCount = 0
    private var cacheHitCount = 0
    private var extracted: [PeachSpiderExtractedItem] = []
    private var hasRun = false
    private var paused = false
    private var frontierBroken = false
    private var currentRunStartedAt: Date?
    private var stream: AsyncStream<PeachSpiderEvent>?
    private var streamContinuation: AsyncStream<PeachSpiderEvent>.Continuation?
    private var didLoadFrontierVisited = false
    private var lastQueuedCount = 0

    public init(definition: PeachSpiderDefinition, fetcher: PeachSpiderFetcher, crawlDirectory: URL? = nil) throws {
        self.definition = definition
        self.fetcher = fetcher
        self.allowedDomains = definition.configuration.allowedDomains.map { $0.lowercased() }
        self.deniedDomains = definition.configuration.deniedDomains.map { $0.lowercased() }
        if let crawlDirectory {
            self.frontier = try PeachCrawlFrontier(
                directoryURL: crawlDirectory,
                ownerID: "spider-\(UUID().uuidString)",
                leaseDuration: definition.configuration.leaseDuration
            )
        } else {
            self.frontier = nil
        }
    }

    public func events() -> AsyncStream<PeachSpiderEvent> {
        if let stream { return stream }
        var continuation: AsyncStream<PeachSpiderEvent>.Continuation?
        let created = AsyncStream<PeachSpiderEvent>(bufferingPolicy: .bufferingNewest(1000)) { continuation = $0 }
        stream = created
        streamContinuation = continuation
        return created
    }

    private func emit(_ event: PeachSpiderEvent) {
        streamContinuation?.yield(event)
    }

    private func finishEvents() {
        streamContinuation?.finish()
        streamContinuation = nil
        stream = nil
    }

    public func pause() {
        paused = true
    }

    public func resume() {
        paused = false
    }

    public var isPaused: Bool { paused }

    public func extractedItems() -> [PeachSpiderExtractedItem] {
        extracted
    }

    public func stats() -> PeachSpiderStats {
        makeStats()
    }

    private func makeStats() -> PeachSpiderStats {
        let elapsed = currentRunStartedAt.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
        let frontierStats: PeachFrontierStats? = frontier.flatMap { try? $0.stats() }
        return PeachSpiderStats(
            requests: completedCount + failedCount,
            completed: completedCount,
            failed: failedCount,
            blocked: blockedCount,
            retries: retryCount,
            skipped: skippedCount,
            queued: lastQueuedCount,
            extractedItems: extracted.count,
            stealthRequests: stealthCount,
            fromCache: cacheHitCount,
            scheduled: scheduledCount,
            frontierPending: frontierStats?.pending ?? 0,
            frontierInFlight: frontierStats?.inFlight ?? activeCount,
            frontierDone: frontierStats?.done ?? 0,
            frontierFailed: frontierStats?.failed ?? failedCount,
            elapsedMs: elapsed
        )
    }

    public func run(startURLs: [String]? = nil) async -> PeachSpiderStats {
        let starts = startURLs ?? (hasRun ? [] : definition.startURLs)
        hasRun = true
        paused = false
        frontierBroken = false
        currentRunStartedAt = Date()
        lastQueuedCount = 0
        if streamContinuation == nil && stream == nil { _ = events() } else if streamContinuation == nil { _ = events() }

        if let frontier, !didLoadFrontierVisited {
            didLoadFrontierVisited = true
            if let items = try? frontier.allItems() {
                for item in items { visited.insert(item.dedupeKey) }
            }
        }
        for url in starts {
            await enqueueURL(urlString: url, depth: 0, priority: 0, sessionID: "default")
        }
        lastQueuedCount = inMemory.count + ((try? frontier?.stats())?.pending ?? 0)

        await withTaskGroup(of: Void.self) { group in
            let workerCount = max(1, definition.configuration.concurrency)
            for _ in 0..<workerCount {
                group.addTask { await self.workerLoop() }
            }
            await group.waitForAll()
        }

        let finalStats = makeStats()
        emit(.finished(finalStats))
        finishEvents()
        return finalStats
    }

    private func workerLoop() async {
        while !Task.isCancelled {
            if paused { break }
            guard let job = takeJob() else {
                if shouldExit() { break }
                try? await Task.sleep(nanoseconds: 5_000_000)
                continue
            }
            await processJob(job)
        }
    }

    private func shouldExit() -> Bool {
        if frontierBroken { return true }
        if activeCount > 0 { return false }
        if let frontier {
            if let stats = try? frontier.stats() {
                return stats.pending == 0
            }
            return true
        }
        if inMemory.isEmpty { return true }
        // 仅有未来重试任务时继续等待；如果有可用任务但未被取走则继续。
        return false
    }

    private func takeJob() -> Job? {
        let now = Date().timeIntervalSince1970
        if let frontier {
            guard let item = try? frontier.dequeue(now: now) else { return nil }
            activeCount += 1
            return Job(
                url: item.url,
                method: item.method,
                headers: item.headers,
                body: item.body,
                depth: item.depth,
                priority: item.priority,
                sessionID: item.sessionID,
                frontierID: item.id,
                maxRetries: item.maxRetries,
                retries: item.retries,
                availableAt: now
            )
        }
        guard let index = inMemory.indices.filter({ inMemory[$0].availableAt <= now }).sorted(by: { left, right in
            if inMemory[left].priority != inMemory[right].priority { return inMemory[left].priority > inMemory[right].priority }
            if inMemory[left].depth != inMemory[right].depth { return inMemory[left].depth < inMemory[right].depth }
            return left < right
        }).first else { return nil }
        let job = inMemory.remove(at: index)
        activeCount += 1
        return job
    }

    private func hostAllowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return false }
        if !deniedDomains.isEmpty {
            for domain in deniedDomains {
                let clean = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
                if host == clean || host.hasSuffix("." + clean) { return false }
            }
        }
        if !allowedDomains.isEmpty {
            var matched = false
            for domain in allowedDomains {
                let clean = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
                if host == clean || host.hasSuffix("." + clean) { matched = true; break }
            }
            if !matched { return false }
        }
        return true
    }

    private func canonicalKey(_ urlString: String, method: String = "GET") -> String {
        if let parsed = URL(string: urlString), let canonical = PeachLinkExtractor.canonicalize(parsed) {
            return "\(method.uppercased()) \(canonical.absoluteString)"
        }
        return "\(method.uppercased()) \(urlString)"
    }

    private func enqueueURL(urlString: String, depth: Int, priority: Int, sessionID: String, headers: [String: String] = [:], body: Data? = nil, method: String = "GET") async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            skippedCount += 1
            emit(.skipped(url: trimmed, reason: "invalid-url"))
            return
        }
        guard hostAllowed(url) else {
            skippedCount += 1
            emit(.skipped(url: trimmed, reason: "domain-filter"))
            return
        }
        guard depth <= definition.configuration.maxDepth else {
            skippedCount += 1
            emit(.skipped(url: trimmed, reason: "max-depth"))
            return
        }
        guard scheduledCount < definition.configuration.maxPages else {
            skippedCount += 1
            emit(.skipped(url: trimmed, reason: "max-pages"))
            return
        }
        let key = canonicalKey(trimmed, method: method)
        guard !visited.contains(key) else {
            skippedCount += 1
            emit(.skipped(url: trimmed, reason: "duplicate"))
            return
        }
        visited.insert(key)
        let normalizedURL = PeachLinkExtractor.canonicalize(url)?.absoluteString ?? trimmed
        if let frontier {
            do {
                let item = try frontier.enqueue(
                    url: normalizedURL,
                    method: method,
                    headers: headers,
                    body: body,
                    depth: depth,
                    priority: priority,
                    sessionID: sessionID,
                    maxRetries: definition.configuration.maxRetries
                )
                if item != nil {
                    scheduledCount += 1
                    emit(.linkQueued(url: normalizedURL, depth: depth))
                } else {
                    visited.remove(key)
                    skippedCount += 1
                    emit(.skipped(url: normalizedURL, reason: "duplicate"))
                }
            } catch {
                frontierBroken = true
                skippedCount += 1
                emit(.skipped(url: normalizedURL, reason: "frontier-error"))
            }
            return
        }
        inMemory.append(Job(
            url: normalizedURL,
            method: method.uppercased(),
            headers: headers,
            body: body,
            depth: depth,
            priority: priority,
            sessionID: sessionID,
            frontierID: nil,
            maxRetries: definition.configuration.maxRetries,
            retries: 0,
            availableAt: Date().timeIntervalSince1970
        ))
        scheduledCount += 1
        emit(.linkQueued(url: normalizedURL, depth: depth))
    }

    private func isBlocked(_ response: PeachSpiderResponse) -> Bool {
        if definition.configuration.blockedStatusCodes.contains(response.statusCode) { return true }
        let prefix = String(response.text.prefix(30000)).lowercased()
        for marker in definition.configuration.blockedBodyMarkers where !marker.isEmpty {
            if prefix.contains(marker.lowercased()) { return true }
        }
        return false
    }

    private func handleCancel(_ job: Job) async {
        if let frontier, let frontierID = job.frontierID {
            _ = try? frontier.release(id: frontierID)
        } else {
            inMemory.append(job)
        }
    }

    private func handleFailure(_ job: Job, error: String, retryAfter: TimeInterval) async {
        if let frontier, let frontierID = job.frontierID {
            if let updated = try? frontier.nack(id: frontierID, error: error, retryAfter: retryAfter) {
                if updated.state == .pending {
                    retryCount += 1
                    emit(.retry(url: job.url, attempt: updated.retries, error: error))
                } else if updated.state == .failed {
                    failedCount += 1
                    emit(.failed(url: job.url, error: error))
                }
            } else {
                failedCount += 1
                emit(.failed(url: job.url, error: error))
            }
            return
        }
        if job.retries < job.maxRetries {
            var next = job
            next.retries += 1
            next.availableAt = Date().timeIntervalSince1970 + max(0, retryAfter)
            retryCount += 1
            inMemory.append(next)
            emit(.retry(url: job.url, attempt: next.retries, error: error))
        } else {
            failedCount += 1
            emit(.failed(url: job.url, error: error))
        }
    }

    private func processJob(_ job: Job) async {
        defer { activeCount = max(0, activeCount - 1) }
        let request = PeachSpiderRequest(
            urlString: job.url,
            method: job.method,
            headers: job.headers,
            body: job.body,
            depth: job.depth,
            priority: job.priority,
            sessionID: job.sessionID
        )
        let started = Date()
        emit(.started(url: job.url, depth: job.depth))
        var usedStealth = false
        do {
            var response = try await fetcher.fetch(request: request)
            if Task.isCancelled {
                await handleCancel(job)
                return
            }
            if isBlocked(response) {
                blockedCount += 1
                emit(.blocked(url: job.url, statusCode: response.statusCode))
                if definition.configuration.stealthFallback && !usedStealth {
                    usedStealth = true
                    stealthCount += 1
                    response = try await fetcher.fetchStealth(request: request)
                    if Task.isCancelled {
                        await handleCancel(job)
                        return
                    }
                    if isBlocked(response) {
                        blockedCount += 1
                        emit(.blocked(url: job.url, statusCode: response.statusCode))
                        if let frontier, let frontierID = job.frontierID {
                            _ = try? frontier.fail(id: frontierID, error: "blocked", statusCode: response.statusCode)
                        }
                        failedCount += 1
                        emit(.failed(url: job.url, error: "blocked"))
                        return
                    }
                } else {
                    if let frontier, let frontierID = job.frontierID {
                        _ = try? frontier.fail(id: frontierID, error: "blocked", statusCode: response.statusCode)
                    }
                    failedCount += 1
                    emit(.failed(url: job.url, error: "blocked"))
                    return
                }
            }
            if response.statusCode == 408 || response.statusCode == 425 || response.statusCode == 429 || response.statusCode >= 500 {
                await handleFailure(job, error: "http-\(response.statusCode)", retryAfter: min(5, 0.15 * Double(job.retries + 1)))
                return
            }
            if response.statusCode >= 400 {
                if let frontier, let frontierID = job.frontierID {
                    _ = try? frontier.fail(id: frontierID, error: "http-\(response.statusCode)", statusCode: response.statusCode)
                }
                failedCount += 1
                emit(.failed(url: job.url, error: "http-\(response.statusCode)"))
                return
            }

            let baseURL = response.finalURL ?? URL(string: job.url)
            var output = PeachSpiderParseOutput()
            if let parse = definition.parse {
                output = try await parse(response)
            }
            if let linkConfiguration = definition.linkConfiguration {
                let automatic = PeachLinkExtractor.extract(from: response.text, baseURL: baseURL, configuration: linkConfiguration)
                var seen = Set(output.links)
                for link in automatic where seen.insert(link).inserted { output.links.append(link) }
            }

            for item in output.items where extracted.count < definition.configuration.maxItems {
                extracted.append(item)
                emit(.item(item))
            }
            for rawLink in output.links {
                let trimmedLink = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedLink.isEmpty else { continue }
                let resolved: String
                if let baseURL, let url = URL(string: trimmedLink, relativeTo: baseURL)?.absoluteURL {
                    resolved = url.absoluteString
                } else {
                    resolved = trimmedLink
                }
                let canonical = URL(string: resolved).flatMap { PeachLinkExtractor.canonicalize($0)?.absoluteString } ?? resolved
                if let linkConfiguration = definition.linkConfiguration,
                   !PeachLinkExtractor.matches(urlString: canonical, configuration: linkConfiguration) {
                    skippedCount += 1
                    emit(.skipped(url: canonical, reason: "link-filter"))
                    continue
                }
                await enqueueURL(urlString: canonical, depth: job.depth + 1, priority: job.priority, sessionID: job.sessionID)
            }
            completedCount += 1
            if response.fromCache { cacheHitCount += 1 }
            if let frontier, let frontierID = job.frontierID {
                _ = try? frontier.ack(id: frontierID, statusCode: response.statusCode)
            }
            let duration = Int(Date().timeIntervalSince(started) * 1000)
            emit(.fetched(url: job.url, statusCode: response.statusCode, durationMs: duration, usedStealth: usedStealth))
        } catch is CancellationError {
            await handleCancel(job)
        } catch {
            if Task.isCancelled {
                await handleCancel(job)
                return
            }
            await handleFailure(job, error: error.localizedDescription, retryAfter: 0.15 * Double(job.retries + 1))
        }
    }

    public func checkpoint() async throws -> PeachSpiderCheckpoint {
        let frontierCheckpoint = try frontier?.checkpoint()
        return PeachSpiderCheckpoint(
            generatedAt: Date(),
            name: definition.name,
            completed: completedCount,
            failed: failedCount,
            extractedItems: extracted.count,
            frontier: frontierCheckpoint
        )
    }

    public func exportResults(format: PeachSpiderExportFormat, directory: URL? = nil) throws -> URL {
        let targetDirectory = directory ?? definition.configuration.exportDirectory ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("spider-output")
        return try PeachSpiderExporter.export(items: extracted, format: format, name: definition.name, directory: targetDirectory)
    }
}