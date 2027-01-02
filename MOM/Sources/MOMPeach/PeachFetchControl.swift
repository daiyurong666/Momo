import Foundation

// MARK: - 头部工具

public enum PeachHTTPHeaders {
    public static func value(_ name: String, in headers: [String: String]) -> String? {
        if let direct = headers[name] { return direct }
        let lower = name.lowercased()
        for (key, value) in headers where key.lowercased() == lower { return value }
        return nil
    }

    public static func setting(_ name: String, value: String, in headers: inout [String: String]) {
        let lower = name.lowercased()
        let existingKeys = headers.keys.filter { $0.lowercased() == lower }
        for key in existingKeys {
            headers.removeValue(forKey: key)
        }
        headers[name] = value
    }

    public static func normalized(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in headers {
            result[key.lowercased()] = value
        }
        return result
    }
}

// MARK: - Retry-After 解析（秒数 / HTTP-date，对齐 Scrapling parse_retry_after）

public enum PeachHTTPDate {
    private static let formats: [String] = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEEE, dd-MMM-yy HH:mm:ss zzz",
        "EEE MMM d HH:mm:ss yyyy",
    ]

    public static func parse(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }
}

public enum PeachRetryAfter {
    public static func parse(headers: [String: String]) -> TimeInterval? {
        guard let raw = PeachHTTPHeaders.value("Retry-After", in: headers)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else { return nil }
        if let seconds = Double(raw) {
            return seconds.isFinite ? max(0, seconds) : nil
        }
        if let date = PeachHTTPDate.parse(raw) {
            return max(0, date.timeIntervalSinceNow)
        }
        return nil
    }
}

// MARK: - HTTP 结果分类（对齐 Scrapling BLOCKED_CODES / 挑战页 / 重试判定）

public enum PeachHTTPOutcomeKind: String, Sendable, Equatable {
    case success
    case challenge
    case rateLimited
    case authExpired
    case blocked
    case clientError
    case serverError
    case networkError

    public var isFailure: Bool {
        self != .success
    }

    public var penalizesDomain: Bool {
        switch self {
        case .rateLimited, .serverError, .networkError, .challenge, .blocked:
            return true
        case .success, .authExpired, .clientError:
            return false
        }
    }
}

public struct PeachHTTPDecision: Sendable, Equatable {
    public let kind: PeachHTTPOutcomeKind
    public let statusCode: Int
    public let retryAfter: TimeInterval?
    public let retryable: Bool
    public let browserFallback: Bool

    public init(
        kind: PeachHTTPOutcomeKind,
        statusCode: Int,
        retryAfter: TimeInterval? = nil,
        retryable: Bool = false,
        browserFallback: Bool = false
    ) {
        self.kind = kind
        self.statusCode = statusCode
        self.retryAfter = retryAfter
        self.retryable = retryable
        self.browserFallback = browserFallback
    }

    public static func networkFailure() -> PeachHTTPDecision {
        PeachHTTPDecision(kind: .networkError, statusCode: 0, retryable: true)
    }
}

public enum PeachHTTPClassifier {
    public static func classify(
        status: Int,
        headers: [String: String],
        bodyLooksLikeChallenge: Bool,
        bodyLooksLikeWAF: Bool = false
    ) -> PeachHTTPDecision {
        let retryAfter = PeachRetryAfter.parse(headers: headers)
        if bodyLooksLikeChallenge {
            return PeachHTTPDecision(
                kind: .challenge,
                statusCode: status,
                retryAfter: retryAfter,
                retryable: false,
                browserFallback: true
            )
        }
        if status == 401 || status == 403 {
            if bodyLooksLikeWAF {
                return PeachHTTPDecision(kind: .blocked, statusCode: status, retryAfter: retryAfter)
            }
            return PeachHTTPDecision(kind: .authExpired, statusCode: status)
        }
        if status == 429 {
            return PeachHTTPDecision(kind: .rateLimited, statusCode: status, retryAfter: retryAfter, retryable: true)
        }
        if status == 408 || (status >= 500 && status <= 599) {
            return PeachHTTPDecision(kind: .serverError, statusCode: status, retryAfter: retryAfter, retryable: true)
        }
        if status >= 200 && status <= 299 {
            return PeachHTTPDecision(kind: .success, statusCode: status, retryAfter: retryAfter)
        }
        if status >= 400 && status <= 499 {
            return PeachHTTPDecision(kind: .clientError, statusCode: status, retryAfter: retryAfter)
        }
        if bodyLooksLikeWAF {
            return PeachHTTPDecision(kind: .blocked, statusCode: status, retryAfter: retryAfter)
        }
        return PeachHTTPDecision(kind: .clientError, statusCode: status, retryAfter: retryAfter)
    }
}

// MARK: - 每域名自适应限速（对齐 Scrapling AutoThrottle）

public final class PeachDomainThrottle: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var startDelay: TimeInterval
        public var maxDelay: TimeInterval
        public var targetConcurrency: Double
        public var blockBackoffFactor: Double
        public var minimumBlockBackoff: TimeInterval
        public var maxRetryAfter: TimeInterval

        public init(
            startDelay: TimeInterval = 0,
            maxDelay: TimeInterval = 60,
            targetConcurrency: Double = 1,
            blockBackoffFactor: Double = 2,
            minimumBlockBackoff: TimeInterval = 0.5,
            maxRetryAfter: TimeInterval = 60
        ) {
            self.startDelay = max(0, startDelay)
            self.maxDelay = max(0.001, maxDelay)
            self.targetConcurrency = max(1, targetConcurrency)
            self.blockBackoffFactor = max(1, blockBackoffFactor)
            self.minimumBlockBackoff = max(0, minimumBlockBackoff)
            self.maxRetryAfter = max(0, maxRetryAfter)
        }
    }

    public struct Snapshot: Sendable, Equatable {
        public let host: String
        public let delay: TimeInterval
        public let lastLatency: TimeInterval
        public let nextAllowedAt: TimeInterval
    }

    public static let shared = PeachDomainThrottle()

    private struct State {
        var delay: TimeInterval
        var lastLatency: TimeInterval = 0
        var nextAllowedAt: TimeInterval = 0
    }

    public let configuration: Configuration
    private let lock = PeachLock()
    private var states: [String: State] = [:]

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    private func normalize(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value.isEmpty ? "_" : value
    }

    private func clampDelay(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return configuration.maxDelay }
        return min(max(0, value), configuration.maxDelay)
    }

    public static func nextDelay(
        current: TimeInterval,
        latency: TimeInterval,
        kind: PeachHTTPOutcomeKind,
        retryAfter: TimeInterval?,
        configuration: Configuration
    ) -> TimeInterval {
        let currentDelay = min(max(0, current.isFinite ? current : 0), configuration.maxDelay)
        let safeLatency = max(0, latency.isFinite ? latency : 0)
        let targetDelay = safeLatency / max(1, configuration.targetConcurrency)
        var next = max((currentDelay + targetDelay) / 2, targetDelay)
        if kind.penalizesDomain {
            let rawPenalty: TimeInterval
            if let retryAfter {
                rawPenalty = max(0, retryAfter.isFinite ? retryAfter : configuration.maxDelay)
            } else {
                rawPenalty = max(currentDelay * configuration.blockBackoffFactor, configuration.minimumBlockBackoff)
            }
            let penalty = min(rawPenalty, configuration.maxRetryAfter, configuration.maxDelay)
            next = max(next, penalty, currentDelay)
        }
        return min(max(0, next), configuration.maxDelay)
    }

    @discardableResult
    public func record(
        host: String,
        latency: TimeInterval,
        kind: PeachHTTPOutcomeKind,
        retryAfter: TimeInterval? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> TimeInterval {
        let key = normalize(host)
        let safeLatency = max(0, latency.isFinite ? latency : 0)
        lock.lock()
        defer { lock.unlock() }
        var state = states[key] ?? State(delay: clampDelay(configuration.startDelay))
        let newDelay = Self.nextDelay(
            current: state.delay,
            latency: safeLatency,
            kind: kind,
            retryAfter: retryAfter,
            configuration: configuration
        )
        if kind.penalizesDomain {
            let rawWait: TimeInterval
            if let retryAfter {
                rawWait = min(max(0, retryAfter.isFinite ? retryAfter : configuration.maxDelay), configuration.maxRetryAfter, configuration.maxDelay)
            } else {
                rawWait = newDelay
            }
            state.nextAllowedAt = max(state.nextAllowedAt, now + rawWait)
        }
        state.delay = newDelay
        state.lastLatency = safeLatency
        states[key] = state
        return newDelay
    }

    public func delay(for host: String) -> TimeInterval {
        let key = normalize(host)
        lock.lock()
        defer { lock.unlock() }
        return states[key]?.delay ?? clampDelay(configuration.startDelay)
    }

    public func snapshot(for host: String) -> Snapshot {
        let key = normalize(host)
        lock.lock()
        defer { lock.unlock() }
        let state = states[key] ?? State(delay: clampDelay(configuration.startDelay))
        return Snapshot(host: key, delay: state.delay, lastLatency: state.lastLatency, nextAllowedAt: state.nextAllowedAt)
    }

    /// 预占当前 host 的下一个请求槽位，返回需要等待的秒数。
    @discardableResult
    public func reserveSlot(host: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        let key = normalize(host)
        lock.lock()
        defer { lock.unlock() }
        var state = states[key] ?? State(delay: clampDelay(configuration.startDelay))
        let wait = max(0, state.nextAllowedAt - now)
        let base = max(now, state.nextAllowedAt)
        state.nextAllowedAt = base + state.delay
        states[key] = state
        return wait
    }

    public func waitForSlot(host: String) async throws {
        try Task.checkCancellation()
        let wait = reserveSlot(host: host)
        if wait > 0 {
            let bounded = min(wait, max(configuration.maxDelay, configuration.maxRetryAfter))
            let nanos = UInt64(min(bounded * 1_000_000_000, Double(UInt64.max / 2)))
            try await Task.sleep(nanoseconds: nanos)
        }
        try Task.checkCancellation()
    }

    public func reset(host: String) {
        let key = normalize(host)
        lock.lock()
        states.removeValue(forKey: key)
        lock.unlock()
    }

    public func resetAll() {
        lock.lock()
        states.removeAll()
        lock.unlock()
    }
}

// MARK: - 响应体上限

public enum PeachHTTPBodyPolicy {
    public static let defaultMaxResponseBytes = 32 * 1024 * 1024

    public static func declaredLength(in headers: [String: String]) -> Int? {
        guard let raw = PeachHTTPHeaders.value("Content-Length", in: headers)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let value = Int(raw), value >= 0 else { return nil }
        return value
    }

    public static func declaredLengthExceedsLimit(headers: [String: String], maxBytes: Int) -> Bool {
        guard maxBytes > 0, let length = declaredLength(in: headers) else { return false }
        return length > maxBytes
    }

    public static func exceedsLimit(byteCount: Int, maxBytes: Int) -> Bool {
        maxBytes > 0 && byteCount > maxBytes
    }
}

// MARK: - 字符集解码（Content-Type / BOM / meta charset / 回退链）

public struct PeachDecodedText: Sendable, Equatable {
    public let text: String
    public let encoding: String
    public let declaredEncoding: String?

    public init(text: String, encoding: String, declaredEncoding: String? = nil) {
        self.text = text
        self.encoding = encoding
        self.declaredEncoding = declaredEncoding
    }
}

public enum PeachHTTPTextDecoder {
    private static let gb18030 = String.Encoding(rawValue: 0x80000632)
    private static let big5 = String.Encoding(rawValue: 0x80000A03)

    private static let metaPatterns: [NSRegularExpression] = {
        let patterns = [
            "<meta[^>]+charset\\s*=\\s*[\"']?\\s*([a-z0-9_\\-:.]+)",
            "<meta[^>]+content\\s*=\\s*[\"'][^\"']*charset\\s*=\\s*([a-z0-9_\\-:.]+)",
            "<\\?xml[^>]+encoding\\s*=\\s*[\"']([a-z0-9_\\-:.]+)",
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }()

    public static func canonicalName(_ raw: String) -> String {
        let normalized = raw.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n;"))
            .replacingOccurrences(of: "_", with: "-")
        switch normalized {
        case "utf8", "utf-8", "utf-8-sig": return "utf-8"
        case "utf16", "utf-16", "utf-16le", "utf16le": return "utf-16le"
        case "utf-16be", "utf16be": return "utf-16be"
        case "iso-8859-1", "iso8859-1", "latin1", "latin-1", "l1": return "iso-8859-1"
        case "windows-1252", "cp1252", "win1252": return "windows-1252"
        case "shift-jis", "shiftjis", "sjis", "windows-31j", "cp932", "ms932": return "shift_jis"
        case "euc-jp", "eucjp", "x-euc-jp": return "euc-jp"
        case "gb2312", "gbk", "gb18030", "x-gbk", "gb-2312": return "gb18030"
        case "big5", "big-5", "big5-hkscs": return "big5"
        default: return normalized
        }
    }

    private static func stringEncoding(for canonical: String) -> String.Encoding? {
        switch canonical {
        case "utf-8": return .utf8
        case "utf-16le": return .utf16LittleEndian
        case "utf-16be": return .utf16BigEndian
        case "iso-8859-1": return .isoLatin1
        case "windows-1252": return .windowsCP1252
        case "shift_jis": return .shiftJIS
        case "euc-jp": return .japaneseEUC
        case "gb18030": return gb18030
        case "big5": return big5
        default: return nil
        }
    }

    public static func charset(fromContentType contentType: String?) -> String? {
        guard let contentType, !contentType.isEmpty else { return nil }
        let lower = contentType.lowercased()
        guard let range = lower.range(of: "charset") else { return nil }
        var remainder = String(lower[range.upperBound...])
        while remainder.hasPrefix(" ") || remainder.hasPrefix("\t") { remainder.removeFirst() }
        guard remainder.hasPrefix("=") else { return nil }
        remainder.removeFirst()
        while remainder.hasPrefix(" ") || remainder.hasPrefix("\t") { remainder.removeFirst() }
        if remainder.hasPrefix("\"") || remainder.hasPrefix("'") {
            let quote = remainder.removeFirst()
            let end = remainder.firstIndex(of: quote) ?? remainder.endIndex
            remainder = String(remainder[..<end])
        } else {
            let end = remainder.firstIndex(where: { $0 == ";" || $0 == "," || $0.isWhitespace }) ?? remainder.endIndex
            remainder = String(remainder[..<end])
        }
        let canonical = canonicalName(remainder)
        return canonical.isEmpty ? nil : canonical
    }

    public static func sniffMetaCharset(in data: Data) -> String? {
        let prefix = data.prefix(4096)
        guard let ascii = String(bytes: prefix, encoding: .isoLatin1) else { return nil }
        let ns = ascii as NSString
        for regex in metaPatterns {
            guard let match = regex.firstMatch(in: ascii, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges > 1 else { continue }
            let range = match.range(at: 1)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: ascii) else { continue }
            let canonical = canonicalName(String(ascii[swiftRange]))
            if !canonical.isEmpty { return canonical }
        }
        return nil
    }

    public static func looksLikeHTML(data: Data) -> Bool {
        let prefix = data.prefix(512)
        guard let ascii = String(bytes: prefix, encoding: .isoLatin1)?.lowercased() else { return false }
        return ascii.contains("<!doctype html") || ascii.contains("<html") || ascii.contains("<head") || ascii.contains("<meta")
    }

    private static func stripBOM(_ text: String) -> String {
        guard let first = text.unicodeScalars.first, first.value == 0xFEFF else { return text }
        return String(text.unicodeScalars.dropFirst())
    }

    #if os(Linux)
    /// Linux Foundation 缺少部分东亚编码（实测 .japaneseEUC 返回 nil），回退到系统 iconv 保证与 iOS 解码一致。
    private static func linuxIconvDecode(_ data: Data, canonical: String) -> String? {
        let iconvName: String
        switch canonical {
        case "euc-jp": iconvName = "EUC-JP"
        case "shift_jis": iconvName = "CP932"
        case "gb18030": iconvName = "GB18030"
        case "big5": iconvName = "BIG5"
        case "iso-8859-1": iconvName = "ISO-8859-1"
        case "windows-1252": iconvName = "CP1252"
        default: return nil
        }
        let fileManager = FileManager.default
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mom-iconv-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch { return nil }
        defer { try? fileManager.removeItem(at: directory) }
        let inputURL = directory.appendingPathComponent("in.bin")
        let outputURL = directory.appendingPathComponent("out.utf8")
        do { try data.write(to: inputURL) } catch { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/iconv")
        process.arguments = ["-c", "-f", iconvName, "-t", "UTF-8", inputURL.path, "-o", outputURL.path]
        let nullHandle = FileHandle(forWritingAtPath: "/dev/null")
        process.standardOutput = nullHandle
        process.standardError = nullHandle
        do {
            try process.run()
            process.waitUntilExit()
        } catch { return nil }
        try? nullHandle?.close()
        guard process.terminationStatus == 0,
              let output = try? Data(contentsOf: outputURL),
              let text = String(data: output, encoding: .utf8) else { return nil }
        return stripBOM(text)
    }
    #endif

    private static func decodeUsing(_ data: Data, encoding: String, declared: String?) -> PeachDecodedText? {
        if let stringEncoding = stringEncoding(for: encoding),
           let decoded = String(data: data, encoding: stringEncoding) {
            return PeachDecodedText(text: stripBOM(decoded), encoding: encoding, declaredEncoding: declared)
        }
        #if os(Linux)
        if let decoded = linuxIconvDecode(data, canonical: encoding) {
            return PeachDecodedText(text: decoded, encoding: encoding, declaredEncoding: declared)
        }
        #endif
        return nil
    }

    public static func decode(
        data: Data,
        contentType: String? = nil,
        preferredEncoding: String? = nil
    ) -> PeachDecodedText {
        if data.isEmpty {
            return PeachDecodedText(text: "", encoding: "utf-8", declaredEncoding: nil)
        }
        let headerCharset = charset(fromContentType: contentType)
        let metaCharset = sniffMetaCharset(in: data)
        let declared = headerCharset ?? metaCharset

        // BOM 优先级最高
        if data.count >= 3 {
            let bytes = [UInt8](data.prefix(3))
            if bytes == [0xEF, 0xBB, 0xBF],
               let text = String(data: data.dropFirst(3), encoding: .utf8) {
                return PeachDecodedText(text: stripBOM(text), encoding: "utf-8", declaredEncoding: declared)
            }
        }
        if data.count >= 2 {
            let bytes = [UInt8](data.prefix(2))
            if bytes == [0xFF, 0xFE],
               let text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
                return PeachDecodedText(text: stripBOM(text), encoding: "utf-16le", declaredEncoding: declared)
            }
            if bytes == [0xFE, 0xFF],
               let text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
                return PeachDecodedText(text: stripBOM(text), encoding: "utf-16be", declaredEncoding: declared)
            }
        }

        // 合法 UTF-8 直接采用，兼容服务器错误声明 Latin-1 但正文为 UTF-8 的页面
        if let utf8 = String(data: data, encoding: .utf8) {
            return PeachDecodedText(text: stripBOM(utf8), encoding: "utf-8", declaredEncoding: declared)
        }

        if let declared, let decoded = decodeUsing(data, encoding: declared, declared: declared) {
            return decoded
        }
        if let preferred = preferredEncoding.map(canonicalName),
           let decoded = decodeUsing(data, encoding: preferred, declared: declared) {
            return decoded
        }
        for candidate in ["shift_jis", "euc-jp", "gb18030", "big5"] {
            if let decoded = decodeUsing(data, encoding: candidate, declared: declared) {
                return decoded
            }
        }
        if let latin = String(data: data, encoding: .isoLatin1) {
            return PeachDecodedText(text: stripBOM(latin), encoding: "iso-8859-1", declaredEncoding: declared)
        }
        return PeachDecodedText(text: String(decoding: data, as: UTF8.self), encoding: "utf-8", declaredEncoding: declared)
    }
}

// MARK: - Set-Cookie 解析（补齐 Max-Age / Expires / Domain / Path / Secure / HttpOnly）

public struct PeachParsedSetCookie: Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expiresAt: Date?
    public let secure: Bool
    public let httpOnly: Bool
    public let hostOnly: Bool
    public let isDeletion: Bool
}

public enum PeachSetCookieParser {
    private static let splitRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: ",\\s*(?=[A-Za-z0-9!#$%&'*+.^_`|~-]+=)",
        options: []
    )

    private static func normalizeHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    private static func normalizeDomain(_ domain: String) -> String {
        var value = normalizeHost(domain)
        while value.hasPrefix(".") { value.removeFirst() }
        return value
    }

    private static func splitCombined(_ value: String) -> [String] {
        guard let regex = splitRegex else { return [value] }
        let ns = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [value] }
        var pieces: [String] = []
        var start = 0
        for match in matches {
            if match.range.location > start {
                pieces.append(ns.substring(with: NSRange(location: start, length: match.range.location - start)))
            }
            start = match.range.location + match.range.length
        }
        if start < ns.length {
            pieces.append(ns.substring(with: NSRange(location: start, length: ns.length - start)))
        }
        return pieces
    }

    public static func parse(headers: [String: String], requestURL: URL, now: Date = Date()) -> [PeachParsedSetCookie] {
        let host = normalizeHost(requestURL.host ?? "")
        guard !host.isEmpty else { return [] }
        var rawCookies: [String] = []
        for (key, value) in headers where key.lowercased() == "set-cookie" {
            rawCookies.append(contentsOf: splitCombined(value))
        }
        guard !rawCookies.isEmpty else { return [] }
        var result: [PeachParsedSetCookie] = []
        for raw in rawCookies {
            if let parsed = parseOne(raw, host: host, now: now) { result.append(parsed) }
        }
        return result
    }

    private static func parseOne(_ raw: String, host: String, now: Date) -> PeachParsedSetCookie? {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first else { return nil }
        guard let eq = first.firstIndex(of: "=") else { return nil }
        let name = first[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
        var value = first[first.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value.removeFirst()
            value.removeLast()
        }

        var domainAttr: String?
        var path = "/"
        var expires: Date?
        var maxAge: Int?
        var secure = false
        var httpOnly = false
        for attribute in parts.dropFirst() {
            let trimmed = attribute.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let pair = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = pair.count > 1 ? pair[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            switch key {
            case "domain":
                if !val.isEmpty { domainAttr = val }
            case "path":
                if val.hasPrefix("/") { path = val }
            case "max-age":
                if let seconds = Int(val) { maxAge = seconds }
            case "expires":
                if let date = PeachHTTPDate.parse(val) { expires = date }
            case "secure":
                secure = true
            case "httponly":
                httpOnly = true
            default:
                break
            }
        }

        var finalDomain = host
        var hostOnly = true
        if let domainAttr {
            let normalized = normalizeDomain(domainAttr)
            guard !normalized.isEmpty, (host == normalized || host.hasSuffix("." + normalized)) else { return nil }
            finalDomain = normalized
            hostOnly = false
        }
        if let maxAge {
            expires = maxAge <= 0 ? now.addingTimeInterval(-1) : now.addingTimeInterval(TimeInterval(maxAge))
        }
        let isDeletion = expires.map { $0 <= now } ?? false
        return PeachParsedSetCookie(
            name: name,
            value: value,
            domain: finalDomain,
            path: path,
            expiresAt: expires,
            secure: secure,
            httpOnly: httpOnly,
            hostOnly: hostOnly,
            isDeletion: isDeletion
        )
    }
}