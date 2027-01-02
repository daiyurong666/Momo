import Foundation

// MARK: - 黄果领域模型
/// 与 5.1 `PeachMediaItem` / `PeachHuangguoService` 的展示字段一一对应。
public struct HGItem: Identifiable, Hashable {
    public let id: String
    public var title: String
    public var coverRemote: String
    public var score: Double?
    public var episodeCount: Int
    public var tags: [String]
    public var synopsis: String
    public var isFinished: Bool
    public var releaseDate: String
    public var durationText: String

    public var scoreText: String {
        guard let score, score > 0 else { return "" }
        return String(format: "%.1f", score)
    }

    public var statusText: String { isFinished ? "已完结" : "连载中" }
    public var episodeText: String { episodeCount > 0 ? "共 \(episodeCount) 集" : "" }
    public var subtitle: String {
        [episodeText, statusText].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public struct HGEpisode: Identifiable, Hashable {
    public let number: Int
    public let title: String
    public let brief: String
    public var id: Int { number }
}

public struct HGDetail {
    public var item: HGItem
    public var episodes: [HGEpisode]
    public var authorID: String
}

public struct HGTopic: Identifiable, Hashable {
    public let slug: String
    public var title: String
    public var countText: String
    public var intro: String
    public var coverRemote: String
    public var id: String { slug }
}

public struct HGComment: Identifiable, Hashable {
    public let id: String
    public var name: String
    public var text: String
    public var time: String
    public var likes: Int
    public var images: [String]

    public init(id: String, name: String, text: String, time: String, likes: Int, images: [String] = []) {
        self.id = id
        self.name = name
        self.text = text
        self.time = time
        self.likes = likes
        self.images = images
    }
}

public struct HGLineProbe: Identifiable, Hashable {
    public var line: String
    public var reachable: Bool
    public var latencyMS: Double
    public var id: String { line }

    public var latencyText: String {
        reachable ? String(format: "%.0f ms", latencyMS) : "不可达"
    }
}

public struct HGCategory: Identifiable, Hashable {
    public let name: String
    public let route: String
    public var id: String { route }

    public static let all: [HGCategory] = [
        HGCategory(name: "黄果原创", route: "peachhg://channel/original?page=1&size=30"),
        HGCategory(name: "精选推荐", route: "peachhg://channel/recommend?page=1&size=30"),
        HGCategory(name: "最近上新", route: "peachhg://latest?page=1&size=30"),
        HGCategory(name: "AI短剧", route: "peachhg://channel/ai-duanju?page=1&size=30"),
        HGCategory(name: "AI漫剧", route: "peachhg://channel/ai-manju?page=1&size=30"),
        HGCategory(name: "全部", route: "peachhg://feed?page=1&size=30"),
    ]
}

public enum HGRankKind: String, CaseIterable, Identifiable {
    case hot
    case recommend
    case potential

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .hot: return "热播榜"
        case .recommend: return "推荐榜"
        case .potential: return "潜力榜"
        }
    }
    public var route: String { "peachhg://rank/\(rawValue)" }
}

public enum HGError: LocalizedError {
    case invalidResponse(String)
    case business(String)
    case http(Int, String)
    case network(String)
    case empty(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse(let text): return text
        case .business(let text): return text
        case .http(let code, let text): return "来源返回 HTTP \(code)\(text.isEmpty ? "" : "：\(text)")"
        case .network(let text): return text
        case .empty(let text): return text
        }
    }
}

// MARK: - 安全字段读取
enum HGValue {
    static func trim(_ value: Any?) -> String {
        if let text = value as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return ""
    }

    static func int(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) ?? 0 }
        return 0
    }

    static func double(_ value: Any?) -> Double {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) ?? 0 }
        return 0
    }

    static func array(_ value: Any?) -> [Any] {
        value as? [Any] ?? []
    }

    static func dictionary(_ value: Any?) -> [String: Any] {
        value as? [String: Any] ?? [:]
    }

    static func joinTags(_ value: Any?) -> [String] {
        array(value).compactMap { raw in
            let text = trim(raw)
            return text.isEmpty ? nil : text
        }
    }

    static func releaseDate(_ value: Any?) -> String {
        let text = trim(value)
        guard !text.isEmpty else { return "" }
        if let range = text.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
            return String(text[range])
        }
        return text
    }

    static func durationText(_ value: Any?) -> String {
        var seconds: Double = 0
        if let number = value as? NSNumber {
            seconds = max(0, number.doubleValue)
        } else {
            let text = trim(value)
            if text.contains(":") {
                let parts = text.components(separatedBy: ":")
                if parts.count > 1, parts.count <= 3 {
                    for part in parts {
                        guard let value = Double(part) else { return "" }
                        seconds = seconds * 60 + value
                    }
                }
            } else {
                seconds = max(0, Double(text) ?? 0)
            }
        }
        guard seconds > 0 else { return "" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        return hours > 0
            ? String(format: "%ld:%02ld:%02ld", hours, minutes, remainder)
            : String(format: "%02ld:%02ld", minutes, remainder)
    }
}