import Foundation

/// 女优别名账本（对齐 5.1 PeachPerformerAliasLedger）：
/// 用户指认的分组归并、显示名、手工别名持久化；读写统一加锁，防止刮削后台与 UI 并发竞态。
public final class PeachPerformerAliasLedger {
    public static let shared = PeachPerformerAliasLedger()

    private struct LedgerData: Codable {
        var mergedKeys: [String: String] = [:]
        var displayNames: [String: String] = [:]
        var manualAliases: [String: [String]] = [:]
    }

    private let lock = PeachLock()
    private var data = LedgerData()
    private let storeURL: URL

    private init() {
        storeURL = PeachPaths.supportFile("PeachPerformerAliasLedger.json")
        if let loaded = PeachJSON.load(LedgerData.self, from: storeURL) {
            data = loaded
        }
    }

    private func persistLocked() {
        PeachJSON.save(data, to: storeURL)
    }

    public func resolvedKey(forKey key: String) -> String? {
        guard !key.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        let current = resolveLocked(key)
        return current == key ? nil : current
    }

    private func resolveLocked(_ key: String) -> String {
        var current = key
        for _ in 0..<8 {
            guard let next = data.mergedKeys[current], !next.isEmpty, next != current else { break }
            current = next
        }
        return current
    }

    public func mergeKey(_ fromKey: String, intoKey toKey: String) {
        guard !fromKey.isEmpty, !toKey.isEmpty, fromKey != toKey else { return }
        lock.lock(); defer { lock.unlock() }
        let target = resolveLocked(toKey)
        var walk = target
        for _ in 0..<8 {
            if walk == fromKey { return }
            guard let next = data.mergedKeys[walk], !next.isEmpty else { break }
            walk = next
        }
        data.mergedKeys[fromKey] = target
        persistLocked()
        PeachLog("别名账本合并 \(fromKey) -> \(target)")
    }

    public func unmergeKey(_ fromKey: String) {
        guard !fromKey.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        guard data.mergedKeys.removeValue(forKey: fromKey) != nil else { return }
        persistLocked()
    }

    public func preferredDisplayName(forKey key: String) -> String? {
        guard !key.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        return data.displayNames[key]
    }

    public func setPreferredDisplayName(_ name: String?, forKey key: String) {
        guard !key.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if let name, !name.isEmpty { data.displayNames[key] = name } else { data.displayNames.removeValue(forKey: key) }
        persistLocked()
    }

    public func manualAliases(forKey key: String) -> [String] {
        guard !key.isEmpty else { return [] }
        lock.lock(); defer { lock.unlock() }
        return data.manualAliases[key] ?? []
    }

    public func addManualAlias(_ alias: String, forKey key: String) {
        guard !key.isEmpty, !alias.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        let target = resolveLocked(key)
        var aliases = data.manualAliases[target] ?? []
        if !aliases.contains(alias) { aliases.append(alias); data.manualAliases[target] = aliases }
        persistLocked()
    }

    public func removeManualAlias(_ alias: String, forKey key: String) {
        guard !key.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        let target = resolveLocked(key)
        var aliases = data.manualAliases[target] ?? []
        aliases.removeAll { $0 == alias }
        if aliases.isEmpty { data.manualAliases.removeValue(forKey: target) } else { data.manualAliases[target] = aliases }
        persistLocked()
    }

    public func allMerges() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return data.mergedKeys
    }

    public func allManualAliases() -> [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        return data.manualAliases
    }
}