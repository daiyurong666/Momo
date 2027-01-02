import Foundation
import MOMDesign
#if canImport(MOMGate)
import MOMGate
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Compression)
import Compression
#endif

/// LTX（ltxlib.dpdns.org）加密 API 客户端。
/// 协议：/api/crypto/session 交换 P-256 ECDH 公钥 → HKDF-SHA256 → AES-256-GCM 解密业务响应；
/// 428 cryptoSession 时自动重建会话重试一次；Cookie 仅由服务器 /api/crypto/session 设置 ltx_crypto（Path=/api）。
public actor LTXClient {
    public static let baseURLString = "https://ltxlib.dpdns.org"
    public static let origin = "https://ltxlib.dpdns.org"
    public static let cryptoInfoPrefix = "ltx-api-response-v1"

    /// 与过门 WKWebView 一致的 Safari UA，不带应用尾巴。
    public static var defaultUserAgent: String {
        #if canImport(MOMGate)
        return MOMBrowserIdentity.safariUserAgent(forHost: "ltxlib.dpdns.org")
        #else
        return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        #endif
    }

    private let cookieHeader: String
    private let userAgent: String
    private let urlSession: URLSession
    private var jar: LTXCookieJar

    public init(cookieHeader: String, userAgent: String, urlSession: URLSession? = nil) {
        self.cookieHeader = cookieHeader
        self.userAgent = userAgent
        self.jar = LTXCookieJar(header: cookieHeader)
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 90
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            self.urlSession = LTXProxySupport.makeSession(configuration: config)
        }
    }

    // MARK: - 公开业务方法

    public func fetchPage(offset: Int = 0, limit: Int = 60) async throws -> LTXCatalogPage {
        let query = [URLQueryItem(name: "limit", value: String(max(1, min(limit, 200)))), URLQueryItem(name: "offset", value: String(max(0, offset)))]
        let json = try await authorizedJSON(method: "GET", path: "/api/items", query: query, body: nil)
        guard let page = LTXModels.page(from: json) else {
            throw LTXError.invalidResponse("/api/items 缺少 items/total")
        }
        return page
    }

    public func fetchItem(code: String) async throws -> LTXItem? {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return nil }
        let body: [String: Any] = ["wantCodes": [normalized], "status": "all", "metadata": true, "limit": 1]
        let json = try await authorizedJSON(method: "POST", path: "/api/items/query", query: [], body: body)
        let items = json["items"] as? [[String: Any]] ?? []
        if let exact = items.first(where: { LTXJSON.string($0["code"]).uppercased() == normalized }),
           let item = LTXItem(dictionary: exact) {
            return item
        }
        return items.compactMap { LTXItem(dictionary: $0) }.first
    }

    public func fetchItems(codes: [String]) async throws -> [LTXItem] {
        let wanted = codes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return [] }
        var output: [LTXItem] = []
        var index = 0
        while index < wanted.count {
            let chunk = Array(wanted[index..<min(index + 50, wanted.count)])
            let body: [String: Any] = ["wantCodes": chunk, "status": "all", "metadata": true, "limit": chunk.count]
            let json = try await authorizedJSON(method: "POST", path: "/api/items/query", query: [], body: body)
            let items = (json["items"] as? [[String: Any]] ?? []).compactMap { LTXItem(dictionary: $0) }
            output.append(contentsOf: items)
            index += chunk.count
        }
        return output
    }

    // MARK: - 加密会话 + 请求

    #if canImport(CryptoKit)
    private struct CryptoContext {
        let sid: String
        let key: SymmetricKey
        let expiresAt: TimeInterval
    }

    private var cryptoContext: CryptoContext?

    private func authorizedJSON(method: String, path: String, query: [URLQueryItem], body: [String: Any]?) async throws -> [String: Any] {
        for attempt in 0..<2 {
            if cryptoContext == nil || (cryptoContext?.expiresAt ?? 0) < Date().timeIntervalSince1970 + 5 {
                try await establishCryptoSession()
            }
            guard let context = cryptoContext else { throw LTXError.cryptoUnavailable }
            let pathWithQuery = path + LTXClient.queryString(query)
            let rid = LTXBase64.urlSafeEncode(LTXBase64.randomBytes(16))
            var headers: [String: String] = [
                "X-LTX-Session": context.sid,
                "X-LTX-Request": rid,
                "Accept": body == nil ? "application/json, application/vnd.ltx.encrypted+json" : "application/json, application/vnd.ltx.encrypted+json"
            ]
            let payload: Data? = body.map { (try? JSONSerialization.data(withJSONObject: $0, options: [])) ?? Data("{}".utf8) }
            if payload != nil { headers["Content-Type"] = "application/json" }
            let response = try await rawRequest(method: method, pathWithQuery: pathWithQuery, headers: headers, body: payload)
            if response.status == 428 {
                cryptoContext = nil
                if attempt == 0 { continue }
                throw LTXError.server(status: 428, message: "cryptoSession")
            }
            if response.status == 401 || response.status == 403 {
                let text = String(data: response.data, encoding: .utf8) ?? ""
                throw LTXError.server(status: response.status, message: String(text.prefix(160)))
            }
            let contentType = response.contentType.lowercased()
            if contentType.contains("application/vnd.ltx.encrypted+json") {
                let plain = try decryptEnvelope(response.data, context: context, method: method, pathWithQuery: pathWithQuery, status: response.status)
                guard let json = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
                    throw LTXError.invalidResponse("解密后的响应不是 JSON 对象")
                }
                return json
            }
            if (200...299).contains(response.status) {
                guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
                    let text = String(data: response.data, encoding: .utf8) ?? ""
                    throw LTXError.invalidResponse("期望 JSON / 加密响应，实际：\(text.prefix(120))")
                }
                return json
            }
            let text = String(data: response.data, encoding: .utf8) ?? ""
            throw LTXError.server(status: response.status, message: String(text.prefix(160)))
        }
        throw LTXError.cryptoUnavailable
    }

    private func establishCryptoSession() async throws {
        let privateKey = P256.KeyAgreement.PrivateKey()
        let publicData = privateKey.publicKey.x963Representation
        let publicKey = LTXBase64.urlSafeEncode(publicData)
        let body = try JSONSerialization.data(withJSONObject: ["v": 1, "publicKey": publicKey], options: [])
        let headers = ["Content-Type": "application/json", "Accept": "application/json, application/vnd.ltx.encrypted+json"]
        let response = try await rawRequest(method: "POST", pathWithQuery: "/api/crypto/session", headers: headers, body: body)
        guard (200...299).contains(response.status) else {
            let text = String(data: response.data, encoding: .utf8) ?? ""
            throw LTXError.server(status: response.status, message: String(text.prefix(160)))
        }
        guard let dict = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            throw LTXError.invalidResponse("/api/crypto/session 返回非 JSON")
        }
        let sid = LTXJSON.string(dict["sid"])
        let serverPublicText = LTXJSON.string(dict["publicKey"])
        let saltText = LTXJSON.string(dict["salt"])
        guard !sid.isEmpty, let serverPublicData = LTXBase64.urlSafeDecode(serverPublicText), let saltData = LTXBase64.urlSafeDecode(saltText) else {
            throw LTXError.invalidResponse("/api/crypto/session 缺少 sid / publicKey / salt")
        }
        let peerKey: P256.KeyAgreement.PublicKey
        do {
            peerKey = try P256.KeyAgreement.PublicKey(x963Representation: serverPublicData)
        } catch {
            throw LTXError.invalidResponse("LTX 服务器公钥无效：\(error.localizedDescription)")
        }
        let key: SymmetricKey
        do {
            let shared = try privateKey.sharedSecretFromKeyAgreement(with: peerKey)
            let info = Data("\(LTXClient.cryptoInfoPrefix):\(sid)".utf8)
            key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: saltData, sharedInfo: info, outputByteCount: 32)
        } catch {
            throw LTXError.invalidResponse("LTX ECDH/HKDF 失败：\(error.localizedDescription)")
        }
        let expiresRaw = LTXJSON.double(dict["expiresAt"])
        let expiresAt: TimeInterval
        if expiresRaw > 10_000_000_000 { expiresAt = expiresRaw / 1000.0 } else if expiresRaw > 0 { expiresAt = expiresRaw } else { expiresAt = Date().timeIntervalSince1970 + 1800 }
        cryptoContext = CryptoContext(sid: sid, key: key, expiresAt: expiresAt)
        MOMRuntimeLog.log("[LTX] 加密会话已建立 sid=\(sid.prefix(8)) cookies=\(jar.cookieNames)")
    }

    private func decryptEnvelope(_ data: Data, context: CryptoContext, method: String, pathWithQuery: String, status: Int) throws -> Data {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LTXError.invalidResponse("加密响应不是 JSON 对象")
        }
        let sid = LTXJSON.string(envelope["sid"])
        let rid = LTXJSON.string(envelope["rid"])
        let encoding = LTXJSON.string(envelope["encoding"])
        let ivText = LTXJSON.string(envelope["iv"])
        let bodyText = LTXJSON.string(envelope["body"])
        guard let ivData = LTXBase64.urlSafeDecode(ivText), let combined = LTXBase64.urlSafeDecode(bodyText) else {
            throw LTXError.invalidResponse("加密响应缺少 iv / body")
        }
        guard combined.count > 16 else {
            throw LTXError.invalidResponse("加密响应 body 长度不足")
        }
        let ciphertext = combined.prefix(combined.count - 16)
        let tag = combined.suffix(16)
        let aadString = "["
            + LTXClient.jsonString("\(LTXClient.cryptoInfoPrefix)")
            + "," + LTXClient.jsonString(sid)
            + "," + LTXClient.jsonString(rid)
            + "," + LTXClient.jsonString(method.uppercased())
            + "," + LTXClient.jsonString(pathWithQuery)
            + "," + String(status)
            + "," + LTXClient.jsonString(encoding)
            + "]"
        let aad = Data(aadString.utf8)
        do {
            let nonce = try AES.GCM.Nonce(data: ivData)
            let sealed = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plain = try AES.GCM.open(sealed, using: context.key, authenticating: aad)
            if encoding == "gzip" {
                return try LTXGzip.decompress(plain)
            }
            return plain
        } catch {
            throw LTXError.invalidResponse("AES-GCM 解密失败：\(error.localizedDescription)")
        }
    }

    #else
    private func authorizedJSON(method: String, path: String, query: [URLQueryItem], body: [String: Any]?) async throws -> [String: Any] {
        throw LTXError.cryptoUnavailable
    }
    #endif

    private struct RawHTTPResponse {
        let status: Int
        let data: Data
        let contentType: String
        let allHeaders: [String: String]
    }

    private func rawRequest(method: String, pathWithQuery: String, headers: [String: String], body: Data?) async throws -> RawHTTPResponse {
        guard let url = URL(string: LTXClient.baseURLString + pathWithQuery) else {
            throw LTXError.invalidInputURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.httpBody = body
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(LTXClient.origin, forHTTPHeaderField: "Origin")
        request.setValue(LTXClient.origin + "/", forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        let cookie = jar.header(forPath: url.path.isEmpty ? "/" : url.path)
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let (data, response) = try await urlSession.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw LTXError.invalidResponse("LTX 返回非 HTTP 响应")
                }
                jar.absorb(headers: http.allHeaderFields, for: url)
                var flat: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    flat[String(describing: key)] = String(describing: value)
                }
                let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
                return RawHTTPResponse(status: http.statusCode, data: data, contentType: contentType, allHeaders: flat)
            } catch let error as LTXError {
                throw error
            } catch {
                lastError = error
                if attempt == 0 { try? await Task.sleep(nanoseconds: 280_000_000) }
            }
        }
        throw LTXError.network(lastError?.localizedDescription ?? "未知错误")
    }

    private static func queryString(_ items: [URLQueryItem]) -> String {
        guard !items.isEmpty else { return "" }
        var components = URLComponents()
        components.queryItems = items
        let query = components.percentEncodedQuery ?? ""
        return query.isEmpty ? "" : "?" + query
    }

    /// AAD 中的字符串必须与服务器口径一致：斜杠不转义（JSONEncoder 会输出 \/，导致 AES-GCM 校验失败）。
    private static func jsonString(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if scalar.value < 0x20 {
                    escaped += String(format: "\\u%04x", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"" + escaped + "\""
    }
}

// MARK: - Base64URL

public enum LTXBase64 {
    public static func urlSafeEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func urlSafeDecode(_ text: String) -> Data? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        return Data(base64Encoded: value)
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for index in 0..<count { bytes[index] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }
}

// MARK: - Cookie Jar

/// 手动维护 Cookie 路径：保留 ltx_pass / cf_clearance，并接收 /api/crypto/session 设置的 ltx_crypto（Path=/api）。
struct LTXCookieJar {
    private struct Entry {
        var value: String
        var path: String
    }
    private var entries: [String: Entry] = [:]

    init(header: String) {
        for part in header.split(separator: ";") {
            let pieces = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count == 2 else { continue }
            let name = pieces[0]
            // 不预设 ltx_crypto：必须让 /api/crypto/session 自己下发 Path=/api，避免重复路径导致 428。
            if name == "ltx_crypto" { continue }
            entries[name] = Entry(value: pieces[1], path: "/")
        }
    }

    var cookieNames: String {
        entries.keys.sorted().joined(separator: ",")
    }

    mutating func absorb(headers: [AnyHashable: Any], for url: URL) {
        for (key, value) in headers {
            let name = String(describing: key)
            guard name.lowercased() == "set-cookie" else { continue }
            parseSetCookie(String(describing: value), url: url)
        }
    }

    private mutating func parseSetCookie(_ raw: String, url: URL) {
        // 有些平台会把多条 Set-Cookie 用逗号拼在一起；按 "name=value" 起始片段拆分。
        let parts = raw.components(separatedBy: ", ")
        for part in parts {
            let segments = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = segments.first, let eq = first.firstIndex(of: "=") else { continue }
            let name = String(first[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(first[first.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(" ") else { continue }
            var path = defaultPath(for: url)
            for segment in segments.dropFirst() {
                let lower = segment.lowercased()
                if lower.hasPrefix("path=") {
                    path = String(segment.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                }
            }
            if path.isEmpty { path = "/" }
            entries[name] = Entry(value: value, path: path)
        }
    }

    private func defaultPath(for url: URL) -> String {
        let full = url.path.isEmpty ? "/" : url.path
        guard full != "/" else { return "/" }
        if let slash = full.lastIndex(of: "/") {
            let parent = String(full[..<slash])
            return parent.isEmpty ? "/" : parent
        }
        return "/"
    }

    func header(forPath path: String) -> String {
        let target = path.isEmpty ? "/" : path
        var pieces: [String] = []
        for name in entries.keys.sorted() {
            guard let entry = entries[name] else { continue }
            if target == entry.path || target.hasPrefix(entry.path == "/" ? "/" : entry.path + "/") || entry.path == "/" {
                pieces.append("\(name)=\(entry.value)")
            }
        }
        return pieces.joined(separator: "; ")
    }
}

// MARK: - Gzip

enum LTXGzip {
    static func decompress(_ data: Data) throws -> Data {
        #if canImport(Compression)
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 0x08 else {
            throw LTXError.invalidResponse("响应声明 gzip 但数据头无效")
        }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {
            guard offset + 2 <= bytes.count else { throw LTXError.invalidResponse("gzip FEXTRA 截断") }
            let xlen = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if flags & 0x08 != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 }
        guard offset < bytes.count - 8 else { throw LTXError.invalidResponse("gzip 数据截断") }
        let trailerStart = bytes.count - 8
        let isize = UInt32(bytes[trailerStart + 4])
            | (UInt32(bytes[trailerStart + 5]) << 8)
            | (UInt32(bytes[trailerStart + 6]) << 16)
            | (UInt32(bytes[trailerStart + 7]) << 24)
        guard isize > 0 else { return Data() }
        let deflated = Array(bytes[offset..<trailerStart])
        var output = [UInt8](repeating: 0, count: Int(isize))
        let scratchSize = compression_decode_scratch_buffer_size(COMPRESSION_ZLIB)
        var scratch = [UInt8](repeating: 0, count: max(scratchSize, 1))
        let decoded: Int = deflated.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                scratch.withUnsafeMutableBufferPointer { scr in
                    compression_decode_buffer(dst.baseAddress!, Int(isize), src.baseAddress!, deflated.count, scr.baseAddress!, COMPRESSION_ZLIB)
                }
            }
        }
        guard decoded > 0 else { throw LTXError.invalidResponse("gzip 解压失败") }
        return Data(output.prefix(decoded))
        #else
        throw LTXError.cryptoUnavailable
        #endif
    }
}

private extension LTXError {
    static var invalidInputURL: LTXError { .invalidResponse("无效的 LTX 接口地址") }
}