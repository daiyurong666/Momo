import Foundation
import CryptoKit
import MOMDesign

/// JAV 列表快照：写入版本化缓存目录，退出模块 / 冷启动时先恢复瀑布流与封面，再后台增量更新。
public struct JavFeedSnapshot: Codable {
    public let key: String
    public let items: [JavItem]
    public let page: Int
    public let hasMore: Bool
    public let savedAt: Date

    public init(key: String, items: [JavItem], page: Int, hasMore: Bool, savedAt: Date) {
        self.key = key
        self.items = items
        self.page = page
        self.hasMore = hasMore
        self.savedAt = savedAt
    }
}

public enum JavFeedSnapshotStore {
    public static let flipKey = "flip|javranking|首页"
    public static let maxAge: TimeInterval = 24 * 60 * 60

    private static var folder: URL {
        MOMCacheNamespace.supportDirectory("JavFeedSnapshots")
    }

    private static func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".json")
    }

    public static func load(key: String) -> JavFeedSnapshot? {
        guard let data = try? Data(contentsOf: fileURL(for: key)),
              let snapshot = try? JSONDecoder().decode(JavFeedSnapshot.self, from: data),
              !snapshot.items.isEmpty,
              Date().timeIntervalSince(snapshot.savedAt) <= maxAge else { return nil }
        return snapshot
    }

    public static func save(key: String, items: [JavItem], page: Int, hasMore: Bool) {
        guard !items.isEmpty else { return }
        let snapshot = JavFeedSnapshot(key: key, items: items, page: page, hasMore: hasMore, savedAt: Date())
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    public static func loadFlipItems() -> [JavItem]? {
        load(key: flipKey)?.items
    }

    public static func saveFlipItems(_ items: [JavItem]) {
        save(key: flipKey, items: items, page: 1, hasMore: true)
    }
}