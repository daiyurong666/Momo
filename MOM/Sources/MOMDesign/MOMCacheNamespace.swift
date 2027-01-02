import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 版本化缓存命名空间：以 `CFBundleVersion + MOMSourceHash` 隔离所有派生缓存。
/// 用户数据、已导入订阅、偏好和 Keychain 不放在这个命名空间里，覆盖安装时不会被清理。
/// 需要跨版本长期保留的数据（例如 LTX 运行期目录）放在 `Application Support/MOMData` 稳定目录。
public enum MOMCacheNamespace {
    private static let info: [String: Any] = Bundle.main.infoDictionary ?? [:]

    public static let version: String = sanitize((info["CFBundleShortVersionString"] as? String) ?? "dev")
    public static let build: String = sanitize((info["CFBundleVersion"] as? String) ?? "dev")
    public static let sourceHash: String = ((info["MOMSourceHash"] as? String) ?? "").lowercased()

    /// 每个安装包唯一：例如 `v0.10.5-b113-06d8711d5777`。
    public static let token: String = {
        let hashPart = sourceHash.isEmpty ? "dev" : String(sourceHash.prefix(12))
        return "v\(version)-b\(build)-\(hashPart)"
    }()

    public static var applicationSupportRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    public static var cachesRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// 跨版本持久数据根目录：不随安装包版本/构建号/源码哈希变化，升级清理不会删除。
    public static var persistentDataRoot: URL {
        applicationSupportRoot.appendingPathComponent("MOMData", isDirectory: true)
    }

    /// 跨版本持久数据目录（例如 `MOMData/LTX`）。
    public static func persistentDataDirectory(_ name: String) -> URL {
        let url = persistentDataRoot.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 跨版本持久数据文件（例如 `MOMData/LTX/catalog.json`）。
    public static func persistentDataFile(_ name: String, in component: String) -> URL {
        persistentDataDirectory(component).appendingPathComponent(name)
    }

    /// 可跨启动保留的派生缓存目录（例如封面、Feed 快照）。
    public static func supportDirectory(_ name: String) -> URL {
        let url = applicationSupportRoot
            .appendingPathComponent("MOMCache", isDirectory: true)
            .appendingPathComponent(token, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 可随系统清理的临时缓存目录（例如 URLCache、搜索索引、站点 JSON 缓存）。
    public static func cacheDirectory(_ name: String) -> URL {
        let url = cachesRoot
            .appendingPathComponent("MOMCache", isDirectory: true)
            .appendingPathComponent(token, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public static func cacheFile(_ name: String, in component: String = "Shared") -> URL {
        let directory = cacheDirectory(component)
        return directory.appendingPathComponent(name)
    }

    public static func supportFile(_ name: String, in component: String) -> URL {
        supportDirectory(component).appendingPathComponent(name)
    }

    private static func sanitize(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        return cleaned.isEmpty ? "dev" : cleaned
    }
}

/// 升级首次启动只清理派生缓存，不碰 `MOMHub`、`MOMBox` 的订阅索引/脚本/合集、`MOMData` 持久目录以及偏好和 Keychain。
public enum MOMCacheUpgradeCoordinator {
    private static let namespaceKey = "mom.cache.namespace.v1"
    private static let cleanupCountKey = "mom.cache.cleanup.count.v1"

    /// 返回本次是否执行了升级清理。
    @discardableResult
    public static func prepareIfNeeded(force: Bool = false) -> Bool {
        let defaults = UserDefaults.standard
        let current = MOMCacheNamespace.token
        let previous = defaults.string(forKey: namespaceKey)
        guard force || previous != current else { return false }

        let fm = FileManager.default
        let support = MOMCacheNamespace.applicationSupportRoot
        let caches = MOMCacheNamespace.cachesRoot
        var removed: [String] = []

        func remove(_ url: URL) {
            guard fm.fileExists(atPath: url.path) else { return }
            if (try? fm.removeItem(at: url)) != nil {
                removed.append(url.path)
            }
        }

        // 清理版本化旧缓存前，先把旧版本 LTX merged 目录迁移到稳定持久目录，避免升级丢新增/直链。
        migrateLegacyLTXCatalogIfNeeded(support: support)

        // 旧版本固定路径的派生缓存。
        remove(support.appendingPathComponent("MOMHub/Covers", isDirectory: true))
        remove(support.appendingPathComponent("MOMJav/Covers", isDirectory: true))
        remove(support.appendingPathComponent("MOMJav/FeedSnapshots", isDirectory: true))
        remove(support.appendingPathComponent("MOMJav/javranking-search-index.json"))
        remove(support.appendingPathComponent("MOMOne/Covers", isDirectory: true))
        remove(support.appendingPathComponent("MOMOne/feed-snapshot.json"))
        remove(support.appendingPathComponent("MOMHuangguo/Covers", isDirectory: true))
        remove(support.appendingPathComponent("MOMBuyGua/Images", isDirectory: true))
        remove(support.appendingPathComponent("MOMFlash/feed.json"))
        remove(support.appendingPathComponent("MOMBox/Covers", isDirectory: true))
        remove(support.appendingPathComponent("MOM/LTXCatalog-merged.json"))

        let oneDirectory = support.appendingPathComponent("MOMOne", isDirectory: true)
        if let names = try? fm.contentsOfDirectory(atPath: oneDirectory.path) {
            for name in names where name.hasPrefix("zone-") && name.hasSuffix(".json") {
                remove(oneDirectory.appendingPathComponent(name))
            }
        }

        // 旧版 Caches 根目录缓存。
        remove(caches.appendingPathComponent("mom.jav.cover.cache", isDirectory: true))
        remove(caches.appendingPathComponent("mom.one.images", isDirectory: true))
        remove(caches.appendingPathComponent("mom.huangguo.covers", isDirectory: true))
        remove(caches.appendingPathComponent("mom.flash.thumbs", isDirectory: true))
        remove(caches.appendingPathComponent("mom.flash.feed", isDirectory: true))
        remove(caches.appendingPathComponent("MOMHuangguo/Covers", isDirectory: true))
        remove(caches.appendingPathComponent("MOMJav", isDirectory: true))
        remove(caches.appendingPathComponent("MOMJavRanking", isDirectory: true))

        // 清理所有旧版本命名空间，只保留当前安装包。MOMData 不在 MOMCache 下，不受影响。
        pruneNamespaces(in: support, keeping: current, removed: &removed)
        pruneNamespaces(in: caches, keeping: current, removed: &removed)

        URLCache.shared.removeAllCachedResponses()
        defaults.set(current, forKey: namespaceKey)
        defaults.set(defaults.integer(forKey: cleanupCountKey) + 1, forKey: cleanupCountKey)
        MOMRuntimeLog.log("[缓存] 升级清理完成 token=\(current) previous=\(previous ?? "nil") removed=\(removed.count)")
        return true
    }

    /// 把旧版版本化 `MOMCache/<token>/LTX/LTXCatalog-merged.json` 或固定路径缓存复制到稳定目录。
    /// 稳定目录已存在时不覆盖，由 `LTXCatalogStore` 按种子 + 持久目录合并规则加载。
    private static func migrateLegacyLTXCatalogIfNeeded(support: URL) {
        let fm = FileManager.default
        let stable = MOMCacheNamespace.persistentDataRoot
            .appendingPathComponent("LTX", isDirectory: true)
            .appendingPathComponent("catalog.json")
        guard !fm.fileExists(atPath: stable.path) else { return }

        var candidates: [URL] = []
        let fixed = support.appendingPathComponent("MOM/LTXCatalog-merged.json")
        if fm.fileExists(atPath: fixed.path) { candidates.append(fixed) }
        let container = support.appendingPathComponent("MOMCache", isDirectory: true)
        if let children = try? fm.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) {
            for child in children {
                let candidate = child
                    .appendingPathComponent("LTX", isDirectory: true)
                    .appendingPathComponent("LTXCatalog-merged.json")
                if fm.fileExists(atPath: candidate.path) { candidates.append(candidate) }
            }
        }
        let newest = candidates.max { lhs, rhs in
            let ldate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rdate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return ldate < rdate
        }
        guard let newest else { return }
        do {
            try fm.createDirectory(at: stable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: newest, to: stable)
            MOMRuntimeLog.log("[缓存] 已迁移旧版 LTX 目录到持久目录 from=\(newest.path) to=\(stable.path)")
        } catch {
            MOMRuntimeLog.log("[缓存] 迁移旧版 LTX 目录失败：\(error.localizedDescription)")
        }
    }

    private static func pruneNamespaces(in root: URL, keeping current: String, removed: inout [String]) {
        let fm = FileManager.default
        let container = root.appendingPathComponent("MOMCache", isDirectory: true)
        guard let children = try? fm.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) else { return }
        for child in children where child.lastPathComponent != current {
            if (try? fm.removeItem(at: child)) != nil {
                removed.append(child.path)
            }
        }
    }
}
