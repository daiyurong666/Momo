import Foundation

// MARK: - 最小 Linux 桩：只覆盖 PeachModels.swift + PeachMetadataScraper.swift 的依赖

public enum PeachText {
    public static func fullwidthToHalfwidth(_ input: String) -> String {
        input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
    }
    public static func firstMatch(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return "" }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > group else { return "" }
        let range = match.range(at: group)
        return range.location == NSNotFound ? "" : ns.substring(with: range)
    }
}

public enum PeachHash {
    public static func sha256Hex(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 { hash ^= UInt64(byte); hash = hash &* 0x100000001b3 }
        return String(format: "%016llx", hash)
    }
}

public enum PeachPerformerRules {
    public static func sanitizedNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
            return trimmed
        }
    }
    public static func foldHonorificName(_ name: String?) -> String? { name }
}

public enum PeachError: LocalizedError {
    case message(String)
    case cancelled
    case auth(String)
    case network(Int, String)
    case notFound(String)
    public var errorDescription: String? {
        switch self {
        case .message(let text), .auth(let text), .notFound(let text): return text
        case .cancelled: return "任务已取消"
        case .network(let status, let text): return "HTTP \(status)：\(text)"
        }
    }
    public var isCancellation: Bool { if case .cancelled = self { return true }; return false }
    public var isAuth: Bool { if case .auth = self { return true }; return false }
}

public enum PeachJSON {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    public static func save<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

public enum PeachPaths {
    public static let root: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mom-scrape-sim-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    public static func databaseFile(_ name: String) -> URL {
        let dir = root.appendingPathComponent("Database", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }
}

public final class SimLogCounter: @unchecked Sendable {
    public static let shared = SimLogCounter()
    private let lock = NSLock()
    private var count = 0
    private var lines: [String] = []
    public func add(_ message: String) {
        lock.lock(); count += 1
        if lines.count < 20 { lines.append(message) }
        lock.unlock()
    }
    public var total: Int { lock.lock(); defer { lock.unlock() }; return count }
    public var sample: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
public func PeachLog(_ message: String) { SimLogCounter.shared.add(message) }

public final class PeachLock: @unchecked Sendable {
    private let value = NSLock()
    public init() {}
    public func lock() { value.lock() }
    public func unlock() { value.unlock() }
}

public enum PeachAdHostFilter {
    public static func isAdURL(_ url: URL) -> Bool { false }
}

public enum PeachCodeMatcher {
    public static func key(_ raw: String) -> String {
        PeachText.fullwidthToHalfwidth(raw).uppercased().filter { $0.isLetter || $0.isNumber }
    }
}

public final class PeachSettingsStore: @unchecked Sendable {
    public static let shared = PeachSettingsStore()
    public var config = PeachPipelineConfig()
    public func snapshot() -> PeachPipelineConfig { config }
}

// MARK: - 刮削源与错误

public enum PeachScrapeFailure: Error, LocalizedError {
    case miss(String)
    case transient(String)
    case verification(String)
    case cancelled
    public var errorDescription: String? {
        switch self {
        case .miss(let t), .transient(let t), .verification(let t): return t
        case .cancelled: return "刮削任务已取消"
        }
    }
    public var isCancellation: Bool { if case .cancelled = self { return true }; return false }
}

public enum PeachScraperSourceKind: String, CaseIterable, Codable, Sendable {
    case javranking, jable, whos, missav, dmm, fanza, onepondo = "1pondo", kmib, fc2, fc2cmadb, fc2ppvdb, javten
    case avbase, javbus, javdb, supjav, javlibrary, sougouwiki, av_neme, av_name, stashdb, theporndb
    case vixenNetwork = "vixen-network", r18dev, prestige, mgstage, faleno, dahlia, makers, fc2club
    case freejavbt, airav, avsox, javarchive

    public var title: String { rawValue }
    public var host: String { "\(rawValue).example" }
    public var needsCredential: Bool { false }
}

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
    public static func codeType(forCode code: String, evidence: String = "") -> PeachScraperCodeType {
        let upper = code.uppercased()
        if upper.hasPrefix("FC2") { return .fc2 }
        if upper.range(of: "^[A-Z]{2,8}-?[0-9]{2,5}", options: .regularExpression) != nil { return .censored }
        return .unknown
    }
    public static func orderedSources(for type: PeachScraperCodeType) -> [PeachScraperSourceKind] {
        switch type {
        case .censored:
            return [.javbus, .javranking, .makers, .fanza, .dmm, .prestige, .faleno, .dahlia, .javdb, .r18dev, .avbase, .javlibrary, .whos, .missav, .jable, .supjav, .freejavbt, .airav]
        case .amateur:
            return [.javbus, .mgstage, .sougouwiki, .av_name, .av_neme, .javdb, .javranking, .r18dev]
        case .uncensored:
            return [.onepondo, .javbus, .javdb, .javlibrary, .avbase, .avsox, .javranking]
        case .fc2:
            return [.fc2, .fc2cmadb, .fc2ppvdb, .fc2club, .freejavbt, .airav, .javdb, .javten, .javranking, .javarchive]
        case .kmhr:
            return [.kmib]
        case .westernCN:
            return []
        case .unknown:
            return [.javbus, .javdb, .javranking]
        }
    }
    public static func isComplete(_ metadata: PeachMediaMetadata, type: PeachScraperCodeType) -> Bool {
        if metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if metadata.actorNames.isEmpty { return false }
        if metadata.releaseDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if type != .fc2 && type != .uncensored && metadata.year.isEmpty { return false }
        return true
    }
}

public final class PeachScraperCooldownCenter: @unchecked Sendable {
    public static let shared = PeachScraperCooldownCenter()
    private let lock = NSLock()
    private var cooldown: [PeachScraperSourceKind: Date] = [:]
    private var hosts: [(String, Date)] = []
    private var offlineUntil: Date?
    private init() {}
    public func recordFailure(source: PeachScraperSourceKind, failure: PeachScrapeFailure) {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        switch failure {
        case .verification: cooldown[source] = now.addingTimeInterval(180)
        case .transient:
            cooldown[source] = now.addingTimeInterval(45)
            hosts.append((source.host, now))
            hosts.removeAll { now.timeIntervalSince($0.1) > 30 }
            if Set(hosts.map(\.0)).count >= 8 { offlineUntil = now.addingTimeInterval(45) }
        default: break
        }
    }
    public func recordSuccess(source: PeachScraperSourceKind) {
        lock.lock(); cooldown.removeValue(forKey: source); lock.unlock()
    }
    public func isCoolingDown(_ source: PeachScraperSourceKind) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = cooldown[source] else { return false }
        if Date() >= until { cooldown.removeValue(forKey: source); return false }
        return true
    }
    public func isGlobalOffline() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = offlineUntil else { return false }
        if Date() >= until { offlineUntil = nil; return false }
        return true
    }
    public func globalOfflineRemaining() -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let until = offlineUntil else { return 0 }
        return max(0, until.timeIntervalSinceNow)
    }
    public func waitUntilOnlineIfNeeded() async throws {
        while isGlobalOffline() {
            let step = min(1.0, max(0.2, globalOfflineRemaining()))
            try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
        }
    }
    public func resetAll() {
        lock.lock(); cooldown.removeAll(); hosts.removeAll(); offlineUntil = nil; lock.unlock()
    }
}

public enum PeachCacheLookup {
    case hit(PeachMediaMetadata)
    case miss
}

public final class PeachScrapeCacheStore: @unchecked Sendable {
    public static let shared = PeachScrapeCacheStore()
    private let lock = NSLock()
    private var entries: [String: (hit: Bool, metadata: PeachMediaMetadata?)] = [:]
    private init() {}
    private func key(_ source: PeachScraperSourceKind, _ code: String) -> String { "\(source.rawValue)|\(PeachCodeMatcher.key(code))" }
    public func get(source: PeachScraperSourceKind, code: String) -> PeachCacheLookup? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key(source, code)] else { return nil }
        if entry.hit, let m = entry.metadata { return .hit(m) }
        return .miss
    }
    public func putHit(source: PeachScraperSourceKind, code: String, metadata: PeachMediaMetadata) {
        lock.lock(); entries[key(source, code)] = (true, metadata); lock.unlock()
    }
    public func putMiss(source: PeachScraperSourceKind, code: String) {
        lock.lock(); entries[key(source, code)] = (false, nil); lock.unlock()
    }
    public func clear() { lock.lock(); entries.removeAll(); lock.unlock() }
}

public enum PeachScraperEngine {
    public typealias SimHandler = @Sendable (String, PeachScraperSourceKind, Bool) async throws -> PeachMediaMetadata
    public static let handlerLock = NSLock()
    nonisolated(unsafe) public static var simHandler: SimHandler?

    public static func metadata(for code: String, source: PeachScraperSourceKind) async throws -> PeachMediaMetadata {
        guard let handler = simHandler else { throw PeachScrapeFailure.miss("模拟未注入") }
        return try await handler(code, source, false)
    }
    public static func searchMetadata(for code: String, source: PeachScraperSourceKind) async throws -> PeachMediaMetadata {
        guard let handler = simHandler else { throw PeachScrapeFailure.miss("模拟未注入") }
        return try await handler(code, source, true)
    }
    public static func mapError(_ error: PeachError, source: PeachScraperSourceKind) -> PeachScrapeFailure {
        if error.isCancellation { return .cancelled }
        return .transient(error.localizedDescription)
    }
}

public struct Peach115ClientIdentity {
    public static func name(for app: String) -> String { app.isEmpty ? "115 已登录账号" : app }
}
