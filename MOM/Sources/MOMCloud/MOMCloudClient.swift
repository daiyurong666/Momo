import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MOMSecurity

public struct MOMCloudError: LocalizedError, Sendable {
    public let status: Int?
    public let code: String
    public let detail: String

    public init(status: Int? = nil, code: String, detail: String = "") {
        self.status = status
        self.code = code
        self.detail = detail
    }

    public var errorDescription: String? {
        switch code {
        case "JAV_NOT_FOUND":
            return "MOM-Cloud 未收录该番号，云端在线抓取也没有返回结果"
        case "JAV_UPSTREAM_UNREACHABLE", "JAV_UPSTREAM_CHALLENGE":
            return "MOM-Cloud 暂时无法读取 JavRanking（\(detail.isEmpty ? code : detail)）"
        case "LTX_HTTP_403":
            return "MOM-Cloud 访问 LTX 详情被拒绝（HTTP 403），该条暂未取得磁力 / ed2k"
        case "UNAUTHORIZED":
            return "MOM-Cloud 管理凭据无效"
        case "MISSING_HUB_KEY":
            return "MOM-Cloud 缺少 hub 订阅广场密钥"
        case "HUB_UNAUTHORIZED":
            return "hub 订阅广场密钥无效或已过期（MOM-Cloud）"
        case "HUB_CATALOG_FAILED", "HUB_PACKAGE_FAILED":
            return "MOM-Cloud 暂时无法读取 hub 订阅广场（\(detail.isEmpty ? code : detail)）"
        case "PEACH_BROWSER_BUSY":
            return "MOM-Cloud 云端过门任务较忙，请稍后重试"
        case "PEACH_BROWSER_NOT_CONFIGURED":
            return "MOM-Cloud 未配置云端浏览器过门"
        case "PEACH_BROWSER_FAILED", "PEACH_FETCH_FAILED":
            return "MOM-Cloud 抓取失败（\(detail.isEmpty ? code : detail)）"
        case "BUY_GUA_UNAVAILABLE":
            return "MOM-Cloud 买瓜线路暂时不可用（\(detail.isEmpty ? code : detail)）"
        case "FLASH_PAGE_HTTP", "FLASH_FETCH_FAILED":
            return "MOM-Cloud 快闪源暂时不可用（\(detail.isEmpty ? code : detail)）"
        case "IMAGE_SOURCE_UNREACHABLE", "IMAGE_HTTP", "IMAGE_NOT_IMAGE", "IMAGE_TOO_LARGE":
            return "MOM-Cloud 图片代理失败（\(detail.isEmpty ? code : detail)）"
        case "RELAY_FAILED", "RELAY_FORBIDDEN":
            return "MOM-Cloud 中转失败（\(detail.isEmpty ? code : detail)）"
        default:
            let suffix = detail.isEmpty ? "" : "：\(detail)"
            return "MOM-Cloud 请求失败（\(code)）\(suffix)"
        }
    }
}

/// MOM-Cloud 客户端：所有业务模块的云端数据都从这里进入，统一超时、错误解析和中文提示。
/// 所有 HTTPS 请求强制经过内置锚点证书固定校验，禁止 TLS 失败后降级 HTTP 明文回退。
public enum MOMCloudClient {
    /// 独立会话：资源总超时封顶并限制单 host 并发，避免云端请求无限占用连接。
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: configuration, delegate: MOMTrustedSessionDelegate.shared, delegateQueue: nil)
    }()
    public static func makeURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        makeURL(baseURL: MOMCloudConfig.baseURL, path: path, queryItems: queryItems)
    }

    public static func makeCleartextFallbackURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        makeURL(baseURL: MOMCloudConfig.cleartextFallbackBaseURL, path: path, queryItems: queryItems)
    }

    private static func makeURL(baseURL: URL, path: String, queryItems: [URLQueryItem]) -> URL? {
        let normalized = path.hasPrefix("/") ? path : "/" + path
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let basePath = components.path == "/" ? "" : components.path
        components.path = basePath + normalized
        if !queryItems.isEmpty { components.queryItems = queryItems }
        return components.url
    }

    /// 系统 URLSession 的 TLS/证书类失败才允许 HTTP 回退，避免把普通断网误判成 TLS 问题。
    public static func isTLSFailure(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return true
        default:
            return false
        }
    }

    public static func getData(
        path: String,
        queryItems: [URLQueryItem] = [],
        timeout: TimeInterval = 45,
        headers: [String: String] = [:]
    ) async throws -> Data {
        try await requestData(
            method: "GET",
            path: path,
            queryItems: queryItems,
            body: nil,
            headers: headers,
            timeout: timeout
        )
    }

    public static func postData(
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data,
        contentType: String = "application/json",
        timeout: TimeInterval = 45,
        headers: [String: String] = [:]
    ) async throws -> Data {
        var merged = headers
        if merged["Content-Type"] == nil && merged["content-type"] == nil {
            merged["Content-Type"] = contentType
        }
        return try await requestData(
            method: "POST",
            path: path,
            queryItems: queryItems,
            body: body,
            headers: merged,
            timeout: timeout
        )
    }

    public static func postJSON<T: Decodable, Body: Encodable>(
        _ type: T.Type,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body,
        timeout: TimeInterval = 45,
        headers: [String: String] = [:]
    ) async throws -> T {
        let encoded = try JSONEncoder().encode(body)
        let data = try await postData(
            path: path,
            queryItems: queryItems,
            body: encoded,
            timeout: timeout,
            headers: headers
        )
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MOMCloudError(code: "DECODE_FAILED", detail: error.localizedDescription)
        }
    }

    private static func requestData(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data?,
        headers: [String: String],
        timeout: TimeInterval
    ) async throws -> Data {
        guard let url = makeURL(path: path, queryItems: queryItems) else {
            throw MOMCloudError(code: "INVALID_URL", detail: path)
        }
        let request = makeRequest(url: url, method: method, body: body, headers: headers, timeout: timeout)
        do {
            return try await perform(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let detail = MOMCaptureGuard.shared.detectedInterceptionDetail() {
                throw MOMCloudError(code: "CAPTURE_DETECTED", detail: detail)
            }
            throw wrappedNetworkError(error)
        }
    }

    private static func makeRequest(
        url: URL,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    private static func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            if let detail = MOMCaptureGuard.shared.detectedInterceptionDetail() {
                throw MOMCloudError(code: "CAPTURE_DETECTED", detail: detail)
            }
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse else {
            throw MOMCloudError(code: "INVALID_RESPONSE")
        }
        guard (200...299).contains(http.statusCode) else {
            var code = "HTTP_\(http.statusCode)"
            var detail = ""
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let value = object["error"] as? String, !value.isEmpty { code = value }
                if let value = object["refresh_error"] as? String, !value.isEmpty { detail = value }
                else if let value = object["message"] as? String, !value.isEmpty { detail = value }
            }
            throw MOMCloudError(status: http.statusCode, code: code, detail: detail)
        }
        return data
    }

    private static func wrappedNetworkError(_ error: Error, prefix: String? = nil) -> Error {
        if let cloudError = error as? MOMCloudError { return cloudError }
        let nsError = error as NSError
        var detail = error.localizedDescription
        if let urlError = error as? URLError {
            var parts = ["NSURLError \(urlError.errorCode)"]
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
                parts.append("\(underlying.domain) \(underlying.code)")
            }
            detail += " [\(parts.joined(separator: ", "))]"
        }
        if let prefix, !prefix.isEmpty {
            detail = "\(prefix)：\(detail)"
        }
        return MOMCloudError(code: "NETWORK", detail: detail)
    }

    public static func getJSON<T: Decodable>(
        _ type: T.Type,
        path: String,
        queryItems: [URLQueryItem] = [],
        timeout: TimeInterval = 45,
        headers: [String: String] = [:]
    ) async throws -> T {
        let data = try await getData(path: path, queryItems: queryItems, timeout: timeout, headers: headers)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MOMCloudError(code: "DECODE_FAILED", detail: error.localizedDescription)
        }
    }
}