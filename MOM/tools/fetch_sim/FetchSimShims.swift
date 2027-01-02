import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Linux 代码级实测最小桩（仅覆盖 PeachHTTPClient / PeachFetchControl 依赖）

public enum PeachError: LocalizedError {
    case message(String)
    case cancelled
    case auth(String)
    case network(Int, String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "任务已取消"
        case .auth(let text): return text
        case .network(let status, let text): return "HTTP \(status)：\(text)"
        case .notFound(let text): return text
        }
    }

    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }

    public var statusCode: Int? {
        if case .network(let status, _) = self { return status }
        return nil
    }
}

public final class PeachLock: @unchecked Sendable {
    private let inner = NSLock()
    public init() {}
    public func lock() { inner.lock() }
    public func unlock() { inner.unlock() }
}

public func PeachLog(_ message: String) {
    FetchSimLog.shared.add(message)
}

public final class FetchSimLog: @unchecked Sendable {
    public static let shared = FetchSimLog()
    private let lock = NSLock()
    private var count = 0
    private var tail: [String] = []

    public func add(_ message: String) {
        lock.lock()
        count += 1
        if tail.count >= 40 { tail.removeFirst(tail.count - 39) }
        tail.append(message)
        lock.unlock()
    }

    public var total: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    public var recent: [String] {
        lock.lock()
        defer { lock.unlock() }
        return tail
    }
}

public enum PeachPaths {
    public static let root: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mom-fetch-sim-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    public static func supportFile(_ name: String) -> URL {
        root.appendingPathComponent(name)
    }
}

public enum PeachAdHostFilter {
    public static func isAdURL(_ url: URL) -> Bool { false }
}

// MARK: - MOMGate 桩

public struct MOMBrowserDocument: Sendable {
    public let html: String
    public let finalURL: URL?
    public let statusCode: Int
    public let userAgent: String
    public let host: String

    public init(html: String, finalURL: URL?, statusCode: Int, userAgent: String = "", host: String = "") {
        self.html = html
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.userAgent = userAgent
        self.host = host
    }
}

public enum MOMCloudflareDetector {
    public static func looksLikeChallenge(status: Int, headers: [String: String], body: String) -> Bool {
        let loweredHeaders = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value.lowercased()) })
        if let mitigated = loweredHeaders["cf-mitigated"], mitigated.contains("challenge") {
            return true
        }
        let text = body.lowercased()
        let pageMarkers = [
            "just a moment...",
            "attention required! | cloudflare",
            "checking your browser before accessing",
            "/cdn-cgi/challenge-platform",
            "cf-browser-verification",
        ]
        if pageMarkers.contains(where: { text.contains($0) }) { return true }
        if body.count < 3000 {
            let sparseMarkers = [
                "verify you are human",
                "enable javascript and cookies to continue",
            ]
            if sparseMarkers.contains(where: { text.contains($0) }) { return true }
        }
        if status == 403 || status == 503 {
            let weakMarkers = ["challenges.cloudflare.com", "turnstile", "cf-challenge", "cf_chl"]
            return weakMarkers.contains(where: { text.contains($0) })
        }
        return false
    }

    public static func looksLikeWAFBlock(status: Int, headers: [String: String], body: String) -> Bool {
        _ = headers
        guard status == 403 || status == 503 || status == 429 || status == 451 else { return false }
        let text = body.lowercased()
        let markers = [
            "upstream connect error",
            "reset reason: remote connection failure",
            "error code: 1009",
            "sorry, you have been blocked",
            "access denied | cloudflare",
            "waf",
        ]
        return markers.contains(where: { text.contains($0) })
    }
}

public final class MOMCloudflareBypass: @unchecked Sendable {
    public typealias Handler = @Sendable (URL, TimeInterval?) async throws -> MOMBrowserDocument
    public static let shared = MOMCloudflareBypass()
    private let lock = NSLock()
    private var handler: Handler?
    private var calls = 0

    public func setHandler(_ handler: Handler?) {
        lock.lock()
        self.handler = handler
        calls = 0
        lock.unlock()
    }

    public var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    private func nextHandler() -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        return handler
    }

    public func loadFreshDocument(url: URL, timeout: TimeInterval? = nil) async throws -> MOMBrowserDocument {
        guard let handler = nextHandler() else { throw PeachError.message("模拟浏览器通道未配置") }
        return try await handler(url, timeout)
    }
}

// MARK: - Mock URLProtocol

public struct MockReply: @unchecked Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data
    public let error: Error?

    public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data(), error: Error? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.error = error
    }
}

public final class MockTransport: @unchecked Sendable {
    public typealias Handler = @Sendable (URLRequest, Int) throws -> MockReply
    public static let shared = MockTransport()
    private let lock = NSLock()
    private var handler: Handler?
    private var requests: [URLRequest] = []

    public func reset(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        requests.removeAll()
        lock.unlock()
    }

    public func next(_ request: URLRequest) throws -> MockReply {
        lock.lock()
        let index = requests.count
        requests.append(request)
        let handler = self.handler
        lock.unlock()
        guard let handler else { throw URLError(.badServerResponse) }
        return try handler(request, index)
    }

    public var recorded: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    public var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.count
    }
}

final class MockURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply: MockReply
        do {
            reply = try MockTransport.shared.next(request)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        guard let url = request.url,
              let http = HTTPURLResponse(
                url: url,
                statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: reply.headers
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty {
            client?.urlProtocol(self, didLoad: reply.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}