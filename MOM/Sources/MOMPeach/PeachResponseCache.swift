import Foundation

// MARK: - HTTP 响应缓存（Cache-Control / Expires / ETag 304 / LRU / 磁盘持久化 / 开发回放）

public enum PeachHTTPCacheStatus: String, Sendable, Equatable {
    case miss
    case hit
    case revalidated
}

public enum PeachCacheReplayMode: String, Sendable, Equatable, Codable {
    case normal
    case replayOnly
}

public struct PeachResponseCacheConfiguration: Sendable, Equatable {
    public var maxEntries: Int
    public var maxBodyBytes: Int
    public var maxTotalBytes: Int
    public var defaultTTL: TimeInterval
    public var maxTTL: TimeInterval
    public var diskDirectory: URL?
    public var replayMode: PeachCacheReplayMode

    public init(
        maxEntries: Int = 64,
        maxBodyBytes: Int = 4 * 1024 * 1024,
        maxTotalBytes: Int = 16 * 1024 * 1024,
        defaultTTL: TimeInterval = 0,
        maxTTL: TimeInterval = 3600,
        diskDirectory: URL? = nil,
        replayMode: PeachCacheReplayMode = .normal
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxBodyBytes = max(0, maxBodyBytes)
        self.maxTotalBytes = max(0, maxTotalBytes)
        self.defaultTTL = max(0, defaultTTL)
        self.maxTTL = max(0, maxTTL)
        self.diskDirectory = diskDirectory
        self.replayMode = replayMode
    }
}

public struct PeachCachedHTTPResponse: Codable, Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data
    public let finalURL: URL?
    public let text: String
    public let encoding: String
    public let storedAt: Date
    public let expiresAt: Date
    public let requiresRevalidation: Bool
    public let etag: String?
    public let lastModified: String?

    public var hasValidator: Bool {
        etag != nil || lastModified != nil
    }
}

public enum PeachResponseCacheLookup: Sendable {
    case miss
    case fresh(PeachCachedHTTPResponse)
    case stale(PeachCachedHTTPResponse)
}

public struct PeachResponseCacheStats: Sendable, Equatable {
    public let hits: Int
    public let misses: Int
    public let revalidated: Int
    public let stores: Int
    public let evictions: Int
    public let entries: Int
    public let totalBytes: Int
}

public final class PeachHTTPResponseCache: @unchecked Sendable {
    private struct Entry {
        let response: PeachCachedHTTPResponse
        let byteCount: Int
    }

    private struct DiskRecord: Codable {
        let key: String
        let response: PeachCachedHTTPResponse
    }

    public let configuration: PeachResponseCacheConfiguration
    private let lock = PeachLock()
    private let diskQueue = DispatchQueue(label: "com.hzs.mom.peach.responsecache.disk", qos: .utility)
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var totalBytes = 0
    private var hits = 0
    private var misses = 0
    private var revalidated = 0
    private var stores = 0
    private var evictions = 0

    public init(configuration: PeachResponseCacheConfiguration = PeachResponseCacheConfiguration()) {
        self.configuration = configuration
        loadFromDiskLocked()
    }

    public static func cacheKey(url: URL, acceptHeader: String?) -> String {
        var normalizedURL = url
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.fragment = nil
            normalizedURL = components.url ?? url
        }
        let accept = (acceptHeader ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedURL.absoluteString + "\naccept:" + accept
    }

    public func lookup(key: String, now: Date = Date()) -> PeachResponseCacheLookup {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else {
            misses += 1
            return .miss
        }
        touchOrderLocked(key)
        let response = entry.response
        if configuration.replayMode == .replayOnly {
            hits += 1
            return .fresh(response)
        }
        if !response.requiresRevalidation && response.expiresAt > now {
            hits += 1
            return .fresh(response)
        }
        return .stale(response)
    }

    public func store(
        key: String,
        statusCode: Int,
        headers: [String: String],
        data: Data,
        finalURL: URL?,
        text: String,
        encoding: String,
        now: Date = Date()
    ) {
        guard statusCode == 200 else { return }
        guard data.count <= configuration.maxBodyBytes else { return }
        guard !Self.hasSetCookie(headers) else { return }
        guard !Self.isVaryWildcard(headers) else { return }

        let directives = Self.directives(headers: headers)
        guard !directives.noStore, !directives.isPrivate else { return }
        guard !Self.isPragmaNoCache(headers) || directives.noCache else { return }

        let etag = PeachHTTPHeaders.value("ETag", in: headers)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastModified = PeachHTTPHeaders.value("Last-Modified", in: headers)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasValidator = (etag?.isEmpty == false) || (lastModified?.isEmpty == false)
        let ttl = Self.freshnessLifetime(headers: headers, now: now, configuration: configuration)
        var requiresRevalidation = directives.noCache || ttl <= 0
        if requiresRevalidation && !hasValidator {
            lock.lock()
            removeLocked(key)
            lock.unlock()
            return
        }
        if ttl <= 0 && hasValidator {
            requiresRevalidation = true
        }
        let boundedTTL = min(max(0, ttl), configuration.maxTTL)
        let expiresAt = requiresRevalidation ? now : now.addingTimeInterval(boundedTTL)
        let cached = PeachCachedHTTPResponse(
            statusCode: statusCode,
            headers: headers,
            data: data,
            finalURL: finalURL,
            text: text,
            encoding: encoding,
            storedAt: now,
            expiresAt: expiresAt,
            requiresRevalidation: requiresRevalidation,
            etag: etag?.isEmpty == false ? etag : nil,
            lastModified: lastModified?.isEmpty == false ? lastModified : nil
        )

        lock.lock()
        defer { lock.unlock() }
        if let old = entries[key] {
            totalBytes -= old.byteCount
        }
        let entry = Entry(response: cached, byteCount: data.count)
        entries[key] = entry
        touchOrderLocked(key)
        totalBytes += entry.byteCount
        stores += 1
        trimLocked()
        persistLocked(key, response: cached)
    }

    @discardableResult
    public func refreshAfter304(
        key: String,
        cached: PeachCachedHTTPResponse,
        mergedHeaders: [String: String],
        now: Date = Date()
    ) -> PeachCachedHTTPResponse {
        let directives = Self.directives(headers: mergedHeaders)
        let etag = PeachHTTPHeaders.value("ETag", in: mergedHeaders)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastModified = PeachHTTPHeaders.value("Last-Modified", in: mergedHeaders)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ttl = Self.freshnessLifetime(headers: mergedHeaders, now: now, configuration: configuration)
        let requiresRevalidation = directives.noCache || ttl <= 0
        let updated = PeachCachedHTTPResponse(
            statusCode: cached.statusCode,
            headers: mergedHeaders,
            data: cached.data,
            finalURL: cached.finalURL,
            text: cached.text,
            encoding: cached.encoding,
            storedAt: now,
            expiresAt: requiresRevalidation ? now : now.addingTimeInterval(min(max(0, ttl), configuration.maxTTL)),
            requiresRevalidation: requiresRevalidation,
            etag: etag?.isEmpty == false ? etag : cached.etag,
            lastModified: lastModified?.isEmpty == false ? lastModified : cached.lastModified
        )
        lock.lock()
        defer { lock.unlock() }
        revalidated += 1
        if let old = entries[key] { totalBytes -= old.byteCount }
        let entry = Entry(response: updated, byteCount: updated.data.count)
        entries[key] = entry
        touchOrderLocked(key)
        totalBytes += entry.byteCount
        trimLocked()
        persistLocked(key, response: updated)
        return updated
    }

    public func remove(key: String) {
        lock.lock()
        defer { lock.unlock() }
        removeLocked(key)
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        order.removeAll()
        totalBytes = 0
        let directory = configuration.diskDirectory
        lock.unlock()
        guard let directory else { return }
        diskQueue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "peachcache" {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    public func stats() -> PeachResponseCacheStats {
        lock.lock()
        defer { lock.unlock() }
        return PeachResponseCacheStats(
            hits: hits,
            misses: misses,
            revalidated: revalidated,
            stores: stores,
            evictions: evictions,
            entries: entries.count,
            totalBytes: totalBytes
        )
    }

    // MARK: - 磁盘持久化

    private static func diskFileName(key: String) -> String {
        var hash: UInt64 = 0xCBF29CE484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001B3
        }
        return String(format: "%016llx.peachcache", hash)
    }

    private func ensureDiskDirectoryLocked() -> URL? {
        guard let directory = configuration.diskDirectory else { return nil }
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    /// 编码与写盘全部移到串行 I/O 队列，调用方只拷贝轻量引用，不再持缓存锁等待大响应体 JSON 编码/写盘。
    private func persistLocked(_ key: String, response: PeachCachedHTTPResponse) {
        guard let directory = configuration.diskDirectory else { return }
        let record = DiskRecord(key: key, response: response)
        let url = directory.appendingPathComponent(Self.diskFileName(key: key))
        diskQueue.async {
            if !FileManager.default.fileExists(atPath: directory.path) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            guard let encoded = try? JSONEncoder().encode(record) else { return }
            try? encoded.write(to: url, options: .atomic)
        }
    }

    private func deleteDiskLocked(_ key: String) {
        guard let directory = configuration.diskDirectory else { return }
        let url = directory.appendingPathComponent(Self.diskFileName(key: key))
        diskQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func loadFromDiskLocked() {
        guard let directory = ensureDiskDirectoryLocked() else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var loaded: [(String, PeachCachedHTTPResponse, Date)] = []
        let decoder = JSONDecoder()
        for file in files where file.pathExtension == "peachcache" {
            guard let data = try? Data(contentsOf: file), let record = try? decoder.decode(DiskRecord.self, from: data) else { continue }
            let response = record.response
            guard response.data.count <= configuration.maxBodyBytes else { continue }
            loaded.append((record.key, response, response.storedAt))
        }
        for (key, response, _) in loaded.sorted(by: { $0.2 < $1.2 }) {
            entries[key] = Entry(response: response, byteCount: response.data.count)
            order.append(key)
            totalBytes += response.data.count
        }
        trimLocked()
    }

    // MARK: - 304 头合并与指令解析

    public static func merge304Headers(cachedHeaders: [String: String], responseHeaders: [String: String]) -> [String: String] {
        var merged = cachedHeaders
        for (name, value) in responseHeaders {
            let lower = name.lowercased()
            if lower == "content-length" || lower == "content-encoding" { continue }
            PeachHTTPHeaders.setting(name, value: value, in: &merged)
        }
        return merged
    }

    private struct Directives {
        var noStore = false
        var isPrivate = false
        var noCache = false
        var maxAge: TimeInterval?
        var hasMaxAge = false
    }

    private static func directives(headers: [String: String]) -> Directives {
        var result = Directives()
        guard let raw = PeachHTTPHeaders.value("Cache-Control", in: headers) else { return result }
        for piece in raw.split(separator: ",") {
            let token = piece.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if token.isEmpty { continue }
            if token == "no-store" { result.noStore = true; continue }
            if token == "private" || token.hasPrefix("private=") { result.isPrivate = true; continue }
            if token == "no-cache" || token.hasPrefix("no-cache=") { result.noCache = true; continue }
            if token.hasPrefix("max-age=") {
                let rawValue = token.dropFirst("max-age=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if let seconds = TimeInterval(rawValue), seconds.isFinite {
                    result.maxAge = max(0, seconds)
                    result.hasMaxAge = true
                }
            }
        }
        return result
    }

    private static func freshnessLifetime(headers: [String: String], now: Date, configuration: PeachResponseCacheConfiguration) -> TimeInterval {
        let dir = directives(headers: headers)
        if dir.hasMaxAge {
            var ttl = dir.maxAge ?? 0
            if let ageRaw = PeachHTTPHeaders.value("Age", in: headers), let age = TimeInterval(ageRaw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                ttl = max(0, ttl - age)
            }
            return min(ttl, configuration.maxTTL)
        }
        if let expiresRaw = PeachHTTPHeaders.value("Expires", in: headers), let expires = PeachHTTPDate.parse(expiresRaw) {
            let base: Date
            if let dateRaw = PeachHTTPHeaders.value("Date", in: headers), let parsed = PeachHTTPDate.parse(dateRaw) {
                base = parsed
            } else {
                base = now
            }
            return min(max(0, expires.timeIntervalSince(base)), configuration.maxTTL)
        }
        if dir.noCache { return 0 }
        return min(max(0, configuration.defaultTTL), configuration.maxTTL)
    }

    private static func hasSetCookie(_ headers: [String: String]) -> Bool {
        headers.keys.contains { $0.lowercased() == "set-cookie" }
    }

    private static func isVaryWildcard(_ headers: [String: String]) -> Bool {
        guard let vary = PeachHTTPHeaders.value("Vary", in: headers) else { return false }
        return vary.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "*" }
    }

    private static func isPragmaNoCache(_ headers: [String: String]) -> Bool {
        guard let pragma = PeachHTTPHeaders.value("Pragma", in: headers)?.lowercased() else { return false }
        return pragma.contains("no-cache")
    }

    private func touchOrderLocked(_ key: String) {
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
    }

    private func removeLocked(_ key: String) {
        if let old = entries.removeValue(forKey: key) {
            totalBytes -= old.byteCount
        }
        order.removeAll { $0 == key }
        deleteDiskLocked(key)
    }

    private func trimLocked() {
        while order.count > configuration.maxEntries || (configuration.maxTotalBytes > 0 && totalBytes > configuration.maxTotalBytes) {
            guard let oldest = order.first else { break }
            order.removeFirst()
            if let removed = entries.removeValue(forKey: oldest) {
                totalBytes -= removed.byteCount
                evictions += 1
                deleteDiskLocked(oldest)
            }
        }
    }
}