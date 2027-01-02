import Foundation

// MARK: - avscan.cc 识图模型

struct FlashAVScanFrame: Identifiable, Hashable, Sendable {
    let id: String
    let imageName: String
    let similarity: Double
    let thumbURLString: String
    let timestampText: String

    var thumbURL: URL? {
        guard !thumbURLString.isEmpty else { return nil }
        return URL(string: thumbURLString)
    }
}

struct FlashAVScanResult: Identifiable, Hashable, Sendable {
    let videoCode: String
    let bestSimilarity: Double
    let frames: [FlashAVScanFrame]

    var id: String { videoCode }
    var codeForSearch: String { videoCode.trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum FlashAVScanError: LocalizedError {
    case invalidImage
    case rateLimited
    case server(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidImage: return "取不到有效画面，无法识图"
        case .rateLimited: return "识图请求过于频繁（HTTP 429），请稍后重试"
        case .server(let message): return message.isEmpty ? "avscan 识图服务暂时不可用" : message
        case .invalidResponse: return "avscan 返回了无法解析的识图结果"
        }
    }
}

// MARK: - avscan.cc 客户端

/// 接入 https://www.avscan.cc/ 的识图接口：multipart POST /search（字段 file），返回番号 + 匹配帧 + 相似度。
final class FlashAVScanClient: @unchecked Sendable {
    static let shared = FlashAVScanClient()

    private let endpoint = URL(string: "https://www.avscan.cc/search")!
    private let baseURL = "https://www.avscan.cc"
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 55
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    func search(imageData: Data, filename: String = "flash_frame.jpg") async throws -> [FlashAVScanResult] {
        guard !imageData.isEmpty else { throw FlashAVScanError.invalidImage }
        let boundary = "MOMBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        appendString("--\(boundary)\r\n", to: &body)
        appendString("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n", to: &body)
        appendString("Content-Type: image/jpeg\r\n\r\n", to: &body)
        body.append(imageData)
        appendString("\r\n--\(boundary)--\r\n", to: &body)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.6", forHTTPHeaderField: "Accept-Language")
        request.setValue("https://www.avscan.cc/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.avscan.cc", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw FlashAVScanError.server("avscan 识图请求失败：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else { throw FlashAVScanError.invalidResponse }
        if http.statusCode == 429 { throw FlashAVScanError.rateLimited }
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.errorDetail(from: data)
            throw FlashAVScanError.server(detail.isEmpty ? "avscan 识图服务返回 HTTP \(http.statusCode)" : detail)
        }
        return Self.parseResults(data: data, baseURL: baseURL)
    }

    private func appendString(_ text: String, to data: inout Data) {
        data.append(Data(text.utf8))
    }

    private static func errorDetail(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        for key in ["detail", "error", "message", "msg"] {
            if let text = json[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return ""
    }

    static func parseResults(data: Data, baseURL: String) -> [FlashAVScanResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let rows: [[String: Any]]
        if let direct = root["results"] as? [[String: Any]] {
            rows = direct
        } else if let nested = root["data"] as? [String: Any], let nestedRows = nested["results"] as? [[String: Any]] {
            rows = nestedRows
        } else if let directAny = root["results"] as? [Any] {
            rows = directAny.compactMap { $0 as? [String: Any] }
        } else {
            rows = []
        }

        var seen = Set<String>()
        var results: [FlashAVScanResult] = []
        for row in rows {
            let code = stringValue(row["video_code"] ?? row["code"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty, seen.insert(code).inserted else { continue }
            let best = doubleValue(row["best_similarity"] ?? row["similarity"])
            let frameRows = (row["frames"] as? [[String: Any]]) ?? []
            var frames: [FlashAVScanFrame] = []
            var frameSeen = Set<String>()
            for frame in frameRows {
                let imageName = stringValue(frame["image_name"] ?? frame["name"])
                let thumbRaw = stringValue(frame["thumb"] ?? frame["thumb_url"] ?? frame["image"])
                let thumb = absoluteThumb(thumbRaw, baseURL: baseURL)
                guard !thumb.isEmpty, !imageName.isEmpty else { continue }
                let key = imageName + "|" + thumb
                guard frameSeen.insert(key).inserted else { continue }
                let frameSimilarity = doubleValue(frame["similarity"])
                let timestamp = timestampText(from: imageName)
                frames.append(
                    FlashAVScanFrame(
                        id: "\(code)-\(key)",
                        imageName: imageName,
                        similarity: frameSimilarity,
                        thumbURLString: thumb,
                        timestampText: timestamp
                    )
                )
            }
            results.append(
                FlashAVScanResult(
                    videoCode: code,
                    bestSimilarity: best > 0 ? best : (frames.first?.similarity ?? 0),
                    frames: frames
                )
            )
        }
        return results
    }

    private static func absoluteThumb(_ raw: String, baseURL: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if value.lowercased().hasPrefix("https://") || value.lowercased().hasPrefix("http://") { return value }
        if value.hasPrefix("/") { return baseURL + value }
        return baseURL + "/" + value
    }

    private static func timestampText(from imageName: String) -> String {
        // 文件名形如 JUR-748_01-05-38.jpg，尾段时间戳转成 01:05:38。
        let stem = (imageName as NSString).deletingPathExtension
        guard let underscore = stem.lastIndex(of: "_") else { return "" }
        let suffix = String(stem[stem.index(after: underscore)...])
        let parts = suffix.split(separator: "-")
        guard parts.count >= 2, parts.allSatisfy({ Int($0) != nil }) else { return "" }
        return parts.joined(separator: ":")
    }

    private static func stringValue(_ any: Any?) -> String {
        guard let any else { return "" }
        if let text = any as? String { return text }
        if let number = any as? NSNumber { return number.stringValue }
        return ""
    }

    private static func doubleValue(_ any: Any?) -> Double {
        guard let any else { return 0 }
        if let number = any as? NSNumber { return number.doubleValue }
        if let text = any as? String, let value = Double(text) { return value }
        return 0
    }
}