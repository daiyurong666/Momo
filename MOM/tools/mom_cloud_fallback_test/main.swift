import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

let primaryString = MOMCloudConfig.baseURLString
let fallbackString = MOMCloudConfig.cleartextFallbackURLString
let primaryHost = URL(string: primaryString)?.host
let fallbackHost = URL(string: fallbackString)?.host

// 1. 主地址必须 HTTPS，回退地址必须与主地址同域且为 HTTP
expect(!primaryString.isEmpty, "主地址不能为空")
expect(!fallbackString.isEmpty, "HTTP 回退地址不能为空")
expect(URL(string: primaryString)?.scheme == "https", "主 baseURL scheme 应为 https")
expect(URL(string: fallbackString)?.scheme == "http", "回退 baseURL scheme 应为 http")
expect(primaryHost != nil && primaryHost == fallbackHost, "主地址与回退地址必须同域")
expect(MOMCloudConfig.baseURL.scheme == "https", "主 baseURL scheme 应为 https")
expect(MOMCloudConfig.cleartextFallbackBaseURL.scheme == "http", "回退 baseURL scheme 应为 http")

// 2. 同一路径与查询参数在回退地址上完整重建
let fallbackURL = MOMCloudClient.makeCleartextFallbackURL(
    path: "/api/jav/relay",
    queryItems: [URLQueryItem(name: "path", value: "/videos?page=2"), URLQueryItem(name: "refresh", value: "1")]
)
expect(fallbackURL != nil, "应能构造回退 URL")
expect(fallbackURL?.scheme == "http", "回退 URL 应为 http")
expect(fallbackURL?.host == primaryHost, "回退 URL 主机应一致")
expect(fallbackURL?.path == "/api/jav/relay", "回退 URL 路径应一致")
let query = URLComponents(url: fallbackURL!, resolvingAgainstBaseURL: false)?.queryItems ?? []
expect(query.contains(URLQueryItem(name: "path", value: "/videos?page=2")), "path 查询参数应保留")
expect(query.contains(URLQueryItem(name: "refresh", value: "1")), "refresh 查询参数应保留")

// 3. 只对 TLS / 证书类错误触发回退，普通断网不触发
let tlsCodes: [URLError.Code] = [
    .secureConnectionFailed,
    .serverCertificateHasBadDate,
    .serverCertificateUntrusted,
    .serverCertificateHasUnknownRoot,
    .serverCertificateNotYetValid,
    .clientCertificateRejected,
    .clientCertificateRequired,
]
for code in tlsCodes {
    expect(MOMCloudClient.isTLSFailure(URLError(code)), "URLError \(code.rawValue) 应判定为 TLS 失败")
}
let nonTLSCodes: [URLError.Code] = [.notConnectedToInternet, .timedOut, .cannotFindHost, .cancelled, .badServerResponse]
for code in nonTLSCodes {
    expect(!MOMCloudClient.isTLSFailure(URLError(code)), "URLError \(code.rawValue) 不应判定为 TLS 失败")
}
expect(!MOMCloudClient.isTLSFailure(MOMCloudError(code: "NETWORK", detail: "x")), "普通 Cloud 错误不应判定为 TLS")

print("mom_cloud_fallback_test PASS tls_codes=\(tlsCodes.count) non_tls_codes=\(nonTLSCodes.count)")
