import Foundation
import MOMDesign

/// One 整月快照 / 专区快照持久化（版本化 Application Support 目录，跨启动复用，升级自动隔离）。
struct OneFeedSnapshot: Codable {
    let monthKey: String
    let articles: [OneArticle]
    let savedAt: Date
}

enum OneFeedSnapshotStore {
    private static let folderName = "OneFeedSnapshots"
    private static let feedFileName = "feed-snapshot.json"
    private static let writeQueue = DispatchQueue(label: "com.hzs.mom.one.snapshot.write", qos: .utility)

    private static var folder: URL {
        MOMCacheNamespace.supportDirectory(folderName)
    }

    private static var feedURL: URL { folder.appendingPathComponent(feedFileName) }

    static func loadFeed(maxAge: TimeInterval? = nil) -> OneFeedSnapshot? {
        guard let data = try? Data(contentsOf: feedURL),
              let snapshot = try? JSONDecoder().decode(OneFeedSnapshot.self, from: data),
              !snapshot.articles.isEmpty else { return nil }
        if let maxAge, Date().timeIntervalSince(snapshot.savedAt) > maxAge { return nil }
        return snapshot
    }

    static func saveFeed(monthKey: String, articles: [OneArticle]) {
        guard !articles.isEmpty else { return }
        let snapshot = OneFeedSnapshot(monthKey: monthKey, articles: articles, savedAt: Date())
        let url = feedURL
        // 整月最多上千条文章，JSON 编码与写盘移到后台串行队列，避免刷新完成时卡主线程。
        writeQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func zoneURL(_ keyword: String) -> URL {
        let safe = keyword.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return folder.appendingPathComponent("zone-\(safe.isEmpty ? "empty" : safe).json")
    }

    /// 专区快照；`maxAge == nil` 时允许返回过期快照用于首帧展示，随后由后台刷新。
    static func loadZoneSnapshot(keyword: String, maxAge: TimeInterval? = 6 * 60 * 60) -> OneFeedSnapshot? {
        let url = zoneURL(keyword)
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(OneFeedSnapshot.self, from: data),
              !snapshot.articles.isEmpty else { return nil }
        if let maxAge, Date().timeIntervalSince(snapshot.savedAt) > maxAge { return nil }
        return snapshot
    }

    static func loadZone(keyword: String, maxAge: TimeInterval = 6 * 60 * 60) -> [OneArticle]? {
        loadZoneSnapshot(keyword: keyword, maxAge: maxAge)?.articles
    }

    static func saveZone(keyword: String, articles: [OneArticle]) {
        guard !articles.isEmpty else { return }
        let snapshot = OneFeedSnapshot(monthKey: keyword.lowercased(), articles: articles, savedAt: Date())
        let url = zoneURL(keyword)
        writeQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}