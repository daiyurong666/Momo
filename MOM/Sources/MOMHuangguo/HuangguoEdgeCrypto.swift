import Foundation
import CryptoKit

// MARK: - dx150-edge-v1 协议
/// 5.1 `PeachHuangguoEdgeCrypto` 的 Swift 等价实现。
/// ECDH P-256 → HKDF-SHA256 → AES-256-GCM；nonce 固定 12 字节，后 4 字节为大端 seq。
enum HGEdgeScope: Int, CaseIterable {
    case `public` = 0
    case dynamic = 1
    case playback = 2
    case user = 3

    var name: String {
        switch self {
        case .public: return "public"
        case .dynamic: return "dynamic"
        case .playback: return "playback"
        case .user: return "user"
        }
    }
}

enum HGEdgeError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let text): return text
        }
    }
}

struct HGEdgeHandshake {
    let privateKey: P256.KeyAgreement.PrivateKey
    let hello: [String: Any]

    init() {
        let key = P256.KeyAgreement.PrivateKey()
        privateKey = key
        hello = [
            "v": 1,
            "type": "hello",
            "client_pub": HGEdgeCrypto.base64URL(key.publicKey.x963Representation),
        ]
    }
}

struct HGEdgeSession {
    private let requestKey: Data
    private let responseKey: Data
    private let info: String
    private let kid: String
    private let sid: String
    private let clockOffset: Int64
    private let expiresAt: Int64
    private var sequence: UInt32 = 0

    static let maximumSequence: UInt32 = 16_384

    var isFresh: Bool {
        let now = Int64(Date().timeIntervalSince1970)
        return expiresAt > now + 5 && sequence < Self.maximumSequence
    }

    init(responseText: String, scope: HGEdgeScope, handshake: HGEdgeHandshake) throws {
        guard let data = responseText.data(using: .utf8),
              let hello = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HGEdgeError.invalid("握手响应格式无效")
        }
        let v = (hello["v"] as? NSNumber)?.intValue ?? 0
        let kind = hello["type"] as? String ?? ""
        let kid = hello["kid"] as? String ?? ""
        let sid = hello["sid"] as? String ?? ""
        let site = hello["site"] as? String ?? ""
        guard v == 1, kind == "hello", !kid.isEmpty, sid.count >= 16, sid.count <= 128, !site.isEmpty else {
            throw HGEdgeError.invalid("握手响应参数无效")
        }
        let serverTime = (hello["server_time"] as? NSNumber)?.int64Value ?? 0
        let serverExpires = (hello["expires_at"] as? NSNumber)?.int64Value ?? 0
        guard serverExpires > serverTime, serverExpires - serverTime <= 600 else {
            throw HGEdgeError.invalid("握手有效期无效")
        }
        guard let serverPubText = hello["server_pub"] as? String,
              let serverPubData = HGEdgeCrypto.base64URLDecode(serverPubText),
              serverPubData.count == 65,
              let saltText = hello["salt"] as? String,
              let salt = HGEdgeCrypto.base64URLDecode(saltText),
              salt.count == 32 else {
            throw HGEdgeError.invalid("握手公钥/盐值无效")
        }
        let serverPublic = try P256.KeyAgreement.PublicKey(x963Representation: serverPubData)
        let shared = try handshake.privateKey.sharedSecretFromKeyAgreement(with: serverPublic)
        let sharedData = shared.withUnsafeBytes { Data($0) }
        let info = [HGEdgeCrypto.protocolName, scope.name, site, kid, sid].joined(separator: "\n")
        let prk = HKDF<SHA256>.extract(
            inputKeyMaterial: SymmetricKey(data: sharedData),
            salt: salt
        )
        func expand(_ suffix: String) -> Data {
            let key = HKDF<SHA256>.expand(
                pseudoRandomKey: prk,
                info: Data((info + suffix).utf8),
                outputByteCount: 32
            )
            return key.withUnsafeBytes { Data($0) }
        }
        requestKey = expand("\nreq")
        responseKey = expand("\nres")
        self.info = info
        self.kid = kid
        self.sid = sid
        let local = Int64(Date().timeIntervalSince1970)
        clockOffset = serverTime - local
        expiresAt = local + (serverExpires - serverTime)
    }

    mutating func encrypt(envelope: [String: Any], token: String?) throws -> (payload: [String: Any], seq: UInt32, ts: Int64) {
        let next = sequence + 1
        guard next <= Self.maximumSequence else { throw HGEdgeError.invalid("session_expired") }
        sequence = next
        let now = Int64(Date().timeIntervalSince1970) + clockOffset
        var packet: [String: Any] = ["request": envelope]
        if let token, !token.isEmpty, !info.hasPrefix("\(HGEdgeCrypto.protocolName)\npublic\n") {
            packet["authorization"] = "Bearer \(token)"
        }
        let plain = try JSONSerialization.data(withJSONObject: packet, options: [])
        let aad = "\(info)\nreq\n\(next)\n\(now)"
        let nonce = HGEdgeCrypto.nonce(sequence: next)
        let sealed = try HGEdgeCrypto.seal(
            plaintext: plain,
            key: requestKey,
            nonce: nonce,
            aad: Data(aad.utf8)
        )
        return ([
            "v": 1,
            "type": "call",
            "kid": kid,
            "sid": sid,
            "seq": Int(next),
            "ts": now,
            "ciphertext": HGEdgeCrypto.base64URL(sealed),
        ], next, now)
    }

    func decrypt(responseText: String, seq: UInt32, ts: Int64) throws -> [String: Any] {
        guard let data = responseText.data(using: .utf8),
              let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HGEdgeError.invalid("加密响应格式无效")
        }
        let v = (envelope["v"] as? NSNumber)?.intValue ?? 0
        let kind = envelope["type"] as? String ?? ""
        let sid = envelope["sid"] as? String ?? ""
        let kid = envelope["kid"] as? String ?? ""
        let responseSeq = (envelope["seq"] as? NSNumber)?.uint32Value ?? 0
        let responseTS = (envelope["ts"] as? NSNumber)?.int64Value ?? 0
        guard v == 1, kind == "result", sid == self.sid, kid == self.kid,
              responseSeq == seq, responseTS == ts else {
            throw HGEdgeError.invalid("加密响应不匹配")
        }
        guard let ciphertextText = envelope["ciphertext"] as? String,
              let sealed = HGEdgeCrypto.base64URLDecode(ciphertextText) else {
            throw HGEdgeError.invalid("加密响应密文无效")
        }
        let aad = "\(info)\nres\n\(seq)\n\(ts)"
        let plain = try HGEdgeCrypto.open(
            sealed: sealed,
            key: responseKey,
            nonce: HGEdgeCrypto.nonce(sequence: seq),
            aad: Data(aad.utf8)
        )
        guard let inner = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw HGEdgeError.invalid("内层响应无效")
        }
        let status = (inner["status"] as? NSNumber)?.intValue ?? 0
        guard (200...599).contains(status) else { throw HGEdgeError.invalid("内层状态码无效") }
        let bodyText = inner["body"] as? String ?? ""
        let bodyData = Data(base64Encoded: bodyText) ?? Data()
        return [
            "status": status,
            "headers": inner["headers"] as? [String: Any] ?? [:],
            "body": String(data: bodyData, encoding: .utf8) ?? "",
        ]
    }
}

enum HGEdgeCrypto {
    static let protocolName = "dx150-edge-v1"

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ text: String) -> Data? {
        var value = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        return Data(base64Encoded: value)
    }

    static func nonce(sequence: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 12)
        let big = sequence.bigEndian
        withUnsafeBytes(of: big) { raw in
            for index in 0..<4 { bytes[8 + index] = raw[index] }
        }
        return Data(bytes)
    }

    static func seal(plaintext: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: try AES.GCM.Nonce(data: nonce),
            authenticating: aad
        )
        return box.ciphertext + box.tag
    }

    static func open(sealed: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        guard sealed.count >= 16 else { throw HGEdgeError.invalid("AES-GCM 密文长度无效") }
        let ciphertext = sealed.prefix(sealed.count - 16)
        let tag = sealed.suffix(16)
        let box = try AES.GCM.SealedBox(
            nonce: try AES.GCM.Nonce(data: nonce),
            ciphertext: Data(ciphertext),
            tag: Data(tag)
        )
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
    }

    static func scope(method: String, path: String) -> HGEdgeScope {
        var verb = method.uppercased()
        if verb == "HEAD" { verb = "GET" }
        let pathname = path.components(separatedBy: "?").first ?? ""
        let segments = pathname.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let count = segments.count
        func seg(_ index: Int) -> String { index < count ? segments[index] : "" }
        func digits(_ text: String) -> Bool {
            !text.isEmpty && text.allSatisfy { $0.isNumber }
        }

        let playback = (verb == "POST" && count == 6 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "episodes" && digits(seg(4)) && seg(5) == "playback")
            || (verb == "POST" && count == 4 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "playback")
            || (verb == "GET" && count == 4 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "play")
            || (verb == "POST" && count == 4 && seg(0) == "api" && seg(1) == "posts" && digits(seg(2)) && seg(3) == "playback")
        if playback { return .playback }

        var user = false
        if count >= 2 && seg(0) == "api" && seg(1) == "account" { user = true }
        if count >= 3 && seg(0) == "api" && seg(1) == "users" && seg(2) == "me" { user = true }
        if verb == "GET" && count == 3 && seg(0) == "api" && seg(1) == "videos" && seg(2) == "following" { user = true }
        if verb == "POST" && count == 2 && seg(0) == "api" && seg(1) == "ai-wish" { user = true }
        if count == 4 && seg(0) == "api" && seg(1) == "users" && digits(seg(2)) && seg(3) == "follow" { user = true }
        if count == 4 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2))
            && ["like", "collect", "feedback", "rating", "report", "interaction-state"].contains(seg(3)) { user = true }
        if verb == "POST" && count == 4 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "comments" { user = true }
        if count == 4 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2))
            && ["guest-comments", "guest-like", "guest-liked"].contains(seg(3)) { user = true }
        if count == 5 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "comments"
            && ["liked", "state"].contains(seg(4)) { user = true }
        if count == 6 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "comments" && digits(seg(4))
            && ["like", "guest-like"].contains(seg(5)) { user = true }
        if count == 4 && seg(0) == "api" && seg(1) == "posts" && digits(seg(2))
            && ["like", "collect", "visit", "guest-comments", "guest-like", "guest-liked"].contains(seg(3)) { user = true }
        if verb == "POST" && count == 4 && seg(0) == "api" && seg(1) == "posts" && digits(seg(2)) && seg(3) == "comments" { user = true }
        if count == 5 && seg(0) == "api" && seg(1) == "posts" && digits(seg(2)) && seg(3) == "comments" && seg(4) == "liked" { user = true }
        if count == 6 && seg(0) == "api" && seg(1) == "posts" && digits(seg(2)) && seg(3) == "comments" && digits(seg(4))
            && ["like", "guest-like"].contains(seg(5)) { user = true }
        if user { return .user }

        if verb == "GET" {
            var isPublic = false
            if count == 2 && seg(0) == "api" && ["videos", "topics", "tags", "posts"].contains(seg(1)) { isPublic = true }
            if count == 3 && seg(0) == "api" && seg(1) == "videos" && ["long", "report-reasons"].contains(seg(2)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "feed" && seg(2) == "post" && seg(3) == "today" { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "feed" && ["recommend", "today"].contains(seg(2)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "home" && ["latest", "recommends"].contains(seg(2)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "search" && ["hot", "suggest"].contains(seg(2)) { isPublic = true }
            if count == 5 && seg(0) == "api" && seg(1) == "search" && seg(2) == "tags" && seg(3) == "hot" { isPublic = true }
            if count == 5 && seg(0) == "api" && seg(1) == "site" && seg(2) == "categories" && ["post", "video"].contains(seg(3)) { isPublic = true }
            if count == 5 && seg(0) == "api" && seg(1) == "site" && seg(2) == "sorts" && seg(3) == "video" { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "site"
                && ["config", "links", "menus", "meta", "pages", "transit", "watermark"].contains(seg(2)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "videos" && ["category", "tag", "sort"].contains(seg(2)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "posts" && ["category", "tag"].contains(seg(2)) { isPublic = true }
            if count == 3 && seg(0) == "api" && (seg(1) == "ranks" || seg(1) == "topics") { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "site" && seg(2) == "pages" { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "videos" && seg(2) == "user" && digits(seg(3)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "videos" && digits(seg(2)) && seg(3) == "related" { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "posts" && seg(2) == "user" && digits(seg(3)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "posts" && digits(seg(2))
                && ["adjacent", "related"].contains(seg(3)) { isPublic = true }
            if count == 4 && seg(0) == "api" && seg(1) == "users" && digits(seg(2)) && seg(3) == "stats" { isPublic = true }
            if isPublic {
                if let query = path.components(separatedBy: "?").dropFirst().first {
                    for pair in query.components(separatedBy: "&") {
                        let parts = pair.components(separatedBy: "=")
                        if parts.count == 2, parts[0] == "sort" {
                            let value = parts[1].lowercased()
                            if value == "random" || value == "rand" { return .dynamic }
                        }
                    }
                }
                return .public
            }
        }
        return .dynamic
    }

    static func endpoint(scope: HGEdgeScope) -> String {
        switch scope {
        case .public: return "/api/public/request"
        case .dynamic: return "/api/dynamic/request"
        case .playback: return "/api/playback/request"
        case .user: return "/api/user/request"
        }
    }

    static func sortPublicPath(_ path: String) -> String {
        let parts = path.components(separatedBy: "?")
        guard parts.count >= 2, !parts[1].isEmpty else { return path }
        var pairs: [(String, String)] = []
        for pair in parts[1].components(separatedBy: "&") {
            let pieces = pair.components(separatedBy: "=")
            guard pieces.count >= 2 else { continue }
            let value = pieces.dropFirst().joined(separator: "=")
            pairs.append((pieces[0], value))
        }
        pairs.sort { $0.0 < $1.0 }
        let query = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        return "\(parts[0])?\(query)"
    }

    static func envelope(method: String, path: String, body: [String: Any]?) -> [String: Any] {
        var encoded = ""
        var contentType = ""
        if let body,
           let data = try? JSONSerialization.data(withJSONObject: body, options: []) {
            encoded = data.base64EncodedString()
            contentType = "application/json"
        }
        return ["method": method, "path": path, "body": encoded, "content_type": contentType]
    }

    static func isSessionExpired(body: String) -> Bool {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["error"] as? String == "session_expired"
    }
}