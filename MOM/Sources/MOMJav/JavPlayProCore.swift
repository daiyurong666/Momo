import Foundation

/// JavPlayPro 番号规范化与播放接口解析核心。
/// 纯 Foundation，无系统 UI / 过门器依赖：App 的 JavService 与 Linux 真网验收工具共用同一份实现。
public struct JavPlayProRequest: Sendable {
    public let displayCode: String
    public let normalizedCode: String
    public let apiURL: URL

    public init(displayCode: String, normalizedCode: String, apiURL: URL) {
        self.displayCode = displayCode
        self.normalizedCode = normalizedCode
        self.apiURL = apiURL
    }
}

public enum JavPlayProCore {
    public static let defaultAPIHeaders: [String: String] = [
        "Accept": "application/json",
        "Referer": "https://javplaypro.cc/",
        "Origin": "https://javplaypro.cc",
    ]

    /// 与 JavPlayPro 官网搜索框一致：转大写并仅保留 A-Z / 0-9 / -，再拼接播放接口。
    public static func requestInfo(for code: String) -> JavPlayProRequest? {
        let displayCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalized = displayCode
            .replacingOccurrences(of: "[^A-Z0-9-]", with: "", options: .regularExpression)
            .lowercased()
        guard !normalized.isEmpty,
              let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let apiURL = URL(string: "https://javplaypro.cc/api/v1/play/\(encoded)") else {
            return nil
        }
        return JavPlayProRequest(displayCode: displayCode, normalizedCode: normalized, apiURL: apiURL)
    }

    /// 解析 `/api/v1/play/{code}` 的业务 JSON，过滤广告/预告片并生成 JavStream 列表。
    public static func parseResponse(
        data: Data,
        request: JavPlayProRequest,
        headers: [String: String]
    ) throws -> [JavStream] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JavError.parse("JavPlayPro 播放接口未返回有效 JSON")
        }
        let codeValue = (root["code"] as? NSNumber)?.intValue ?? 0
        guard codeValue == 200 else {
            let status = (root["status"] as? String)?.lowercased() ?? ""
            if codeValue == 404 || status == "not_found" || status == "pending" || status == "ignored" {
                let detailText: String
                switch status {
                case "pending": detailText = "该作品仍在 JavPlayPro 处理中"
                case "ignored": detailText = "该作品不在 JavPlayPro 收录范围"
                default: detailText = "JavPlayPro 目录未收录该番号"
                }
                let responseMessage = ((root["message"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let extra = responseMessage.isEmpty ? "" : "（服务端：\(responseMessage)）"
                throw JavError.noPlayback("\(detailText)（\(request.displayCode)）\(extra)；换一部作品试试。")
            }
            throw JavError.parse("JavPlayPro 播放接口未返回有效业务 JSON（code=\(codeValue)）")
        }
        let asset = root["asset"] as? [String: Any] ?? [:]
        let stream = root["stream"] as? [String: Any] ?? [:]
        var candidates: [String] = []
        for key in ["url", "master_playlist_url", "playlist_url", "m3u8_url"] {
            if let value = stream[key] as? String, !value.isEmpty { candidates.append(value) }
        }
        if let value = asset["url"] as? String, !value.isEmpty { candidates.append(value) }
        if let value = root["url"] as? String, !value.isEmpty { candidates.append(value) }

        var streams: [JavStream] = []
        var seen = Set<String>()
        for candidate in candidates {
            guard let media = URL(string: candidate, relativeTo: request.apiURL)?.absoluteURL else { continue }
            let scheme = media.scheme?.lowercased() ?? ""
            guard scheme == "https" || scheme == "http" else { continue }
            if JavStreamFilter.isAdOrPreview(url: media, raw: candidate) { continue }
            guard seen.insert(media.absoluteString).inserted else { continue }
            let ext = media.pathExtension.lowercased()
            let kind = ext.isEmpty ? "m3u8" : ext
            let container: String
            if ext == "png" || ext == "jplp" || ext == "jpvr" {
                container = "jplp"
            } else {
                container = ""
            }
            let quality = inferredQuality(from: candidate) ?? "未知"
            streams.append(JavStream(
                id: media.absoluteString,
                title: streams.isEmpty ? "JavPlayPro 正片" : "JavPlayPro 正片 \(streams.count + 1)",
                urlString: media.absoluteString,
                kind: kind,
                container: container,
                headers: headers,
                preview: false,
                playbackSource: .javPlayPro,
                quality: quality
            ))
            if streams.count >= 12 { break }
        }
        if streams.isEmpty {
            throw JavError.noPlayback("JavPlayPro 当前作品没有可播放的正片资源")
        }
        return streams
    }

    private static func inferredQuality(from text: String) -> String? {
        let upper = text.uppercased()
        if upper.contains("4K") || upper.contains("2160P") { return "4K" }
        for token in ["1440P", "1080P", "720P", "480P", "360P"] where upper.contains(token) {
            return token
        }
        return nil
    }
}
