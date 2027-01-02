import Foundation

/// 刮削断点（任务级）：保存剩余待处理 ID、已完成/失败/已有产物计数与模式。
/// 只存 ID 不重复存整条记录，恢复时从媒体库按 ID 取回；文件体积随剩余队列缩小，原子写盘。
public struct PeachScrapeCheckpoint: Codable, Sendable {
    public var version: Int
    public var mode: String
    public var forceFresh: Bool
    public var total: Int
    public var completed: Int
    public var failed: Int
    public var existing: Int
    /// 剩余待处理 ID（按原始启动顺序）；已完成、已失败的条目不在其中。
    public var pendingIDs: [String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        version: Int = 2,
        mode: String,
        forceFresh: Bool,
        total: Int,
        completed: Int,
        failed: Int,
        existing: Int,
        pendingIDs: [String],
        createdAt: Date,
        updatedAt: Date
    ) {
        self.version = version
        self.mode = mode
        self.forceFresh = forceFresh
        self.total = total
        self.completed = completed
        self.failed = failed
        self.existing = existing
        self.pendingIDs = pendingIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 刮削队列游标（纯值类型，项目代码与 Linux 模拟器共用）：
/// 启动时以 `pendingIDs` 为顺序队列，每应用一条结果就记录已应用 ID；
/// 生成断点时只写入尚未应用的剩余 ID；运行中取消/进程被杀后，恢复时按剩余 ID 重建队列。
public struct PeachScrapeQueueState: Sendable {
    public let basePendingIDs: [String]
    public private(set) var appliedIDs: Set<String>
    public var total: Int
    public var completed: Int
    public var failed: Int
    public var existing: Int

    public init(
        pendingIDs: [String],
        total: Int? = nil,
        completed: Int = 0,
        failed: Int = 0,
        existing: Int = 0,
        appliedIDs: Set<String> = []
    ) {
        self.basePendingIDs = pendingIDs
        self.appliedIDs = appliedIDs
        self.total = max(total ?? pendingIDs.count, completed)
        self.completed = completed
        self.failed = failed
        self.existing = existing
    }

    public var remainingIDs: [String] {
        guard !appliedIDs.isEmpty else { return basePendingIDs }
        return basePendingIDs.filter { !appliedIDs.contains($0) }
    }

    public var remainingCount: Int { remainingIDs.count }

    @discardableResult
    public mutating func markApplied(id: String, failed: Bool = false, existing: Bool = false) -> Bool {
        guard appliedIDs.insert(id).inserted else { return false }
        completed += 1
        if failed { self.failed += 1 }
        if existing { self.existing += 1 }
        return true
    }

    public func makeCheckpoint(mode: String, forceFresh: Bool, createdAt: Date, updatedAt: Date = Date()) -> PeachScrapeCheckpoint {
        PeachScrapeCheckpoint(
            version: 2,
            mode: mode,
            forceFresh: forceFresh,
            total: max(total, completed),
            completed: completed,
            failed: failed,
            existing: existing,
            pendingIDs: remainingIDs,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

/// 刮削断点文件存取：固定位 `Application Support/MOMPeach/Database/scrape-checkpoint-115.json`。
public final class PeachScrapeCheckpointStore: @unchecked Sendable {
    public static let shared = PeachScrapeCheckpointStore()
    public static let fileName = "scrape-checkpoint-115.json"

    private let lock = NSLock()
    private let fileURL = PeachPaths.databaseFile("scrape-checkpoint-115.json")

    private init() {}

    public var path: String { fileURL.path }

    public func exists() -> Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    public func load() -> PeachScrapeCheckpoint? {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return PeachJSON.load(PeachScrapeCheckpoint.self, from: fileURL)
    }

    public func matches(_ checkpoint: PeachScrapeCheckpoint, mode: String, forceFresh: Bool) -> Bool {
        checkpoint.mode == mode && checkpoint.forceFresh == forceFresh
    }

    public func loadMatching(mode: String, forceFresh: Bool) -> PeachScrapeCheckpoint? {
        guard let checkpoint = load(), matches(checkpoint, mode: mode, forceFresh: forceFresh) else { return nil }
        return checkpoint
    }

    public func save(_ checkpoint: PeachScrapeCheckpoint) {
        lock.lock()
        defer { lock.unlock() }
        PeachJSON.save(checkpoint, to: fileURL)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}