import Foundation

/// 抽奖 / 随机选片（对齐 5.1 PeachMediaRandom）：
/// 只在刮削入库且带封面、来源为 115 网盘的条目中抽取，优先避开上一轮结果，池子不足时再补齐。
public struct PeachMediaRandom {
    public static func eligibleItems(_ items: [PeachLibraryItem]) -> [PeachLibraryItem] {
        var seen = Set<String>()
        var pool: [PeachLibraryItem] = []
        for item in items {
            guard item.record.source == .cloud115, item.status == .scraped else { continue }
            let poster = !item.localPosterPath.isEmpty || !item.metadata.localPosterURLString.isEmpty || !item.metadata.posterURLString.isEmpty
            guard poster else { continue }
            if seen.insert(item.id).inserted { pool.append(item) }
        }
        return pool
    }

    public static func select(from pool: [PeachLibraryItem], count: Int, excluding previous: [PeachLibraryItem]) -> [PeachLibraryItem] {
        guard count > 0, !pool.isEmpty else { return [] }
        let oldIDs = Set(previous.map { $0.id })
        var available = pool.filter { !oldIDs.contains($0.id) }.shuffled()
        let target = min(count, pool.count)
        var selection = Array(available.prefix(min(target, available.count)))
        if selection.count < target {
            let selectedIDs = Set(selection.map { $0.id })
            var remainder = pool.filter { !selectedIDs.contains($0.id) }.shuffled()
            while selection.count < target, !remainder.isEmpty {
                selection.append(remainder.removeFirst())
            }
        }
        available.removeAll()
        return selection
    }

    public static func pick(from pool: [PeachLibraryItem], excluding previous: [PeachLibraryItem] = []) -> PeachLibraryItem? {
        select(from: pool, count: 1, excluding: previous).first
    }
}

/// 抽奖历史与上一轮结果持久化。
public final class PeachLuckyDrawStore: ObservableObject {
    public static let shared = PeachLuckyDrawStore()

    @Published public private(set) var history: [[String]] = []

    private let defaultsKey = "PeachLuckyDrawHistoryIDs"
    private let maxRounds = 20

    private init() {
        if let saved = UserDefaults.standard.array(forKey: defaultsKey) as? [[String]] { history = saved }
    }

    public var previousIdentifiers: [String] { history.last ?? [] }

    public func record(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        history.append(identifiers)
        if history.count > maxRounds { history.removeFirst(history.count - maxRounds) }
        UserDefaults.standard.set(history, forKey: defaultsKey)
    }

    public func clear() {
        history = []
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}