import Foundation
import Combine

/// Hub 独立喜欢存储：按「订阅源 id + 条目 id」隔离保存，不与黄果、媒体库等收藏混用。
@MainActor
public final class HubFavoritesStore: ObservableObject {
    public static let shared = HubFavoritesStore()

    private static let storageKey = "MOMHub.Favorites.v1"

    @Published public private(set) var keys: Set<String> = []

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Self.storageKey) ?? []
        self.keys = Set(stored)
    }

    public func isFavorite(subscriptionID: String, itemID: String) -> Bool {
        keys.contains(storageID(subscriptionID: subscriptionID, itemID: itemID))
    }

    @discardableResult
    public func toggle(subscriptionID: String, itemID: String) -> Bool {
        let id = storageID(subscriptionID: subscriptionID, itemID: itemID)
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

    private func storageID(subscriptionID: String, itemID: String) -> String {
        "\(subscriptionID)|\(itemID)"
    }
}