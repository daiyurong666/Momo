import Foundation
import Combine
import WebKit
import MOMSecurity

// MARK: - 数据模型

/// 单个源持久化的 Cookie 条目。域名始终保存为小写、去掉前导点。
public struct HubStoredCookie: Codable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresAt: TimeInterval?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(name: String, value: String, domain: String, path: String = "/", expiresAt: TimeInterval? = nil, isSecure: Bool = true, isHTTPOnly: Bool = false) {
        self.name = name
        self.value = value
        self.domain = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.path = path.isEmpty ? "/" : path
        self.expiresAt = expiresAt
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }

    public init(cookie: HTTPCookie) {
        self.init(
            name: cookie.name,
            value: cookie.value,
            domain: cookie.domain,
            path: cookie.path,
            expiresAt: cookie.expiresDate?.timeIntervalSince1970,
            isSecure: cookie.isSecure,
            isHTTPOnly: cookie.isHTTPOnly
        )
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt > 0 && expiresAt <= Date().timeIntervalSince1970
    }

    public func matches(host: String) -> Bool {
        let target = host.lowercased()
        guard !domain.isEmpty, !target.isEmpty else { return false }
        return target == domain || target.hasSuffix("." + domain)
    }

    public var identity: String { "\(name)|\(domain)|\(path)" }
}

public struct HubCookieSnapshot: Codable, Sendable {
    public var sourceID: String
    public var updatedAt: Date
    public var userAgent: String?
    public var cookies: [HubStoredCookie]
}

public struct HubCookieDomainSummary: Identifiable, Hashable {
    public var id: String { domain }
    public let domain: String
    public let names: [String]
}

/// 站点访问边界：授权 origins 支持精确 host，也支持 `*.example.com` 通配。
public struct HubCookieScope: Sendable {
    public let rawOrigins: [String]

    public init(package: SubscriptionPackage) {
        rawOrigins = package.network?.origins ?? []
    }

    public init(origins: [String]) {
        self.rawOrigins = origins
    }

    public var primaryURL: URL? {
        for origin in rawOrigins where !origin.contains("*") {
            if let url = URL(string: origin) { return url }
        }
        let hosts = authorizedHosts
        return hosts.first.flatMap { URL(string: "https://\($0)/") }
    }

    public var authorizedHosts: [String] {
        var result: [String] = []
        for origin in rawOrigins {
            guard let host = URL(string: origin.replacingOccurrences(of: "*", with: "wildcard"))?.host?.lowercased(), !host.isEmpty else { continue }
            if origin.contains("*") {
                let suffix = host.replacingOccurrences(of: "wildcard.", with: "").replacingOccurrences(of: "wildcard", with: "")
                if !suffix.isEmpty, !result.contains(suffix) { result.append(suffix) }
            } else if !result.contains(host) {
                result.append(host)
            }
        }
        return result
    }

    public func isAuthorized(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        for origin in rawOrigins {
            if origin.contains("*") {
                guard let wildcardHost = URL(string: origin.replacingOccurrences(of: "*", with: "wildcard"))?.host?.lowercased() else { continue }
                let suffix = wildcardHost
                    .replacingOccurrences(of: "wildcard.", with: "")
                    .replacingOccurrences(of: "wildcard", with: "")
                if !suffix.isEmpty, host == suffix || host.hasSuffix("." + suffix) { return true }
            } else if let allowed = URL(string: origin)?.host?.lowercased(),
                      !allowed.isEmpty, host == allowed {
                return true
            }
        }
        return false
    }

    public func filterAuthorized(_ cookies: [HubStoredCookie]) -> [HubStoredCookie] {
        cookies.filter { cookie in
            guard !cookie.domain.isEmpty else { return false }
            for host in authorizedHosts {
                if cookie.matches(host: host) || host == cookie.domain || cookie.domain.hasSuffix("." + host) {
                    return true
                }
            }
            return false
        }
    }

    public static func parseOrigins(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

public struct HubCookieImportError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

public enum HubSiteAccessSignal {
    public static let cookieRequired = "SRC_COOKIE_REQUIRED"
    public static let siteVerify = "SRC_SITE_VERIFY"

    public struct Parsed: Sendable {
        public let message: String
        public let needsSiteAccess: Bool
        public let signal: String?
    }

    /// 识别插件抛出的标准站点访问信号，同时兼容被包装成普通 Error/字符串的消息。
    public static func parse(_ error: Error) -> Parsed {
        parse(message: error.localizedDescription)
    }

    public static func parse(message raw: String) -> Parsed {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for signal in [cookieRequired, siteVerify] {
            if let range = text.range(of: signal) {
                var rest = String(text[range.upperBound...])
                rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: ":： \n\t"))
                let reason = rest.isEmpty ? "该站点需要完成验证或登录后才能访问" : rest
                return Parsed(message: reason, needsSiteAccess: true, signal: signal)
            }
        }
        return Parsed(message: text, needsSiteAccess: false, signal: nil)
    }
}

@MainActor
public final class HubSiteAccessCenter: ObservableObject {
    public static let shared = HubSiteAccessCenter()

    @Published public private(set) var issues: [String: String] = [:]

    private init() {}

    public func markIssue(sourceID: String, reason: String) {
        guard !sourceID.isEmpty else { return }
        let clean = HubSiteAccessSignal.parse(message: reason).message
        issues[sourceID] = clean.isEmpty ? "该站点需要验证或登录 Cookie" : clean
    }

    public func issue(for sourceID: String) -> String? {
        issues[sourceID]
    }

    public func clear(sourceID: String) {
        issues.removeValue(forKey: sourceID)
    }
}

// MARK: - 每源隔离 Cookie Jar

/// 每个 Hub 订阅源独立持久化的站点 Cookie。
/// 与全局 HTTPCookieStorage 完全隔离，只对 manifest.network.origins 授权域名收发。
public final class HubCookieJar: @unchecked Sendable {
    public static let shared = HubCookieJar()

    private let lock = NSLock()
    private let fileURL: URL
    private var snapshots: [String: HubCookieSnapshot] = [:]

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("MOMHub", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("cookies.json")
        if let raw = try? Data(contentsOf: fileURL) {
            if MOMAtRestVault.isSealed(raw) {
                if let data = try? MOMAtRestVault.open(raw),
                   let decoded = try? JSONDecoder().decode([String: HubCookieSnapshot].self, from: data) {
                    snapshots = decoded
                }
            } else {
                if let decoded = try? JSONDecoder().decode([String: HubCookieSnapshot].self, from: raw) {
                    snapshots = decoded
                }
                if let sealed = try? MOMAtRestVault.seal(raw) {
                    try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
                }
            }
        }
    }

    // MARK: 读取

    public func allCookieCount(sourceID: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return (snapshots[sourceID]?.cookies ?? []).filter { !$0.isExpired }.count
    }

    public func hasCookies(sourceID: String) -> Bool {
        allCookieCount(sourceID: sourceID) > 0
    }

    public func userAgent(sourceID: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        let value = snapshots[sourceID]?.userAgent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    public func summaries(sourceID: String) -> [HubCookieDomainSummary] {
        lock.lock(); defer { lock.unlock() }
        let alive = (snapshots[sourceID]?.cookies ?? []).filter { !$0.isExpired }
        let grouped = Dictionary(grouping: alive, by: { $0.domain })
        return grouped.keys.sorted().map { domain in
            let names = Array(Set(grouped[domain, default: []].map(\.name))).sorted()
            return HubCookieDomainSummary(domain: domain, names: names)
        }
    }

    /// 生成发送给目标 URL 的 Cookie 头；显式传入的 Cookie 优先于持久化条目。
    public func cookieHeader(sourceID: String, url: URL, explicit: String? = nil) -> String {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return explicit ?? "" }
        let explicitPairs = Self.parseCookieHeader(explicit ?? "")
        let explicitNames = Set(explicitPairs.map(\.name))

        lock.lock()
        let stored = (snapshots[sourceID]?.cookies ?? []).filter { cookie in
            !cookie.isExpired && cookie.matches(host: host) && !explicitNames.contains(cookie.name)
        }
        lock.unlock()

        var pairs: [String] = []
        var seen = Set<String>()
        for cookie in stored.sorted(by: { $0.name < $1.name }) {
            if seen.insert(cookie.name).inserted { pairs.append("\(cookie.name)=\(cookie.value)") }
        }
        for pair in explicitPairs where seen.insert(pair.name).inserted {
            pairs.append("\(pair.name)=\(pair.value)")
        }
        return pairs.joined(separator: "; ")
    }

    // MARK: 写入

    /// 自动请求回写：对授权 origin 增量合并，保留既有登录 Cookie。
    @discardableResult
    public func mergeResponseCookies(sourceID: String, requestURL: URL, scope: HubCookieScope, response: HTTPURLResponse) -> (cookies: [String: String], cookieHeader: String) {
        guard scope.isAuthorized(requestURL) else { return ([:], "") }
        let headerFields = response.allHeaderFields.reduce(into: [String: String]()) { partial, item in
            partial[String(describing: item.key)] = String(describing: item.value)
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: requestURL)
        let requestHost = requestURL.host?.lowercased() ?? ""

        // HTTPCookie 对 Max-Age=0 / 过期删除的解析并不总是生成 cookie，显式补充清空名称。
        let removedNames = Self.expiredDeletionNames(from: response)
        let converted = parsed
            .map { HubStoredCookie(cookie: $0) }
            .filter { cookie in
                guard !cookie.name.isEmpty, !cookie.domain.isEmpty else { return false }
                if cookie.isExpired { return false }
                // Set-Cookie 只接受当前请求 host 可用的域名，且该域名必须属于本源的授权 host。
                guard cookie.matches(host: requestHost) else { return false }
                return scope.authorizedHosts.contains { host in
                    host == cookie.domain || host.hasSuffix("." + cookie.domain)
                }
            }

        lock.lock()
        var snapshot = snapshots[sourceID] ?? HubCookieSnapshot(sourceID: sourceID, updatedAt: Date(), userAgent: nil, cookies: [])
        var cookies = snapshot.cookies.filter { !$0.isExpired }
        for name in removedNames {
            cookies.removeAll { $0.name == name && $0.matches(host: requestHost) }
        }
        for cookie in converted {
            cookies.removeAll { $0.identity == cookie.identity }
            cookies.append(cookie)
        }
        snapshot.cookies = cookies
        snapshot.updatedAt = Date()
        snapshots[sourceID] = snapshot
        let responseCookies = converted.reduce(into: [String: String]()) { partial, cookie in
            partial[cookie.name] = cookie.value
        }
        let header = cookies.filter { !$0.isExpired && $0.matches(host: requestHost) }
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
        persistLocked()
        lock.unlock()
        return (responseCookies, header)
    }

    /// 浏览器验证 / 手动导入：对授权域执行整域替换，防止旧账号 Cookie 混用。
    @discardableResult
    public func replaceCookies(sourceID: String, scope: HubCookieScope, cookies: [HubStoredCookie], userAgent: String? = nil) -> Int {
        let filtered = scope.filterAuthorized(cookies.filter { !$0.name.isEmpty && !$0.isExpired })
        let domainsToReplace = Set(filtered.map(\.domain))

        lock.lock()
        var snapshot = snapshots[sourceID] ?? HubCookieSnapshot(sourceID: sourceID, updatedAt: Date(), userAgent: nil, cookies: [])
        var remaining = snapshot.cookies.filter { existing in
            if existing.isExpired { return false }
            if domainsToReplace.contains(existing.domain) { return false }
            // 同域清空：替换 domain 覆盖其子域旧值。
            for domain in domainsToReplace where existing.matches(host: domain) { return false }
            return true
        }
        for cookie in filtered {
            remaining.removeAll { $0.identity == cookie.identity }
            remaining.append(cookie)
        }
        snapshot.cookies = remaining.sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
        snapshot.updatedAt = Date()
        if let userAgent, !userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snapshot.userAgent = userAgent
        }
        snapshots[sourceID] = snapshot
        persistLocked()
        lock.unlock()
        return filtered.count
    }

    /// 用 URLSession/WebKit 捕获的 HTTPCookie 替换授权域。
    @discardableResult
    public func saveBrowserCookies(sourceID: String, scope: HubCookieScope, cookies: [HTTPCookie], userAgent: String? = nil) -> Int {
        let stored = cookies.map { HubStoredCookie(cookie: $0) }
        return replaceCookies(sourceID: sourceID, scope: scope, cookies: stored, userAgent: userAgent)
    }

    /// 支持四类手动输入：
    /// 1. `k=v; k2=v2`；2. `Cookie: k=v`；3. JSON 数组 / `{cookies:[...]}` / `{k:v}`；4. Netscape `cookies.txt`。
    @discardableResult
    public func importText(sourceID: String, scope: HubCookieScope, text: String, userAgent: String? = nil) throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HubCookieImportError(message: "粘贴内容为空") }
        var parsed: [HubStoredCookie] = []
        var sawStructured = false

        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
            if let jsonCookies = Self.parseJSONCookies(trimmed) {
                parsed = jsonCookies
                sawStructured = true
            }
        }
        if !sawStructured, trimmed.contains("\t") {
            let netscape = Self.parseNetscapeCookies(trimmed)
            if !netscape.isEmpty {
                parsed = netscape
                sawStructured = true
            }
        }
        if !sawStructured {
            let header = Self.stripCookiePrefix(trimmed)
            let primaryHost = scope.authorizedHosts.first ?? ""
            let pairs = Self.parseCookieHeader(header)
            if !pairs.isEmpty, !primaryHost.isEmpty {
                parsed = pairs.map { HubStoredCookie(name: $0.name, value: $0.value, domain: primaryHost, path: "/", isSecure: true) }
                sawStructured = true
            }
        }
        guard sawStructured, !parsed.isEmpty else {
            throw HubCookieImportError(message: "未识别到有效 Cookie；支持 key=value、Cookie JSON 与 Netscape cookies.txt")
        }
        let accepted = scope.filterAuthorized(parsed)
        guard !accepted.isEmpty else {
            throw HubCookieImportError(message: "Cookie 的 domain 不属于该源授权域名：\(scope.authorizedHosts.joined(separator: "、"))")
        }
        let count = replaceCookies(sourceID: sourceID, scope: scope, cookies: accepted, userAgent: userAgent)
        return count
    }

    public func clear(sourceID: String) {
        lock.lock()
        snapshots.removeValue(forKey: sourceID)
        persistLocked()
        lock.unlock()
    }

    public func clearAll() {
        lock.lock()
        snapshots.removeAll()
        persistLocked()
        lock.unlock()
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(snapshots),
              let sealed = try? MOMAtRestVault.seal(data) else { return }
        try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    // MARK: 解析器

    private struct CookiePair {
        let name: String
        let value: String
    }

    private static func stripCookiePrefix(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("cookie:") {
            value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private static func parseCookieHeader(_ text: String) -> [CookiePair] {
        let raw = stripCookiePrefix(text)
        let normalized = raw.replacingOccurrences(of: "\r", with: ";").replacingOccurrences(of: "\n", with: ";")
        var result: [CookiePair] = []
        for part in normalized.split(separator: ";") {
            let piece = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let index = piece.firstIndex(of: "=") else { continue }
            let name = piece[..<index].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = piece[piece.index(after: index)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 128, value.count <= 4096 else { continue }
            guard !result.contains(where: { $0.name == name }) else { continue }
            result.append(CookiePair(name: name, value: value))
            if result.count >= 64 { break }
        }
        return result
    }

    private static func parseJSONCookies(_ text: String) -> [HubStoredCookie]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var array: [[String: Any]] = []
        if let list = object as? [[String: Any]] {
            array = list
        } else if let dict = object as? [String: Any] {
            if let list = dict["cookies"] as? [[String: Any]] {
                array = list
            } else {
                // 纯 { "name": "value" } 映射，domain 在调用方按主域名填充。
                let pairs = dict.compactMap { key, value -> [String: Any]? in
                    guard let string = value as? String, !key.isEmpty else { return nil }
                    return ["name": key, "value": string]
                }
                if pairs.isEmpty { return nil }
                array = pairs
            }
        }
        guard !array.isEmpty else { return nil }
        var output: [HubStoredCookie] = []
        for raw in array {
            guard let name = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let value = raw["value"] as? String else { continue }
            let domain = (raw["domain"] as? String) ?? ""
            let path = (raw["path"] as? String) ?? "/"
            var expires: TimeInterval?
            if let number = raw["expiresAt"] as? NSNumber { expires = number.doubleValue }
            else if let number = raw["expirationDate"] as? NSNumber { expires = number.doubleValue }
            else if let number = raw["expires"] as? NSNumber { expires = number.doubleValue }
            else if let textValue = raw["expires"] as? String, let parsed = Double(textValue) { expires = parsed }
            let secure = (raw["secure"] as? Bool) ?? (raw["isSecure"] as? Bool) ?? true
            let httpOnly = (raw["httpOnly"] as? Bool) ?? (raw["isHTTPOnly"] as? Bool) ?? false
            output.append(HubStoredCookie(name: name, value: value, domain: domain, path: path, expiresAt: expires, isSecure: secure, isHTTPOnly: httpOnly))
        }
        return output
    }

    private static func parseNetscapeCookies(_ text: String) -> [HubStoredCookie] {
        var output: [HubStoredCookie] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            var httpOnly = false
            if line.hasPrefix("#HttpOnly_") {
                httpOnly = true
                line = String(line.dropFirst("#HttpOnly_".count))
            } else if line.hasPrefix("#") {
                continue
            }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 7 else { continue }
            let domain = parts[0].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let includeSubdomains = parts[1].uppercased() == "TRUE"
            let path = parts[2].isEmpty ? "/" : parts[2]
            let secure = parts[3].uppercased() == "TRUE"
            let expiration = Double(parts[4])
            let name = parts[5]
            let value = parts[6...].joined(separator: "\t")
            guard !name.isEmpty, !domain.isEmpty else { continue }
            let normalizedDomain = includeSubdomains ? domain : domain
            output.append(HubStoredCookie(name: name, value: value, domain: normalizedDomain, path: path, expiresAt: expiration, isSecure: secure, isHTTPOnly: httpOnly))
        }
        return output
    }

    private static func expiredDeletionNames(from response: HTTPURLResponse) -> [String] {
        var names: [String] = []
        let headers = response.allHeaderFields
        for (key, value) in headers {
            guard String(describing: key).lowercased() == "set-cookie" else { continue }
            let combined = String(describing: value)
            for segment in combined.components(separatedBy: ",") {
                let lower = segment.lowercased()
                guard lower.contains("max-age=0") || lower.contains("max-age = 0") else { continue }
                if let first = segment.split(separator: ";").first,
                   let eq = first.firstIndex(of: "=") {
                    let name = first[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { names.append(name) }
                }
            }
        }
        return names
    }
}