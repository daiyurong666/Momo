import Foundation
import Combine

/// JAV 模块独立的喜欢状态存储，仅记录 JavRanking / JavDay 详情页喜欢过的作品。
/// 与 Hub / Peach 的收藏空间隔离，使用独立 UserDefaults key。
final class JavFavoritesStore: ObservableObject {
    static let shared = JavFavoritesStore()

    private static let storageKey = "MOMJav.Favorites.v1"

    @Published private(set) var keys: Set<String> = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Self.storageKey) ?? []
        self.keys = Set(stored)
    }

    func isFavorite(_ item: JavItem) -> Bool {
        keys.contains(storageID(for: item))
    }

    @discardableResult
    func toggle(_ item: JavItem) -> Bool {
        let id = storageID(for: item)
        let next: Bool
        if keys.contains(id) {
            keys.remove(id)
            next = false
        } else {
            keys.insert(id)
            next = true
        }
        defaults.set(Array(keys).sorted(), forKey: Self.storageKey)
        return next
    }

    private func storageID(for item: JavItem) -> String {
        "\(item.source.rawValue)|\(item.identifier)"
    }
}