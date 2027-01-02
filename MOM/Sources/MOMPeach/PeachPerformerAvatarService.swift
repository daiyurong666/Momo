import Foundation

/// 女优头像库（对齐 5.1 PeachPerformerAvatarService）：
/// 只合并 laoshi.ink 主目录与别名表，落盘 6 小时缓存；支持自定义头像。
///
/// 关键修复（2026-12-26）：
/// 1. 刮削热路径只读本地缓存（`cachedAvatars`），不再等待目录冷加载，更不在刮削里解析 22MB JavRanking 全量索引；
///    该冷加载曾让每条刮削在在线源完成后干等两分钟以上，界面表现为“刮削无反应”。
/// 2. 目录刷新禁用浏览器过门回退并限制 8 秒，失败快速返回，不占用刮削的浏览器通道。
public final class PeachPerformerAvatarService {
    public static let shared = PeachPerformerAvatarService()

    private let lock = PeachLock()
    private var catalog: [String: String] = [:]
    private var savedAt: TimeInterval = 0
    private var inFlight: Task<[String: String], Never>?
    private var lastWarmKickAt: TimeInterval = 0
    private let cacheTTL: TimeInterval = 6 * 3600
    private let warmCooldown: TimeInterval = 10 * 60
    private let cacheURL: URL

    private init() {
        cacheURL = PeachPaths.supportRoot.appendingPathComponent("Cache/PerformerAvatarCatalog.json")
        if let envelope = PeachJSON.load(CacheEnvelope.self, from: cacheURL), envelope.version == 3, !envelope.catalog.isEmpty {
            catalog = envelope.catalog
            savedAt = envelope.savedAt
        }
    }

    private struct CacheEnvelope: Codable {
        var version: Int
        var savedAt: TimeInterval
        var catalog: [String: String]
    }

    private func normalizedAvatarURL(_ raw: String, allowAnyHost: Bool = false, base: URL? = nil) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let lower = text.lowercased()
        if lower.contains("placeholder") || lower.contains("noimage") || lower.contains("nowprinting") { return "" }
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
        allowed.remove(charactersIn: " ")
        let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        let url: URL?
        if let base { url = URL(string: encoded, relativeTo: base)?.absoluteURL } else { url = URL(string: encoded) }
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty else { return "" }
        if allowAnyHost { return url.absoluteString }
        return host == "laoshi.ink" ? url.absoluteString : ""
    }

    private static func identityKey(_ name: String) -> String {
        PeachPerformerRules.identityKey(name) ?? name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func addRecord(_ record: [String: Any], url: String, into dict: inout [String: String]) {
        guard !url.isEmpty else { return }
        for key in ["author", "native_name", "romanized_name"] {
            if let name = record[key] as? String, !name.isEmpty {
                let id = Self.identityKey(name)
                if !id.isEmpty && dict[id] == nil { dict[id] = url }
            }
        }
        if let aliases = record["aliases"] as? [Any] {
            for item in aliases {
                guard let name = item as? String, !name.isEmpty else { continue }
                let id = Self.identityKey(name)
                if !id.isEmpty && dict[id] == nil { dict[id] = url }
            }
        }
    }

    private func fetchJSON(urlString: String) async -> [String: Any] {
        guard !Task.isCancelled else { return [:] }
        // 头像目录是低优先级装饰数据：不走浏览器过门，超时 8 秒，单次请求，失败快速返回。
        guard let response = try? await PeachHTTPClient.shared.fetch(
            urlString: urlString,
            headers: ["Accept": "application/json"],
            timeout: 8,
            allowBrowserFallback: false,
            maxAttempts: 1
        ) else { return [:] }
        guard !Task.isCancelled, response.statusCode == 200, let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { return [:] }
        return object
    }

    /// 只读取 laoshi.ink 轻量主目录与别名表；绝不触发 JavRanking 22MB 全量索引解析。
    private func fetchCatalog() async -> [String: String] {
        async let mainTask = fetchJSON(urlString: "https://laoshi.ink/assets/data/light/jav.json")
        async let aliasTask = fetchJSON(urlString: "https://laoshi.ink/assets/data/light/jav-aliases.json")
        let mainJSON = await mainTask
        let aliasJSON = await aliasTask
        guard !Task.isCancelled else { return [:] }

        var result: [String: String] = [:]
        var imageByRank: [String: String] = [:]
        if let actors = mainJSON["rankingActors"] as? [[String: Any]] {
            for record in actors {
                guard (record["category_key"] as? String) == "jav", (record["category"] as? String) == "日本女优" else { continue }
                let url = normalizedAvatarURL(record["image"] as? String ?? "")
                addRecord(record, url: url, into: &result)
                if let rank = record["actor_rank"].map({ "\($0)" }), !rank.isEmpty, !url.isEmpty, imageByRank[rank] == nil {
                    imageByRank[rank] = url
                }
            }
        }
        if let records = aliasJSON["records"] as? [[String: Any]] {
            for record in records {
                let rank = record["rank"].map { "\($0)" } ?? ""
                guard let url = imageByRank[rank], !url.isEmpty else { continue }
                addRecord(record, url: url, into: &result)
            }
        }
        return result
    }

    public func loadCatalog(force: Bool = false) async -> [String: String] {
        let startTask: Task<[String: String], Never>? = {
            lock.lock()
            if !force, !catalog.isEmpty, Date().timeIntervalSince1970 - savedAt < cacheTTL {
                lock.unlock()
                return nil
            }
            if !force, let running = inFlight {
                lock.unlock()
                return running
            }
            let task = Task<[String: String], Never> { [weak self] in
                guard let self else { return [:] }
                let loaded = await self.fetchCatalog()
                guard !loaded.isEmpty, !Task.isCancelled else { return [:] }
                self.lock.lock()
                self.catalog = loaded
                self.savedAt = Date().timeIntervalSince1970
                self.inFlight = nil
                self.lock.unlock()
                PeachJSON.save(CacheEnvelope(version: 3, savedAt: Date().timeIntervalSince1970, catalog: loaded), to: self.cacheURL)
                PeachLog("人物头像目录就绪 entries=\(loaded.count)")
                return loaded
            }
            inFlight = task
            lock.unlock()
            return task
        }()
        guard let startTask else {
            lock.lock()
            let ready = catalog
            lock.unlock()
            return ready
        }
        let result = await startTask.value
        lock.lock()
        if result.isEmpty || startTask.isCancelled { inFlight = nil }
        let fallback = catalog
        lock.unlock()
        return result.isEmpty ? fallback : result
    }

    /// 刮削热路径专用：只查当前内存/磁盘缓存，零网络、零重解析、立即返回。
    /// 缓存冷或过期时在后台轻量补拉一次（有 10 分钟节流），不阻塞当前刮削结果。
    public func cachedAvatars(for names: [String]) -> [String: String] {
        guard !names.isEmpty else { return [:] }
        lock.lock()
        let table = catalog
        let fresh = !table.isEmpty && Date().timeIntervalSince1970 - savedAt < cacheTTL
        let now = Date().timeIntervalSince1970
        let shouldKick = !fresh && (inFlight == nil) && now - lastWarmKickAt >= warmCooldown
        if shouldKick { lastWarmKickAt = now }
        lock.unlock()
        if shouldKick {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.loadCatalog(force: false)
            }
        }
        var result: [String: String] = [:]
        for name in names {
            if let custom = customAvatarURLString(for: name) { result[name] = custom; continue }
            guard let key = PeachPerformerRules.identityKey(name), let url = table[key], !url.isEmpty else { continue }
            result[name] = url
        }
        return result
    }

    public func cachedAvatarURL(for name: String) -> String? {
        if let custom = customAvatarURLString(for: name) { return custom }
        guard let key = PeachPerformerRules.identityKey(name) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return catalog[key]
    }

    /// 详情页等非刮削热路径按需加载完整目录。
    public func avatars(for names: [String]) async -> [String: String] {
        let table = await loadCatalog()
        var result: [String: String] = [:]
        for name in names {
            if let custom = customAvatarURLString(for: name) { result[name] = custom; continue }
            guard let key = PeachPerformerRules.identityKey(name), let url = table[key], !url.isEmpty else { continue }
            result[name] = url
        }
        return result
    }

    // MARK: - 自定义头像

    public func customAvatarURLString(for name: String) -> String? {
        guard let key = PeachPerformerRules.identityKey(name), !key.isEmpty else { return nil }
        let defaults = UserDefaults.standard.dictionary(forKey: "PeachPerformerCustomAvatars") as? [String: String] ?? [:]
        guard let value = defaults[key], let url = URL(string: value), url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.absoluteString
    }

    public func setCustomAvatar(filePath: String, for name: String) {
        guard let key = PeachPerformerRules.identityKey(name), !key.isEmpty else { return }
        let url = URL(fileURLWithPath: filePath)
        guard url.isFileURL, FileManager.default.fileExists(atPath: filePath) else { return }
        var saved = UserDefaults.standard.dictionary(forKey: "PeachPerformerCustomAvatars") as? [String: String] ?? [:]
        saved[key] = url.absoluteString
        UserDefaults.standard.set(saved, forKey: "PeachPerformerCustomAvatars")
    }

    public func clearCustomAvatar(for name: String) {
        guard let key = PeachPerformerRules.identityKey(name), !key.isEmpty else { return }
        var saved = UserDefaults.standard.dictionary(forKey: "PeachPerformerCustomAvatars") as? [String: String] ?? [:]
        saved.removeValue(forKey: key)
        UserDefaults.standard.set(saved, forKey: "PeachPerformerCustomAvatars")
    }

    /// 把头像 URL 下载到本机头像库目录，返回本地路径；失败返回 nil。
    public func persistAvatarImage(named name: String, urlString: String) async -> String? {
        guard let key = PeachPerformerRules.identityKey(name), !key.isEmpty, let url = URL(string: urlString) else { return nil }
        let directory = PeachPaths.avatarsRoot
        try? PeachPaths.ensureDirectory(directory)
        let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased()
        let target = directory.appendingPathComponent("\(PeachHash.sha256Hex(key)).\(ext)")
        if FileManager.default.fileExists(atPath: target.path) { return target.path }
        guard let response = try? await PeachHTTPClient.shared.fetch(
            urlString: urlString,
            headers: ["Referer": "https://javranking.cc/"],
            timeout: 15,
            allowBrowserFallback: false,
            maxAttempts: 1
        ), response.statusCode == 200, response.data.count > 200 else { return nil }
        do {
            try response.data.write(to: target, options: .atomic)
            return target.path
        } catch {
            return nil
        }
    }
}