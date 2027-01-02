import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - 模型

/// javcosmos LTX 作品的一条磁力 / ed2k 资源。
public struct JavJavcosmosLink: Codable, Hashable, Sendable, Identifiable {
    public let link: String
    public let kind: String
    public let title: String
    public let sizeText: String
    public let provider: String
    public let quality: String
    public let isLTX: Bool
    public let published: String
    public let tags: [String]

    public var id: String { link }
    public var kindLabel: String { kind == "ed2k" ? "ed2k" : "磁力" }
    public var isMagnet: Bool { kind == "magnet" }
    public var isEd2k: Bool { kind == "ed2k" }

    public init(
        link: String,
        kind: String,
        title: String,
        sizeText: String = "",
        provider: String = "",
        quality: String = "",
        isLTX: Bool = false,
        published: String = "",
        tags: [String] = []
    ) {
        self.link = link
        self.kind = kind
        self.title = title
        self.sizeText = sizeText
        self.provider = provider
        self.quality = quality
        self.isLTX = isLTX
        self.published = published
        self.tags = tags
    }
}

/// javcosmos 作品详情页资料（本机解析，不依赖云端）。
public struct JavJavcosmosDetail: Codable, Hashable, Sendable {
    public let workID: String
    public let code: String
    public let title: String
    public let titleJa: String
    public let score: Double
    public let releaseDate: String
    public let durationMinutes: Int
    public let maker: String
    public let series: String
    public let actresses: [String]
    public let genres: [String]
    public let coverURL: String
    public let stills: [String]
    public let detailURL: String

    public init(
        workID: String,
        code: String,
        title: String,
        titleJa: String = "",
        score: Double = 0,
        releaseDate: String = "",
        durationMinutes: Int = 0,
        maker: String = "",
        series: String = "",
        actresses: [String] = [],
        genres: [String] = [],
        coverURL: String = "",
        stills: [String] = [],
        detailURL: String = ""
    ) {
        self.workID = workID
        self.code = code
        self.title = title
        self.titleJa = titleJa
        self.score = score
        self.releaseDate = releaseDate
        self.durationMinutes = durationMinutes
        self.maker = maker
        self.series = series
        self.actresses = actresses
        self.genres = genres
        self.coverURL = coverURL
        self.stills = stills
        self.detailURL = detailURL
    }
}

/// javcosmos 磁力 / ed2k 接口结果。
public struct JavJavcosmosMagnets: Codable, Hashable, Sendable {
    public let resources: [JavJavcosmosLink]
    public let ownerPublicAt: String
    public let state: String
    public let total: Int

    public init(resources: [JavJavcosmosLink] = [], ownerPublicAt: String = "", state: String = "", total: Int = 0) {
        self.resources = resources
        self.ownerPublicAt = ownerPublicAt
        self.state = state
        self.total = total
    }

    public var magnetCount: Int { resources.filter(\.isMagnet).count }
    public var ed2kCount: Int { resources.filter(\.isEd2k).count }
    public var ownerResources: [JavJavcosmosLink] { resources.filter(\.isLTX) }
    public var primaryMagnet: JavJavcosmosLink? { resources.first(where: \.isMagnet) }
    public var primaryEd2k: JavJavcosmosLink? { resources.first(where: \.isEd2k) }

    /// 主推资源尚未公开时的锁定提示；拿到主推链接后返回 nil。
    public var ownerLockNotice: String? {
        guard ownerResources.isEmpty else { return nil }
        let raw = ownerPublicAt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let dateText = JavJavcosmosDate.displayText(raw)
        return dateText.isEmpty ? "站点主推资源暂未公开" : "站点主推资源将于 \(dateText) 开放"
    }
}

/// 详情 + 磁力/ed2k 的组合结果；磁力失败不阻塞详情展示。
public struct JavJavcosmosWork: Sendable {
    public let detail: JavJavcosmosDetail
    public let magnets: JavJavcosmosMagnets
    public let linkError: String?

    public init(detail: JavJavcosmosDetail, magnets: JavJavcosmosMagnets, linkError: String? = nil) {
        self.detail = detail
        self.magnets = magnets
        self.linkError = linkError
    }
}

public enum JavJavcosmosError: LocalizedError, Sendable {
    case invalidWorkID
    case login(String)
    case http(Int, String)
    case parse(String)
    case noPlayback(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidWorkID: return "javcosmos 作品 ID 无效"
        case .login(let message): return message
        case .http(let status, let message):
            return message.isEmpty ? "javcosmos 请求失败（HTTP \(status)）" : "javcosmos 请求失败（HTTP \(status)）：\(message)"
        case .parse(let message): return message
        case .noPlayback(let message): return message
        case .network(let message): return message
        }
    }
}

public enum JavJavcosmosDate {
    public static func displayText(_ raw: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: raw)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: raw)
        }
        guard let date else { return raw }
        let output = DateFormatter()
        output.locale = Locale(identifier: "zh_CN")
        output.timeZone = .current
        output.dateFormat = "yyyy-MM-dd HH:mm"
        return output.string(from: date)
    }
}

// MARK: - HTML 工具

public enum JavJavcosmosHTML {
    public static func decodeEntities(_ input: String) -> String {
        var text = input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        guard let numeric = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|\\d+);", options: []) else { return text }
        let matches = numeric.matches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length))
        for match in matches.reversed() {
            let ns = text as NSString
            guard match.numberOfRanges > 1 else { continue }
            let raw = ns.substring(with: match.range(at: 1))
            let scalar: UInt32?
            if raw.hasPrefix("x") || raw.hasPrefix("X") {
                scalar = UInt32(raw.dropFirst(), radix: 16)
            } else {
                scalar = UInt32(raw)
            }
            if let scalar, let unicode = UnicodeScalar(scalar), let range = Range(match.range, in: text) {
                text.replaceSubrange(range, with: String(unicode))
            }
        }
        return text
    }

    public static func stripTags(_ input: String) -> String {
        var text = input
        for pattern in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<[^>]+>"] {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                text = regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: " ")
            }
        }
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func matches(_ input: String, pattern: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = input as NSString
        let raw = regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        return raw.map { result in
            (0..<result.numberOfRanges).map { index in
                let range = result.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }

    public static func firstMatch(_ input: String, pattern: String) -> String {
        let rows = matches(input, pattern: pattern)
        guard let first = rows.first, first.count > 1 else { return "" }
        return first[1]
    }

    public static func allFirstMatches(_ input: String, pattern: String) -> [String] {
        matches(input, pattern: pattern).compactMap { $0.count > 1 ? $0[1] : nil }
    }
}

// MARK: - javcosmos 会话（访客门 + 账号登录 + Cookie）

/// javcosmos 本机会话：`_browse/gate` 访客门 + 账号密码登录（`signup-check` 取一次性
/// offer → `credentials` 登录）成功后保存全部 Cookie；榜单/详情/磁力/播放接口均复用。
public actor JavJavcosmosSession {
    public static let shared = JavJavcosmosSession(timeout: 25)
    public static let origin = "https://javcosmos.com"
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private var cookies: [String: String] = [:]
    private var gateReady = false
    private var loginReady = false
    private var isLoggingIn = false
    private let timeout: TimeInterval
    private let session: URLSession

    private init(timeout: TimeInterval) {
        self.timeout = timeout
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 15
        self.session = URLSession(configuration: config)
    }

    public func ensureGate(force: Bool = false) async throws {
        if gateReady && !force { return }
        guard let url = URL(string: "\(Self.origin)/_browse/gate") else {
            throw JavJavcosmosError.network("javcosmos 过门地址无效")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "x-site-gate")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue("\(Self.origin)/zones/ltx", forHTTPHeaderField: "Referer")
        let result: (status: Int, data: Data, headers: [String: String])
        do {
            result = try await send(request)
        } catch {
            throw JavJavcosmosError.network("javcosmos 过门失败：\(error.localizedDescription)")
        }
        absorb(result.headers, url: url)
        guard result.status == 204 || (result.status >= 200 && result.status < 300) else {
            throw JavJavcosmosError.http(result.status, "过门失败")
        }
        gateReady = true
    }

    public func ensureLogin(force: Bool = false) async throws {
        if loginReady && !force { return }
        if isLoggingIn {
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                if loginReady { return }
                if !isLoggingIn { break }
            }
        }
        guard !loginReady || force else { return }
        isLoggingIn = true
        defer { isLoggingIn = false }
        if force { loginReady = false }
        try await performLogin()
    }

    private func performLogin() async throws {
        try await ensureGate(force: !gateReady)
        let visit = UUID().uuidString.lowercased()
        let checkHeaders: [String: String] = [
            "X-Check-Visit": visit,
            "X-Check-Flow": "login",
            "X-Check-Event": "check_delayed",
            "X-Check-Engaged": "1",
        ]
        let check = try await postRaw(
            url: URL(string: "\(Self.origin)/api/account/signup-check")!,
            body: Data(),
            referer: "\(Self.origin)/en/auth/login",
            accept: "*/*",
            extraHeaders: checkHeaders
        )
        absorb(check.headers, url: URL(string: "\(Self.origin)/api/account/signup-check")!)
        guard check.status == 204 || (check.status >= 200 && check.status < 300) else {
            throw JavJavcosmosError.login("javcosmos 登录准备失败（HTTP \(check.status)）")
        }
        var offer = ""
        for (key, value) in check.headers where key.lowercased() == "x-login-offer" {
            offer = value
            break
        }
        guard !offer.isEmpty else {
            throw JavJavcosmosError.login("javcosmos 未返回登录凭据，请稍后重试")
        }
        let payload: [String: Any] = [
            "operation": "login",
            "username": JavJavcosmosAccount.username,
            "password": JavJavcosmosAccount.password,
            "loginOffer": offer,
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let credentialURL = URL(string: "\(Self.origin)/api/account/credentials")!
        let result = try await postRaw(
            url: credentialURL,
            body: body,
            referer: "\(Self.origin)/en/auth/login",
            accept: "application/json, text/plain, */*",
            extraHeaders: checkHeaders,
            contentType: "application/json"
        )
        absorb(result.headers, url: credentialURL)
        guard result.status == 200 else {
            throw JavJavcosmosError.login("javcosmos 登录失败（HTTP \(result.status)）")
        }
        let text = String(decoding: result.data, as: UTF8.self)
        let ok = (try? JSONSerialization.jsonObject(with: result.data)) as? [String: Any]
        let succeeded = (ok?["ok"] as? Bool) == true || text.contains("\"ok\":true")
        guard succeeded, hasAuthCookie else {
            throw JavJavcosmosError.login("javcosmos 登录未成功，账号或密码校验失败")
        }
        loginReady = true
    }

    private var hasAuthCookie: Bool {
        cookies.keys.contains { key in
            let lower = key.lowercased()
            return lower.contains("auth-token") || (lower.hasPrefix("sb-") && !lower.contains("site"))
        }
    }

    public func cookieHeader() -> String {
        cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
    }

    public func getText(url: URL, referer: String, accept: String = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8") async throws -> (status: Int, body: String) {
        let result = try await getData(url: url, referer: referer, accept: accept)
        return (result.status, String(decoding: result.data, as: UTF8.self))
    }

    public func getData(url: URL, referer: String, accept: String = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8") async throws -> (status: Int, data: Data) {
        if !gateReady { try await ensureGate() }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        let header = cookieHeader()
        if !header.isEmpty { request.setValue(header, forHTTPHeaderField: "Cookie") }
        do {
            let result = try await send(request)
            absorb(result.headers, url: url)
            return (result.status, result.data)
        } catch let error as JavJavcosmosError {
            throw error
        } catch {
            throw JavJavcosmosError.network("javcosmos 请求失败：\(error.localizedDescription)")
        }
    }

    public func postJSON(url: URL, payload: [String: Any], referer: String) async throws -> (status: Int, data: Data) {
        if !gateReady { try await ensureGate() }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let result = try await postRaw(url: url, body: body, referer: referer, accept: "application/json, text/plain, */*", extraHeaders: [:], contentType: "application/json")
        absorb(result.headers, url: url)
        return (result.status, result.data)
    }

    private func postRaw(
        url: URL,
        body: Data,
        referer: String,
        accept: String,
        extraHeaders: [String: String],
        contentType: String? = nil
    ) async throws -> (status: Int, data: Data, headers: [String: String]) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (key, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: key) }
        let header = cookieHeader()
        if !header.isEmpty { request.setValue(header, forHTTPHeaderField: "Cookie") }
        if !body.isEmpty { request.httpBody = body }
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> (status: Int, data: Data, headers: [String: String]) {
        var req = request
        req.timeoutInterval = timeout
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw JavJavcosmosError.network("javcosmos 网络请求失败：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw JavJavcosmosError.network("javcosmos 未返回 HTTP 响应")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let keyString = key as? String {
                headers[keyString] = "\(value)"
            }
        }
        return (http.statusCode, data, headers)
    }

    private func absorb(_ headers: [String: String], url: URL) {
        var fields: [String] = []
        for (key, value) in headers where key.lowercased() == "set-cookie" {
            fields.append(value)
        }
        for value in fields {
            let split = value.replacingOccurrences(of: ",(?=\\s*[A-Za-z0-9_.\\-]+=)", with: "\n", options: .regularExpression)
            for line in split.split(separator: "\n") {
                let first = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                guard let eq = first.firstIndex(of: "=") else { continue }
                let name = first[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
                let rawValue = first[first.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                if rawValue.isEmpty || rawValue == "deleted" {
                    cookies.removeValue(forKey: name)
                } else {
                    cookies[name] = rawValue
                }
            }
        }
    }
}

/// 用户提供的 javcosmos 登录账号（站点磁力接口与 LTX 专区需要登录态）。
public enum JavJavcosmosAccount {
    public static let username = "huzhongsha"
    public static let password = "syea0109@d"
}

// MARK: - 详情 / 磁力 / 播放

public enum JavJavcosmosSource {
    public static let origin = JavJavcosmosSession.origin
    private static let session = JavJavcosmosSession.shared

    // MARK: 详情 + 磁力 / ed2k

    public static func loadWork(workID rawWorkID: String, fallbackCode: String = "", fallbackTitle: String = "") async throws -> JavJavcosmosWork {
        let workID = normalizeWorkID(rawWorkID)
        guard !workID.isEmpty else { throw JavJavcosmosError.invalidWorkID }
        let workURL = URL(string: "\(origin)/work/\(workID)")!
        let magnetCode = fallbackCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "LTX-\(workID)" : fallbackCode
        // 详情 HTML 与磁力 / ed2k 接口互不依赖，并行请求，缩短详情页打开到可播放的总耗时。
        let htmlTask = Task { try await fetchWorkHTML(workID: workID, workURL: workURL) }
        let magnetTask = Task { try await fetchMagnets(workID: workID, code: magnetCode, workURL: workURL) }
        var htmlResult = try await htmlTask.value
        if htmlResult.status == 401 || htmlResult.status == 403 {
            try await session.ensureLogin(force: true)
            htmlResult = try await fetchWorkHTML(workID: workID, workURL: workURL)
        }
        guard htmlResult.status == 200 else {
            magnetTask.cancel()
            throw JavJavcosmosError.http(htmlResult.status, "作品详情读取失败")
        }
        var detail = parseWorkDetail(htmlResult.body, workID: workID)
        if detail.title.isEmpty { detail = JavJavcosmosDetail(workID: workID, code: fallbackCode, title: fallbackTitle, coverURL: "", stills: [], detailURL: workURL.absoluteString) }
        if detail.code.isEmpty { detail = JavJavcosmosDetail(workID: workID, code: fallbackCode, title: detail.title, titleJa: detail.titleJa, score: detail.score, releaseDate: detail.releaseDate, durationMinutes: detail.durationMinutes, maker: detail.maker, series: detail.series, actresses: detail.actresses, genres: detail.genres, coverURL: detail.coverURL, stills: detail.stills, detailURL: workURL.absoluteString) }
        do {
            var magnets = try await magnetTask.value
            // 列表卡片未带番号时，磁力标题先用 LTX-id 占位；详情解析出番号后替换为真实番号。
            if magnetCode.hasPrefix("LTX-"), !detail.code.isEmpty, detail.code != magnetCode {
                let links = magnets.resources.map { resource -> JavJavcosmosLink in
                    let fixedTitle = resource.title.replacingOccurrences(of: magnetCode, with: detail.code)
                    return JavJavcosmosLink(
                        link: resource.link,
                        kind: resource.kind,
                        title: fixedTitle,
                        sizeText: resource.sizeText,
                        provider: resource.provider,
                        quality: resource.quality,
                        isLTX: resource.isLTX,
                        published: resource.published,
                        tags: resource.tags
                    )
                }
                magnets = JavJavcosmosMagnets(resources: links, ownerPublicAt: magnets.ownerPublicAt, state: magnets.state, total: magnets.total)
            }
            return JavJavcosmosWork(detail: detail, magnets: magnets, linkError: nil)
        } catch {
            return JavJavcosmosWork(detail: detail, magnets: JavJavcosmosMagnets(), linkError: error.localizedDescription)
        }
    }

    private static func fetchWorkHTML(workID: String, workURL: URL) async throws -> (status: Int, body: String) {
        try await session.ensureLogin()
        return try await session.getText(url: workURL, referer: "\(origin)/zones/ltx")
    }

    private static func fetchMagnets(workID: String, code: String, workURL: URL) async throws -> JavJavcosmosMagnets {
        try await session.ensureLogin()
        let apiURL = URL(string: "\(origin)/api/works/\(workID)/magnets?v=2")!
        var result = try await session.getData(url: apiURL, referer: workURL.absoluteString, accept: "application/json, text/plain, */*")
        if result.status == 401 || result.status == 403 || isLoginFailure(result.data) {
            try await session.ensureLogin(force: true)
            result = try await session.getData(url: apiURL, referer: workURL.absoluteString, accept: "application/json, text/plain, */*")
        }
        guard result.status == 200 else {
            throw JavJavcosmosError.http(result.status, "磁力 / ed2k 读取失败")
        }
        return parseMagnets(result.data, workID: workID, code: code)
    }

    private static func isLoginFailure(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if let code = object["code"] as? String, code.lowercased() == "login" { return true }
        if let error = object["error"] as? String, error.lowercased().contains("login") { return true }
        return false
    }

    private static func normalizeWorkID(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        return digits
    }

    // MARK: 源站播放线路（prepare → sessions → 源站 HLS）

    public static func fetchPlayback(workID rawWorkID: String, code rawCode: String) async throws -> [JavStream] {
        let workID = normalizeWorkID(rawWorkID)
        guard !workID.isEmpty, let numericID = Int(workID) else { throw JavJavcosmosError.invalidWorkID }
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw JavJavcosmosError.noPlayback("缺少番号，无法解析 javcosmos 源站线路") }
        let workURL = URL(string: "\(origin)/work/\(workID)")!
        try await session.ensureLogin()

        let preparePayload: [String: Any] = ["workId": numericID, "code": code]
        var prepareResult = try await postJSONWithLogin(path: "/api/video/prepare", payload: preparePayload, referer: workURL.absoluteString)
        if prepareResult.status != 200 {
            try await session.ensureLogin(force: true)
            prepareResult = try await postJSONWithLogin(path: "/api/video/prepare", payload: preparePayload, referer: workURL.absoluteString)
        }
        guard prepareResult.status == 200 else {
            throw JavJavcosmosError.http(prepareResult.status, "源站播放准备失败")
        }
        let prepare: PrepareResponse
        do {
            prepare = try JSONDecoder().decode(PrepareResponse.self, from: prepareResult.data)
        } catch {
            throw JavJavcosmosError.parse("javcosmos 播放准备响应无法解析")
        }
        guard prepare.available != false else {
            throw JavJavcosmosError.noPlayback("javcosmos 源站当前没有可播放线路（\(prepare.status ?? "unavailable")）")
        }
        let variants = orderedVariants(prepare.variants ?? [])
        guard !variants.isEmpty else {
            throw JavJavcosmosError.noPlayback("javcosmos 源站未返回可播放版本")
        }

        var lastError: String = ""
        for variant in variants {
            do {
                let payload: [String: Any] = ["workId": numericID, "code": code, "variant": variant]
                let sessionResult = try await postJSONWithLogin(path: "/api/video/sessions", payload: payload, referer: workURL.absoluteString)
                guard sessionResult.status == 200 else {
                    lastError = "HTTP \(sessionResult.status)"
                    continue
                }
                let decoded: SessionResponse
                do {
                    decoded = try JSONDecoder().decode(SessionResponse.self, from: sessionResult.data)
                } catch {
                    lastError = "会话响应无法解析"
                    continue
                }
                guard decoded.success != false, let playlistRaw = decoded.playlistUrl, !playlistRaw.isEmpty,
                      let playlistURL = URL(string: playlistRaw, relativeTo: URL(string: origin + "/"))?.absoluteURL else {
                    lastError = decoded.error ?? "会话未返回 playlistUrl"
                    continue
                }
                let master = try await session.getText(url: playlistURL, referer: workURL.absoluteString, accept: "application/vnd.apple.mpegurl,*/*")
                guard master.status == 200, master.body.uppercased().contains("#EXTM3U") else {
                    lastError = "源站播放列表 HTTP \(master.status)"
                    continue
                }
                let picked = selectBestPlaylist(from: master.body, baseURL: playlistURL)
                guard let selectedURL = picked.url else {
                    lastError = "源站播放列表无可用清晰度"
                    continue
                }
                let cookie = await session.cookieHeader()
                var headers: [String: String] = [
                    "User-Agent": JavJavcosmosSession.userAgent,
                    "Referer": workURL.absoluteString,
                    "Origin": origin,
                    "Accept": "*/*",
                ]
                if !cookie.isEmpty { headers["Cookie"] = cookie }
                let label = variantLabel(variant)
                let stream = JavStream(
                    id: "javcosmos-\(workID)-\(variant)",
                    title: "javcosmos 源站 · \(label)",
                    urlString: selectedURL.absoluteString,
                    kind: "m3u8",
                    container: "",
                    headers: headers,
                    preview: false,
                    playbackSource: .javPlayPro,
                    quality: picked.height > 0 ? JavQualityProbe.label(width: 0, height: picked.height) : "未知"
                )
                return [stream]
            } catch {
                lastError = error.localizedDescription
            }
        }
        throw JavJavcosmosError.noPlayback("javcosmos 源站线路解析失败：\(lastError.isEmpty ? "未知错误" : lastError)")
    }

    private static func postJSONWithLogin(path: String, payload: [String: Any], referer: String) async throws -> (status: Int, data: Data) {
        let url = URL(string: origin + path)!
        var result = try await session.postJSON(url: url, payload: payload, referer: referer)
        if result.status == 401 || result.status == 403 || isLoginFailure(result.data) {
            try await session.ensureLogin(force: true)
            result = try await session.postJSON(url: url, payload: payload, referer: referer)
        }
        return result
    }

    private static func orderedVariants(_ variants: [String]) -> [String] {
        let preferred = ["uncensored-leak", "standard"]
        var result: [String] = []
        for item in preferred where variants.contains(item) { result.append(item) }
        for item in variants where !result.contains(item) && !item.isEmpty { result.append(item) }
        return result
    }

    private static func variantLabel(_ variant: String) -> String {
        switch variant.lowercased() {
        case "uncensored-leak": return "无码流出版"
        case "standard": return "普通版"
        default: return variant
        }
    }

    private struct PrepareResponse: Decodable {
        let available: Bool?
        let status: String?
        let variants: [String]?
    }

    private struct SessionResponse: Decodable {
        let success: Bool?
        let playlistUrl: String?
        let variant: String?
        let error: String?
    }

    /// 从 master m3u8 选出分辨率最高的 variant URL；若无 master，直接返回传入地址。
    private static func selectBestPlaylist(from text: String, baseURL: URL) -> (url: URL?, height: Int) {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var bestHeight = 0
        var bestURL: URL?
        var pendingHeight = 0
        for line in lines {
            if line.uppercased().hasPrefix("#EXT-X-STREAM-INF") {
                let heightText = JavJavcosmosHTML.firstMatch(line, pattern: "RESOLUTION=\\d+x(\\d+)")
                pendingHeight = Int(heightText) ?? 0
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if pendingHeight > 0, let url = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                if pendingHeight > bestHeight {
                    bestHeight = pendingHeight
                    bestURL = url
                }
            }
            pendingHeight = 0
        }
        if let bestURL { return (bestURL, bestHeight) }
        return (baseURL, 0)
    }

    // MARK: 详情 HTML 解析（对齐 MOM-Cloud ltxHighlights 解析口径）

    public static func parseWorkDetail(_ html: String, workID: String) -> JavJavcosmosDetail {
        let headerHTML = JavJavcosmosHTML.firstMatch(html, pattern: "<header[^>]*class=\"[^\"]*catalogue-heading[^\"]*\"[^>]*>[\\s\\S]*?<h1\\b[^>]*>([\\s\\S]*?)</h1>")
        let code = JavJavcosmosHTML.stripTags(JavJavcosmosHTML.firstMatch(headerHTML, pattern: "<strong\\b[^>]*>([\\s\\S]*?)</strong>"))
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        let title = JavJavcosmosHTML.stripTags(JavJavcosmosHTML.firstMatch(headerHTML, pattern: "<span\\b[^>]*>([\\s\\S]*?)</span>"))
        let factsHTML = JavJavcosmosHTML.firstMatch(html, pattern: "<section[^>]*class=\"[^\"]*detail-facts[^\"]*\"[^>]*>([\\s\\S]*?)</section>")
        let facts = parseFacts(factsHTML)
        let codeFromFacts = (facts["番号"] ?? "").replacingOccurrences(of: "复制", with: "").replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        var finalCode = code.isEmpty ? codeFromFacts : code
        if finalCode.isEmpty { finalCode = "LTX-\(workID)" }

        let stillsSection = JavJavcosmosHTML.firstMatch(html, pattern: "<section[^>]*class=\"[^\"]*work-stills[^\"]*\"[^>]*>([\\s\\S]*?)</section>")
        var stillCandidates: [String] = []
        if !stillsSection.isEmpty {
            let patterns = [
                "(?:href|src)=\"(https://[^\"]+?\\.(?:jpe?g|webp)(?:\\?[^\"]*)?)\"",
            ]
            for pattern in patterns {
                let found = JavJavcosmosHTML.allFirstMatches(stillsSection, pattern: pattern).map(JavJavcosmosHTML.decodeEntities)
                stillCandidates.append(contentsOf: found)
            }
        }
        if stillCandidates.isEmpty {
            let rows = JavJavcosmosHTML.matches(html, pattern: "(https://awsimgsrc\\.dmm\\.co\\.jp/pics_dig/digital/video/[a-z0-9]+/[a-z0-9]+jp-(\\d+)\\.jpg)")
            let indexed = rows.compactMap { row -> (Int, String)? in
                guard row.count > 2 else { return nil }
                return (Int(row[2]) ?? 999, JavJavcosmosHTML.decodeEntities(row[1]))
            }.sorted { $0.0 < $1.0 }.map(\.1)
            stillCandidates = indexed
        }
        var stills: [String] = []
        var seenStills = Set<String>()
        let sortedStills = stillCandidates.map { url -> (Int, String) in
            let orderText = JavJavcosmosHTML.firstMatch(url, pattern: "jp-(\\d+)\\.")
            return (Int(orderText) ?? 999, url)
        }.sorted { $0.0 < $1.0 }.map(\.1)
        for url in sortedStills where !url.isEmpty && seenStills.insert(url).inserted {
            stills.append(url)
            if stills.count >= 24 { break }
        }

        let titleJaRaw = JavJavcosmosHTML.stripTags(JavJavcosmosHTML.firstMatch(html, pattern: "<p[^>]*class=\"[^\"]*work-title-original[^\"]*\"[^>]*>([\\s\\S]*?)</p>"))
        let titleJa = titleJaRaw.replacingOccurrences(of: "^日文原名\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        let coverFromDetail = JavJavcosmosHTML.decodeEntities(JavJavcosmosHTML.firstMatch(html, pattern: "<div[^>]*class=\"[^\"]*detail-cover[^\"]*\"[^>]*>[\\s\\S]*?<img\\b[^>]*src=\"([^\"]+)\""))
        let coverFromOG = JavJavcosmosHTML.decodeEntities(JavJavcosmosHTML.firstMatch(html, pattern: "<meta[^>]*property=\"og:image\"[^>]*content=\"([^\"]+)\""))
        let cover = coverFromDetail.isEmpty ? coverFromOG : coverFromDetail
        let score = Double(JavJavcosmosHTML.firstMatch(html, pattern: "class=\"rating-value\"[^>]*>\\s*([0-9]+(?:\\.[0-9]+)?)\\s*<")) ?? 0
        let actresses = parseActresses(facts["出演者"] ?? "")
        let genres = unique((facts["类别"] ?? "").components(separatedBy: .whitespaces).filter { !$0.isEmpty })
        return JavJavcosmosDetail(
            workID: workID,
            code: finalCode,
            title: title,
            titleJa: titleJa,
            score: score,
            releaseDate: facts["发售日期"] ?? "",
            durationMinutes: parseLeadingInt(facts["时长"] ?? ""),
            maker: facts["制作片商"] ?? "",
            series: facts["系列"] ?? "",
            actresses: actresses,
            genres: genres,
            coverURL: cover,
            stills: stills,
            detailURL: "\(origin)/work/\(workID)"
        )
    }

    private static func parseFacts(_ html: String) -> [String: String] {
        var result: [String: String] = [:]
        for row in JavJavcosmosHTML.matches(html, pattern: "<dt\\b[^>]*>([\\s\\S]*?)</dt>\\s*<dd\\b[^>]*>([\\s\\S]*?)</dd>") {
            guard row.count > 2 else { continue }
            let key = JavJavcosmosHTML.stripTags(row[1]).replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            let value = JavJavcosmosHTML.stripTags(row[2])
            if !key.isEmpty && result[key] == nil { result[key] = value }
        }
        return result
    }

    private static func parseActresses(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        let femalePart = raw.components(separatedBy: "♂").first ?? raw
        let cleaned = femalePart.replacingOccurrences(of: "[♀︎\u{2640}\u{FE0E}]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "写真集", with: " ")
        let parts = cleaned.components(separatedBy: .whitespaces).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 32 }
        return unique(parts)
    }

    private static func parseLeadingInt(_ raw: String) -> Int {
        Int(JavJavcosmosHTML.firstMatch(raw, pattern: "(\\d+)")) ?? 0
    }

    private static func unique(_ values: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted { result.append(trimmed) }
        }
        return result
    }

    // MARK: 磁力 / ed2k JSON 解析

    private struct MagnetsEnvelope: Decodable {
        let state: String?
        let items: [MagnetItem]?
        let owner: Owner?
        let ownerPublicAt: String?
        let total: Int?
        let error: String?
        let code: String?

        struct MagnetItem: Decodable {
            let hash: String?
            let title: String?
            let size: String?
            let published: String?
            let magnet: String?
            let ed2k: String?
            let source: String?
            let quality: String?
            let uncensored: Bool?
            let subtitle: Bool?
            let isLtx: Bool?
            let provider: String?

            enum CodingKeys: String, CodingKey {
                case hash, title, size, published, magnet, ed2k, source, quality, uncensored, subtitle, isLtx, provider
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                hash = try? c.decodeIfPresent(String.self, forKey: .hash)
                title = try? c.decodeIfPresent(String.self, forKey: .title)
                size = try? c.decodeIfPresent(String.self, forKey: .size)
                published = try? c.decodeIfPresent(String.self, forKey: .published)
                magnet = try? c.decodeIfPresent(String.self, forKey: .magnet)
                ed2k = try? c.decodeIfPresent(String.self, forKey: .ed2k)
                source = try? c.decodeIfPresent(String.self, forKey: .source)
                quality = try? c.decodeIfPresent(String.self, forKey: .quality)
                uncensored = try? c.decodeIfPresent(Bool.self, forKey: .uncensored)
                subtitle = try? c.decodeIfPresent(Bool.self, forKey: .subtitle)
                isLtx = try? c.decodeIfPresent(Bool.self, forKey: .isLtx)
                provider = try? c.decodeIfPresent(String.self, forKey: .provider)
            }
        }

        struct Owner: Decodable {
            let size: String?
            let date: String?
            let magnet: String?
            let ed2k: String?
        }

        enum CodingKeys: String, CodingKey {
            case state, items, owner, ownerPublicAt, total, error, code
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = try? c.decodeIfPresent(String.self, forKey: .state)
            items = try? c.decodeIfPresent([MagnetItem].self, forKey: .items)
            owner = try? c.decodeIfPresent(Owner.self, forKey: .owner)
            ownerPublicAt = try? c.decodeIfPresent(String.self, forKey: .ownerPublicAt)
            total = try? c.decodeIfPresent(Int.self, forKey: .total)
            error = try? c.decodeIfPresent(String.self, forKey: .error)
            code = try? c.decodeIfPresent(String.self, forKey: .code)
        }
    }

    public static func parseMagnets(_ data: Data, workID: String, code: String) -> JavJavcosmosMagnets {
        let envelope: MagnetsEnvelope
        do {
            envelope = try JSONDecoder().decode(MagnetsEnvelope.self, from: data)
        } catch {
            return JavJavcosmosMagnets(resources: [], ownerPublicAt: "", state: "parse_error", total: 0)
        }
        if let codeValue = envelope.code, codeValue.lowercased() == "login" {
            return JavJavcosmosMagnets(resources: [], ownerPublicAt: "", state: "login_required", total: 0)
        }
        let displayCode = code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "LTX-\(workID)" : code
        var combined: [(order: Int, link: JavJavcosmosLink)] = []
        var order = 0
        if let owner = envelope.owner {
            let ownerSize = (owner.size ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ownerDate = owner.date ?? ""
            for (field, raw) in [("magnet", owner.magnet ?? ""), ("ed2k", owner.ed2k ?? "")] {
                let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !link.isEmpty else { continue }
                let kind = linkKind(link, fallback: field)
                let resource = JavJavcosmosLink(
                    link: link,
                    kind: kind,
                    title: "\(displayCode) · LTX 无码（推荐）",
                    sizeText: ownerSize,
                    provider: "ltx",
                    quality: "LTX",
                    isLTX: true,
                    published: ownerDate,
                    tags: ["LTX 推荐"]
                )
                combined.append((order, resource))
                order += 1
            }
        }
        for item in envelope.items ?? [] {
            let magnet = (item.magnet ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ed2k = (item.ed2k ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let link = magnet.isEmpty ? ed2k : magnet
            guard !link.isEmpty else { continue }
            let kind = linkKind(link, fallback: magnet.isEmpty ? "ed2k" : "magnet")
            let provider = (item.provider ?? "sukebei").trimmingCharacters(in: .whitespacesAndNewlines)
            let text = "\(provider) \(item.source ?? "") \(item.title ?? "")".lowercased()
            let isLTX = item.isLtx == true || text.contains("ltx")
            var tags: [String] = []
            if isLTX { tags.append("LTX") }
            if let quality = item.quality, !quality.isEmpty { tags.append(quality) }
            if item.subtitle == true { tags.append("中文字幕") }
            if item.uncensored == true { tags.append("无码") }
            let resource = JavJavcosmosLink(
                link: link,
                kind: kind,
                title: (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                sizeText: (item.size ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                provider: provider,
                quality: (item.quality ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                isLTX: isLTX,
                published: item.published ?? "",
                tags: unique(tags)
            )
            combined.append((order, resource))
            order += 1
        }
        combined.sort { lhs, rhs in
            let lp = resourcePriority(lhs.link)
            let rp = resourcePriority(rhs.link)
            if lp != rp { return lp < rp }
            return lhs.order < rhs.order
        }
        var seen = Set<String>()
        var resources: [JavJavcosmosLink] = []
        for entry in combined where !entry.link.link.isEmpty {
            if seen.insert(entry.link.link).inserted { resources.append(entry.link) }
        }
        return JavJavcosmosMagnets(
            resources: resources,
            ownerPublicAt: envelope.ownerPublicAt ?? "",
            state: envelope.state ?? "",
            total: envelope.total ?? resources.count
        )
    }

    private static func linkKind(_ link: String, fallback: String) -> String {
        let lower = link.lowercased()
        if lower.hasPrefix("magnet:") { return "magnet" }
        if lower.hasPrefix("ed2k:") { return "ed2k" }
        return fallback.lowercased() == "ed2k" ? "ed2k" : "magnet"
    }

    private static func resourcePriority(_ link: JavJavcosmosLink) -> Int {
        if link.isLTX && link.isMagnet { return 0 }
        if link.isLTX && link.isEd2k { return 1 }
        if link.isMagnet { return 2 }
        if link.isEd2k { return 3 }
        return 4
    }
}
