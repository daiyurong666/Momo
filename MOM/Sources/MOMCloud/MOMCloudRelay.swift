import Foundation

public struct MOMCloudRelayResult: Sendable {
    public let data: Data
    public let statusCode: Int
    public let contentType: String?
    public let finalURL: URL?
    public let cached: Bool
}

/// ONE / 黄果 / 买瓜 共用云端中转：客户端保留本机签名与解密，只把网络请求交给 MOM-Cloud 统一出口、
/// 线路超时、边缘缓存与失败重试，避免手机直接访问源站。
public enum MOMCloudRelay {
    private static let relayKey = "mom-cloud-relay-v1"

    private struct RequestBody: Encodable {
        let module: String
        let url: String
        let method: String
        let headers: [String: String]
        let body_base64: String
        let fresh: Bool
    }

    private struct ResponseEnvelope: Decodable {
        let ok: Bool?
        let status: Int?
        let content_type: String?
        let final_url: String?
        let body_base64: String?
        let cached: Bool?
    }

    public static func send(
        module: String,
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        fresh: Bool = false,
        timeout: TimeInterval = 35
    ) async throws -> MOMCloudRelayResult {
        var filteredHeaders: [String: String] = [:]
        for (key, value) in headers {
            filteredHeaders[key] = value
        }
        let request = RequestBody(
            module: module,
            url: url.absoluteString,
            method: method.uppercased(),
            headers: filteredHeaders,
            body_base64: body?.base64EncodedString() ?? "",
            fresh: fresh
        )
        let encoded = try JSONEncoder().encode(request)
        let data = try await MOMCloudClient.postData(
            path: "/api/relay",
            body: encoded,
            timeout: timeout,
            headers: ["X-MOM-Relay-Key": relayKey]
        )
        let envelope: ResponseEnvelope
        do {
            envelope = try JSONDecoder().decode(ResponseEnvelope.self, from: data)
        } catch {
            throw MOMCloudError(code: "DECODE_FAILED", detail: error.localizedDescription)
        }
        guard envelope.ok != false, let status = envelope.status else {
            throw MOMCloudError(code: "RELAY_FAILED", detail: "云端未返回状态码")
        }
        let bodyData = envelope.body_base64.flatMap { Data(base64Encoded: $0) } ?? Data()
        return MOMCloudRelayResult(
            data: bodyData,
            statusCode: status,
            contentType: envelope.content_type,
            finalURL: envelope.final_url.flatMap(URL.init(string:)),
            cached: envelope.cached == true
        )
    }
}