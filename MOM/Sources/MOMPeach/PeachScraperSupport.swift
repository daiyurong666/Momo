import MOMGate
import Foundation

// MARK: - 错误分类与源定义

public enum PeachScrapeFailure: Error, LocalizedError {
    case miss(String)
    case transient(String)
    case verification(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .miss(let text): return text
        case .transient(let text): return text
        case .verification(let text): return text
        case .cancelled: return "刮削任务已取消"
        }
    }

    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }
}

public enum PeachScraperSourceKind: String, CaseIterable, Codable, Sendable {
    case javranking, jable, whos, dmm, fanza, onepondo = "1pondo", kmib, fc2, fc2cmadb, fc2ppvdb, javten
    case avbase, javbus, javdb, javlibrary, sougouwiki, av_neme, av_name, stashdb, theporndb
    case vixenNetwork = "vixen-network", r18dev, prestige, mgstage, faleno, dahlia, makers, fc2club
    case freejavbt, airav, avsox, javarchive

    /// 5.1 源定义统一来自 MOMScrapeSourceCatalog，保证过门能力页与刮削器使用同一份名称/域名。
    public var info: MOMScrapeSourceInfo? { MOMScrapeSourceCatalog.info(id: rawValue) }

    public var title: String { info?.title ?? rawValue }

    public var host: String { info?.host ?? rawValue }

    public var baseURLString: String { info?.baseURLString ?? "https://\(host)/" }

    public var category: MOMScrapeSourceCategory { info?.category ?? .index }

    public var needsCredential: Bool { info?.needsCredential ?? false }
}

public struct PeachScraperSourceDefinition: Identifiable, Hashable, Sendable {
    public var id: PeachScraperSourceKind
    public var title: String
    public var host: String
    public var needsCredential: Bool
}

// MARK: - 番号类型与源链（对齐 5.1 PeachScraperSourceChain）

public enum PeachScraperCodeType: String, Sendable {
    case censored, amateur, uncensored, fc2, kmhr, westernCN, unknown

    public var localizedName: String {
        switch self {
        case .censored: return "常规有码"
        case .amateur: return "素人"
        case .uncensored: return "无码"
        case .fc2: return "FC2"
        case .kmhr: return "韩系"
        case .westernCN: return "国产/欧美"
        case .unknown: return "未判型"
        }
    }
}

public enum PeachScraperSourceChain {
    private static let kmibPrefixes: Set<String> = [
        "SOY", "KMP", "KMHR", "KIB", "MIB", "KVR", "KOR", "KMC", "HYK", "HODV", "MVR", "KMD", "KMP",
    ]

    public static func codeType(forCode code: String, evidence: String = "") -> PeachScraperCodeType {
        let upper = code.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = PeachCodeRules.normaliseCodeKey(code)
        let lower = evidence.lowercased() + " " + code.lowercased()
        if PeachCodeRules.isFC2Code(code) || upper.hasPrefix("FC2") || upper.range(of: "FC2[-_. ]?PPV", options: .regularExpression) != nil { return .fc2 }
        if upper.range(of: "^(300MIUM|300NTK|SIRO|STP|STN|261ARA|MUM|MIDE|URKK|HMDN)", options: .regularExpression) != nil
            || upper.contains("MIUM") || upper.hasPrefix("ARA") || PeachCodeRules.isAmateurCode(normalized) {
            return .amateur
        }
        if PeachCodeRules.isKoreanMibCode(code) { return .kmhr }
        let kmibPattern = "^([A-Z]{2,4})[-_]([0-9]{3,5})$"
        if let prefix = PeachText.firstMatch(kmibPattern, in: upper).nilIfEmpty, kmibPrefixes.contains(prefix) {
            // SOY-101 / KMHR-001 等字母-数字写法进入韩国 MIB 链。
            if prefix == "SOY" || prefix == "KMHR" || prefix == "KMP" || prefix == "KIB" { return .kmhr }
        }
        if upper.range(of: "^(KMHR|Korean|CHN|CN-|MD-|MAD)", options: [.regularExpression, .caseInsensitive]) != nil ||
            lower.contains("korean") || lower.contains("国产") || lower.contains("欧美") || lower.contains("western") {
            return (lower.contains("western") || lower.contains("欧美")) ? .westernCN : .kmhr
        }
        let tokyo = PeachCodeRules.tokyoHotCode(code)
        let heyzo = normalized.hasPrefix("HEYZO-")
        let uncensoredEvidence = lower.contains("1pon") || lower.contains("一本道") || lower.contains("heyzo") || lower.contains("tokyo-hot") || lower.contains("carib") || lower.contains("xxx-av") || lower.contains("无码")
        if PeachCodeRules.isDateStyle(code) || !tokyo.isEmpty || heyzo
            || upper.range(of: "^(CARIB|TOKYO)", options: .regularExpression) != nil || uncensoredEvidence {
            return .uncensored
        }
        if PeachCodeRules.isJavCode(normalized) { return .censored }
        if upper.range(of: "^[A-Z]{2,8}-?[0-9]{2,5}", options: .regularExpression) != nil { return .censored }
        return .unknown
    }

    /// 自动刮削快速通道：JavBus 通常 0.2–1.7 秒命中核心字段，JavRanking 紧随其后提供完整封面/剧照；
    /// 常规链把两者排在前二，慢源与挑战验证源后置，先到完整元数据与可靠剧照立即收尾。
    public static func orderedSources(for type: PeachScraperCodeType) -> [PeachScraperSourceKind] {
        switch type {
        case .censored:
            return [.javbus, .javranking, .makers, .fanza, .dmm, .prestige, .faleno, .dahlia, .javdb, .r18dev, .avbase, .javlibrary, .whos, .jable, .freejavbt, .airav]
        case .amateur:
            return [.javbus, .mgstage, .sougouwiki, .av_name, .av_neme, .javdb, .javranking, .r18dev]
        case .uncensored:
            return [.onepondo, .javbus, .javdb, .javlibrary, .avbase, .avsox, .javranking]
        case .fc2:
            return [.fc2, .fc2cmadb, .fc2ppvdb, .fc2club, .freejavbt, .airav, .javdb, .javten, .javranking, .javarchive]
        case .kmhr:
            return [.kmib]
        case .westernCN:
            // Vixen 官方站无需个人 Key；StashDB / ThePornDB 需要个人 API Key，由 evaluateSource 明确标记跳过。
            return [.vixenNetwork, .stashdb, .theporndb]
        case .unknown:
            return [.javbus, .javdb, .javranking]
        }
    }

    public static func isComplete(_ metadata: PeachMediaMetadata, type: PeachScraperCodeType) -> Bool {
        if metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if metadata.actorNames.isEmpty { return false }
        if metadata.releaseDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if type != .fc2 && type != .uncensored {
            if metadata.year.isEmpty { return false }
        }
        return true
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - 冷却中心（单源失败冷却 + 全球离线判定）

public final class PeachScraperCooldownCenter {
    public static let shared = PeachScraperCooldownCenter()
    private let lock = PeachLock()
    private var sourceCooldown: [PeachScraperSourceKind: Date] = [:]
    private var hostFailures: [(host: String, date: Date)] = []
    private var globalOfflineUntil: Date?
    private var lastOfflineLogAt: Date?

    private init() {}

    public func recordFailure(source: PeachScraperSourceKind, failure: PeachScrapeFailure) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        switch failure {
        case .verification:
            sourceCooldown[source] = now.addingTimeInterval(180)
            PeachLog("刮削源 \(source.rawValue) 需要验证/过门，冷却 180s")
        case .transient:
            sourceCooldown[source] = now.addingTimeInterval(45)
            hostFailures.append((source.host, now))
            hostFailures.removeAll { now.timeIntervalSince($0.date) > 30 }
            let hosts = Set(hostFailures.map(\.host))
            if hosts.count >= 8 && (globalOfflineUntil ?? .distantPast) < now {
                globalOfflineUntil = now.addingTimeInterval(45)
                lastOfflineLogAt = nil
                PeachLog("刮削全局断网判定：30s 内 \(hosts.count) 个不同主机失败，暂停在线源 45s（队列等待恢复，不把条目判失败）")
            }
        case .miss:
            break
        case .cancelled:
            break
        }
    }

    public func recordSuccess(source: PeachScraperSourceKind) {
        lock.lock()
        sourceCooldown.removeValue(forKey: source)
        lock.unlock()
    }

    public func isCoolingDown(_ source: PeachScraperSourceKind) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = sourceCooldown[source] else { return false }
        if Date() >= until {
            sourceCooldown.removeValue(forKey: source)
            return false
        }
        return true
    }

    public func isGlobalOffline() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = globalOfflineUntil else { return false }
        if Date() >= until {
            globalOfflineUntil = nil
            return false
        }
        return true
    }

    public func globalOfflineRemaining() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard let until = globalOfflineUntil else { return 0 }
        return max(0, until.timeIntervalSinceNow)
    }

    /// 全局断网判定生效时让刮削工作协程等待恢复（可被停止取消），而不是把整批条目直接标记失败。
    public func waitUntilOnlineIfNeeded() async throws {
        while isGlobalOffline() {
            let remaining = globalOfflineRemaining()
            lock.lock()
            let now = Date()
            let shouldLog = lastOfflineLogAt.map { now.timeIntervalSince($0) >= 5 } ?? true
            if shouldLog { lastOfflineLogAt = now }
            lock.unlock()
            if shouldLog {
                PeachLog("刮削等待全局冷却恢复：剩余 \(Int(ceil(remaining)))s，队列暂停等待而非判失败")
            }
            let step = min(1.0, max(0.2, remaining))
            try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
        }
    }

    public func resetAll() {
        lock.lock()
        sourceCooldown.removeAll()
        hostFailures.removeAll()
        globalOfflineUntil = nil
        lastOfflineLogAt = nil
        lock.unlock()
    }
}

// MARK: - 来源缓存（成功 24h / miss 7d / 容量 256 LRU）

public enum PeachCacheLookup {
    case hit(PeachMediaMetadata)
    case miss
}

public final class PeachScrapeCacheStore {
    public static let shared = PeachScrapeCacheStore()
    private struct Entry: Codable {
        var hit: Bool
        var metadata: PeachMediaMetadata?
        var expiresAt: Date
    }
    private let lock = PeachLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let fileURL = PeachPaths.databaseFile("scrape-cache.json")
    private let capacity = 256

    private init() {
        if let saved = PeachJSON.load([String: Entry].self, from: fileURL) {
            let now = Date()
            entries = saved.filter { $0.value.expiresAt > now }
            order = entries.keys.sorted()
        }
    }

    private func key(_ source: PeachScraperSourceKind, code: String) -> String {
        "\(source.rawValue)|\(PeachCodeMatcher.key(code))"
    }

    public func get(source: PeachScraperSourceKind, code: String) -> PeachCacheLookup? {
        let cacheKey = key(source, code: code)
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[cacheKey] else { return nil }
        if entry.expiresAt <= Date() {
            entries.removeValue(forKey: cacheKey)
            order.removeAll { $0 == cacheKey }
            return nil
        }
        order.removeAll { $0 == cacheKey }
        order.append(cacheKey)
        if entry.hit, let metadata = entry.metadata { return .hit(metadata) }
        return .miss
    }

    public func putHit(source: PeachScraperSourceKind, code: String, metadata: PeachMediaMetadata) {
        put(key: key(source, code: code), entry: Entry(hit: true, metadata: metadata, expiresAt: Date().addingTimeInterval(24 * 3600)))
    }

    public func putMiss(source: PeachScraperSourceKind, code: String) {
        put(key: key(source, code: code), entry: Entry(hit: false, metadata: nil, expiresAt: Date().addingTimeInterval(7 * 24 * 3600)))
    }

    private func put(key: String, entry: Entry) {
        lock.lock()
        entries[key] = entry
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        let snapshot = entries
        lock.unlock()
        PeachJSON.save(snapshot, to: fileURL)
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        order.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - JavRanking 索引存储（内存 30 分钟缓存 + 磁盘回退 + 流式 compact）

public final class PeachJavRankingIndexStore {
    public static let shared = PeachJavRankingIndexStore()

    public typealias CompactIndex = PeachJavRankingCompactIndex

    private let lock = PeachLock()
    private var cached: CompactIndex?
    private var cachedAt: Date?
    private var inFlight: Task<CompactIndex, Error>?
    private let cacheDir = PeachPaths.supportRoot.appendingPathComponent("Cache", isDirectory: true)
    private var rawURL: URL { cacheDir.appendingPathComponent("javranking-index.json") }
    private var metaURL: URL { cacheDir.appendingPathComponent("javranking-index.meta.json") }
    private let memoryTTL: TimeInterval = 6 * 3600

    private init() {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public func index(forceRefresh: Bool = false) async throws -> CompactIndex {
        let startTask: Task<CompactIndex, Error>? = {
            lock.lock()
            defer { lock.unlock() }
            if !forceRefresh, cached != nil, let cachedAt, Date().timeIntervalSince(cachedAt) < memoryTTL { return nil }
            if !forceRefresh, let inFlight { return inFlight }
            let task = Task<CompactIndex, Error> { [weak self] in
                guard let self else { throw PeachScrapeFailure.transient("JavRanking 索引存储已释放") }
                return try await self.loadIndex(forceRefresh: forceRefresh)
            }
            inFlight = task
            return task
        }()
        if let startTask {
            do {
                let result = try await startTask.value
                lock.lock()
                inFlight = nil
                lock.unlock()
                return result
            } catch {
                lock.lock()
                inFlight = nil
                lock.unlock()
                throw error
            }
        }
        lock.lock()
        let ready = cached
        lock.unlock()
        if let ready { return ready }
        throw PeachScrapeFailure.transient("JavRanking 索引不可用")
    }

    private func loadIndex(forceRefresh: Bool) async throws -> CompactIndex {
        let diskMetaAge: TimeInterval? = {
            let date = PeachJSON.load([String: Double].self, from: metaURL)?["savedAt"].map { Date(timeIntervalSince1970: $0) }
            return date.map { Date().timeIntervalSince($0) }
        }()
        var diskCompact: CompactIndex?
        if FileManager.default.fileExists(atPath: rawURL.path) {
            if let data = try? Data(contentsOf: rawURL), !data.isEmpty {
                let parsed = Self.compact(rawData: data)
                if parsed.videosByCode.isEmpty == false {
                    diskCompact = parsed
                    if let age = diskMetaAge, age < memoryTTL, !forceRefresh {
                        lock.lock(); cached = parsed; cachedAt = Date(); lock.unlock()
                        PeachLog("JavRanking 索引磁盘命中 codes=\(parsed.videosByCode.count) age=\(Int(age))s")
                        return parsed
                    }
                }
            }
        }
        do {
            let response = try await PeachHTTPClient.shared.fetch(
                urlString: "https://javranking.cc/zh-hans/search-index.json",
                headers: ["Accept": "application/json", "Referer": "https://javranking.cc/zh-hans/"],
                timeout: 35
            )
            guard response.data.count > 1024 else { throw PeachScrapeFailure.transient("JavRanking 索引内容过小") }
            let compact = Self.compact(rawData: response.data)
            guard !compact.videosByCode.isEmpty else { throw PeachScrapeFailure.transient("JavRanking 索引结构已变化") }
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try? response.data.write(to: rawURL, options: .atomic)
            PeachJSON.save(["savedAt": Date().timeIntervalSince1970], to: metaURL)
            lock.lock(); cached = compact; cachedAt = Date(); lock.unlock()
            PeachLog("JavRanking 索引刷新成功 codes=\(compact.videosByCode.count) entities=\(compact.entities.count) bytes=\(response.data.count)")
            return compact
        } catch let failure as PeachScrapeFailure {
            if let diskCompact {
                PeachLog("JavRanking 索引刷新失败，回退旧磁盘索引：\(failure.localizedDescription)")
                lock.lock(); cached = diskCompact; cachedAt = Date(); lock.unlock()
                return diskCompact
            }
            throw failure
        } catch {
            if let diskCompact {
                PeachLog("JavRanking 索引网络失败，回退旧磁盘索引：\(error.localizedDescription)")
                lock.lock(); cached = diskCompact; cachedAt = Date(); lock.unlock()
                return diskCompact
            }
            throw PeachScrapeFailure.transient("JavRanking 索引获取失败：\(error.localizedDescription)")
        }
    }

    private static func compact(rawData: Data) -> CompactIndex {
        PeachJavRankingIndexParser.compact(rawData: rawData)
    }

    public func match(code: String, index: CompactIndex) throws -> (video: [String: Any], entities: [[String: Any]], femaleKeys: Set<String>, maleKeys: Set<String>) {
        let candidates = [
            PeachCodeMatcher.key(code),
            code.uppercased(),
            code.uppercased().replacingOccurrences(of: "-", with: ""),
            code.lowercased().uppercased(),
        ]
        var matches: [[String: Any]] = []
        var seenIDs = Set<String>()
        for key in candidates {
            for video in index.videosByCode[key] ?? [] {
                let id = "\(video["code"] ?? "")|\(video["videoId"] ?? "")"
                if seenIDs.insert(id).inserted { matches.append(video) }
            }
        }
        if matches.count == 1, let video = matches.first {
            return (video, index.entities, index.femaleKeys, index.maleKeys)
        }
        if matches.isEmpty { throw PeachScrapeFailure.miss("JavRanking 完整索引中没有这个番号") }
        throw PeachScrapeFailure.transient("JavRanking 同番号对应多个作品，已拒绝猜测")
    }

    public func fastActressNames(code: String) -> (names: [String], avatars: [String: String]) {
        lock.lock()
        let index = cached
        lock.unlock()
        guard let index, let match = try? self.match(code: code, index: index) else { return ([], [:]) }
        let video = match.video
        let base = URL(string: "https://javranking.cc/zh-hans/")
        var names: [String] = []
        var avatars: [String: String] = [:]
        var seen = Set<String>()
        for link in (video["actorLinks"] as? [[String: Any]]) ?? [] {
            if (link["gender"] as? String)?.lowercased() == "male" { continue }
            guard let name = link["name"] as? String, !name.isEmpty, name.count <= 80 else { continue }
            let identity = PeachPerformerRules.identityKey(name) ?? name.lowercased()
            if !seen.insert(identity).inserted { continue }
            names.append(name)
            if let slug = link["slug"] as? String, let avatar = match.entities.first(where: { ($0["slug"] as? String) == slug })?["imageUrl"] as? String, !avatar.isEmpty {
                avatars[name] = PeachText.absoluteURLString(avatar, base: base)
            }
        }
        return (names, avatars)
    }

    public func femaleActressEntities() async -> [[String: Any]] {
        guard let index = try? await self.index() else { return [] }
        return index.entities.filter { ($0["kind"] as? String) == "actor" && ($0["gender"] as? String)?.lowercased() == "female" }
    }
}