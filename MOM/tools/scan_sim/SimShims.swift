import Foundation

// MARK: - 项目纯逻辑依赖的最小 Linux 桩（网络/持久化路径/哈希）

public enum PeachText {
    public static func fullwidthToHalfwidth(_ input: String) -> String {
        input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
    }
    public static func firstMatch(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return "" }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > group else { return "" }
        let range = match.range(at: group)
        return range.location == NSNotFound ? "" : ns.substring(with: range)
    }
    public static func allMatches(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive]) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > group else { return nil }
            let range = match.range(at: group)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
    }
}

public enum PeachHash {
    public static func sha256Hex(_ string: String) -> String {
        // 模拟只要求稳定唯一 ID；用 FNV-1a 64 位十六进制避免引入 CryptoKit。
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

public enum PeachPerformerRules {
    public static func sanitizedNames(_ names: [String]) -> [String] {
        names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    public static func foldHonorificName(_ name: String?) -> String? {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        for suffix in ["ちゃん", "さん"] where raw.hasSuffix(suffix) && raw.count > suffix.count {
            return raw.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}

public struct Peach115ClientIdentity {
    public static func name(for app: String) -> String {
        app.isEmpty ? "115 已登录账号" : app
    }
}

public enum PeachError: LocalizedError, Sendable {
    case message(String)
    case cancelled
    case auth(String)
    case network(Int, String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "任务已取消"
        case .auth(let text): return text
        case .network(let status, let text): return "HTTP \(status)：\(text)"
        case .notFound(let text): return text
        }
    }
    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }
    public var isAuth: Bool {
        if case .auth = self { return true }
        return false
    }
}

public enum PeachJSON {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }
    public static func save<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

public enum PeachPaths {
    public static let root: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mom-scan-sim-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    public static let documentsRoot: URL = {
        let url = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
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
        lock.lock()
        count += 1
        if lines.count < 8 { lines.append(message) }
        lock.unlock()
    }
    public var total: Int {
        lock.lock(); defer { lock.unlock() }; return count
    }
    public var sample: [String] {
        lock.lock(); defer { lock.unlock() }; return lines
    }
}

public func PeachLog(_ message: String) {
    SimLogCounter.shared.add(message)
}

// MARK: - 115 模拟数据源（3000 条）

public enum SimScanShape: String, Sendable {
    case dirs3000      // 根目录 3000 个子目录，每个 1 条视频（贴近用户真实挂载结构）
    case pages3000     // 单目录 6 页 × 500 条视频（验证分页大数组收敛）
    case artifactsMixed // 根目录 3 条视频：1 条产物齐全、2 条产物不齐（验证扫描实时归入未刮削）
    case incrementalBase // 增量扫描：根目录 2 个子目录
    case incrementalNew  // 增量扫描：根目录新增第 3 个子目录
}

public final class SimWorld: @unchecked Sendable {
    public static let shared = SimWorld()
    private let lock = NSLock()
    private var shape: SimScanShape = .dirs3000
    private var browseCalls = 0
    private var totalBatches = 0
    private var failingCIDs = Set<String>()

    public func configure(_ shape: SimScanShape, failingCIDs: [String] = []) {
        lock.lock()
        self.shape = shape
        browseCalls = 0
        self.failingCIDs = Set(failingCIDs)
        lock.unlock()
    }

    public var browseCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return browseCalls
    }

    public func page(cid: String, offset: Int, limit: Int) throws -> Peach115BrowsePage {
        lock.lock()
        browseCalls += 1
        let mode = shape
        let shouldFail = failingCIDs.contains(cid)
        lock.unlock()
        if shouldFail { throw PeachError.message("模拟目录读取失败") }
        let safeLimit = max(1, limit)
        if mode == .artifactsMixed {
            let names: [(String, Bool)] = [
                ("SSNI-001.mp4", false),
                ("SSNI-001.nfo", false),
                ("SSNI-001.jpg", false),
                ("SSNI-001-1.jpg", false),
                ("SSNI-002.mp4", false),
                ("SSNI-003.mp4", false),
                ("SSNI-003.nfo", false),
                ("SSNI-003.jpg", false),
                ("最新地址.txt", false),
                ("saved.url", false),
                ("setup.apk", false),
            ]
            let entries = names.enumerated().map { i, pair in
                Peach115Entry(id: "mix-\(i)", entryID: "mix-\(i)", name: pair.0, isDirectory: false, pickCode: "mixpc\(i)", parentID: cid, fileID: "mix-\(i)", bytes: pair.0.hasSuffix(".mp4") ? 2_000_000_000 : 1024, accountID: "acc-sim")
            }
            return Peach115BrowsePage(entries: entries, totalCount: entries.count, receivedCount: entries.count, path: "/LTX", offset: 0, limit: safeLimit, reachedEnd: true)
        }
        if mode == .incrementalBase || mode == .incrementalNew {
            if cid == "3553222009745835539" {
                let total = mode == .incrementalBase ? 2 : 3
                let start = min(max(0, offset), total)
                let end = min(total, start + safeLimit)
                let entries = (start..<end).map { i -> Peach115Entry in
                    let folder = String(format: "INC-%04d", i)
                    let id = String(format: "d-%04d", i)
                    return Peach115Entry(id: id, entryID: id, name: folder, isDirectory: true, parentID: cid, bytes: 0, accountID: "acc-sim")
                }
                return Peach115BrowsePage(entries: entries, totalCount: total, receivedCount: entries.count, path: "/LTX", offset: start, limit: safeLimit, reachedEnd: end >= total)
            }
            if cid.hasPrefix("d-") {
                let index = Int(cid.dropFirst(2)) ?? 0
                let videoName = String(format: "INC-%04d.mp4", index)
                let entry = Peach115Entry(id: "f-\(index)", entryID: "f-\(index)", name: videoName, isDirectory: false, pickCode: "pc\(index)", parentID: cid, fileID: "f-\(index)", bytes: 2_000_000_000, accountID: "acc-sim")
                var entries = [entry]
                if index == 0 {
                    entries.append(Peach115Entry(id: "junk-\(index)", entryID: "junk-\(index)", name: "saved.url", isDirectory: false, pickCode: "junkpc\(index)", parentID: cid, fileID: "junk-\(index)", bytes: 128, accountID: "acc-sim"))
                }
                return Peach115BrowsePage(entries: entries, totalCount: entries.count, receivedCount: entries.count, path: "/LTX/INC-\(index)", offset: 0, limit: safeLimit, reachedEnd: true)
            }
            return Peach115BrowsePage(entries: [], totalCount: 0, receivedCount: 0, offset: 0, limit: safeLimit, reachedEnd: true)
        }
        if mode == .dirs3000 {
            if cid == "3553222009745835539" {
                let total = 3000
                let start = min(max(0, offset), total)
                let end = min(total, start + safeLimit)
                let entries = (start..<end).map { i -> Peach115Entry in
                    let folder = String(format: "FOLDER-%04d", i)
                    let id = String(format: "d-%04d", i)
                    return Peach115Entry(id: id, entryID: id, name: folder, isDirectory: true, parentID: cid, bytes: 0, accountID: "acc-sim")
                }
                return Peach115BrowsePage(entries: entries, totalCount: total, receivedCount: entries.count, path: "/LTX", offset: start, limit: safeLimit, reachedEnd: end >= total)
            }
            if cid.hasPrefix("d-") {
                let index = Int(cid.dropFirst(2)) ?? 0
                let videoName = String(format: "SIM-%04d.mp4", index)
                let entry = Peach115Entry(id: "f-\(index)", entryID: "f-\(index)", name: videoName, isDirectory: false, pickCode: "pc\(index)", parentID: cid, fileID: "f-\(index)", bytes: 2_000_000_000, accountID: "acc-sim")
                return Peach115BrowsePage(entries: [entry], totalCount: 1, receivedCount: 1, path: "/LTX/FOLDER-\(index)", offset: 0, limit: safeLimit, reachedEnd: true)
            }
            return Peach115BrowsePage(entries: [], totalCount: 0, receivedCount: 0, offset: 0, limit: safeLimit, reachedEnd: true)
        } else {
            guard cid == "3553222009745835539" else {
                return Peach115BrowsePage(entries: [], totalCount: 0, receivedCount: 0, offset: 0, limit: safeLimit, reachedEnd: true)
            }
            let total = 3000
            let start = min(max(0, offset), total)
            let end = min(total, start + safeLimit)
            let entries = (start..<end).map { i -> Peach115Entry in
                let name = String(format: "PGS-%04d.mp4", i)
                return Peach115Entry(id: "p-\(i)", entryID: "p-\(i)", name: name, isDirectory: false, pickCode: "pc\(i)", parentID: cid, fileID: "p-\(i)", bytes: 2_000_000_000, accountID: "acc-sim")
            }
            return Peach115BrowsePage(entries: entries, totalCount: total, receivedCount: entries.count, path: "/LTX", offset: start, limit: safeLimit, reachedEnd: end >= total)
        }
    }
}

public final class Peach115AccountStore {
    public static let shared = Peach115AccountStore()
    public let accounts: [Peach115Account] = [Peach115Account(id: "acc-sim", nickname: "SIM", userID: "1")]
    private let mountsList: [String: [Peach115Mount]] = [
        "acc-sim": [Peach115Mount(accountID: "acc-sim", directoryID: "3553222009745835539", name: "LTX 无码破解")]
    ]
    public func mounts(for accountID: String) -> [Peach115Mount] { mountsList[accountID] ?? [] }
    public func cookie(for accountID: String) -> String { "sim-cookie" }
}

public final class Peach115RateGate {
    public static let shared = Peach115RateGate()
    public func configureListRate(qps: Double, qpm: Double) {}
}

public final class Peach115Client {
    public static let shared = Peach115Client()
    public func browseDirectory(cid: String, offset: Int = 0, limit: Int = 500, accountID: String = "") async throws -> Peach115BrowsePage {
        try Task.checkCancellation()
        try await Task.sleep(nanoseconds: 100_000)
        return try SimWorld.shared.page(cid: cid, offset: offset, limit: limit)
    }
}

// MARK: - 进度/批次统计

public final class SimMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var progressCount = 0
    private var maxFound = 0
    private var maxDiscovered = 0
    private var batchCount = 0
    private var batchedRecords = 0
    private var maxBatch = 0
    private var uniqueIDs = Set<String>()
    private var lastBatchRecords: [PeachMediaRecord] = []
    private var lastUpdate: PeachScanUpdate?
    private var junkResult: PeachJunkScanResult?
    private var maxProcessedValue = 0
    private var firstProcessedValue = -1

    public func progress(_ update: PeachScanUpdate) {
        lock.lock()
        progressCount += 1
        if firstProcessedValue < 0 { firstProcessedValue = update.directoriesProcessed }
        maxProcessedValue = max(maxProcessedValue, update.directoriesProcessed)
        maxFound = max(maxFound, update.found)
        maxDiscovered = max(maxDiscovered, update.directoriesDiscovered)
        lastUpdate = update
        lock.unlock()
    }

    public func recordJunk(_ result: PeachJunkScanResult) {
        lock.lock()
        junkResult = result
        lock.unlock()
    }

    public var junkSnapshot: PeachJunkScanResult? {
        lock.lock(); defer { lock.unlock() }; return junkResult
    }

    public func batch(_ records: [PeachMediaRecord]) {
        lock.lock()
        batchCount += 1
        batchedRecords += records.count
        maxBatch = max(maxBatch, records.count)
        for r in records { uniqueIDs.insert(r.id) }
        lastBatchRecords = records
        lock.unlock()
    }

    public var batchRecordsSnapshot: [PeachMediaRecord] {
        lock.lock(); defer { lock.unlock() }; return lastBatchRecords
    }

    public var maxDiscoveredValue: Int {
        lock.lock(); defer { lock.unlock() }; return maxDiscovered
    }

    public var snapshot: (progressCount: Int, maxFound: Int, batchCount: Int, batchedRecords: Int, maxBatch: Int, uniqueBatchedIDs: Int, last: PeachScanUpdate?, maxProcessed: Int, firstProcessed: Int) {
        lock.lock(); defer { lock.unlock() }
        return (progressCount, maxFound, batchCount, batchedRecords, maxBatch, uniqueIDs.count, lastUpdate, maxProcessedValue, firstProcessedValue)
    }
}
