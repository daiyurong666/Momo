import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - 持久化 Frontier / Checkpoint / 文件锁多实例队列（对齐 Scrapling Crawl frontier + pause/resume）

public enum PeachFrontierState: String, Codable, Sendable {
    case pending
    case inFlight
    case done
    case failed
}

public struct PeachFrontierItem: Codable, Equatable, Sendable {
    public let id: String
    public let url: String
    public let method: String
    public let headers: [String: String]
    public let bodyBase64: String?
    public let depth: Int
    public let priority: Int
    public let sessionID: String
    public let dedupeKey: String
    public let maxRetries: Int
    public let createdAt: TimeInterval
    public var state: PeachFrontierState
    public var retries: Int
    public var availableAt: TimeInterval
    public var updatedAt: TimeInterval
    public var leaseOwner: String?
    public var leaseUntil: TimeInterval?
    public var lastError: String?
    public var statusCode: Int?

    public var body: Data? {
        guard let bodyBase64 else { return nil }
        return Data(base64Encoded: bodyBase64)
    }
}

public struct PeachFrontierStats: Codable, Equatable, Sendable {
    public let pending: Int
    public let inFlight: Int
    public let done: Int
    public let failed: Int
    public let total: Int
}

public struct PeachFrontierCheckpoint: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let directoryPath: String
    public let stats: PeachFrontierStats
    public let pendingPreview: [String]
    public let failedPreview: [String]
}

public enum PeachFrontierError: LocalizedError, Equatable, Sendable {
    case invalidDirectory(String)
    case storeFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDirectory(let path): return "无效目录：\(path)"
        case .storeFailure(let message): return "Frontier 存储失败：\(message)"
        }
    }
}

public final class PeachCrawlFrontier: @unchecked Sendable {
    public let directoryURL: URL
    public let ownerID: String
    public let leaseDuration: TimeInterval
    private let queueURL: URL
    private let lockURL: URL
    private let checkpointURL: URL

    public init(directoryURL: URL, ownerID: String = "owner-\(UUID().uuidString)", leaseDuration: TimeInterval = 120) throws {
        self.directoryURL = directoryURL
        self.ownerID = ownerID
        self.leaseDuration = max(1, leaseDuration)
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw PeachFrontierError.invalidDirectory(directoryURL.path) }
        } else {
            do {
                try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            } catch {
                throw PeachFrontierError.invalidDirectory(directoryURL.path)
            }
        }
        self.queueURL = directoryURL.appendingPathComponent("frontier-queue.json")
        self.lockURL = directoryURL.appendingPathComponent("frontier.lock")
        self.checkpointURL = directoryURL.appendingPathComponent("frontier-checkpoint.json")
    }

    // MARK: - 跨进程文件锁

    private func withFileLock<T>(_ body: () throws -> T) rethrows -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, mode_t(0o644))
        if fd < 0 { return try body() }
        _ = flock(fd, LOCK_EX)
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }

    private func loadLocked() -> [PeachFrontierItem] {
        guard let data = try? Data(contentsOf: queueURL) else { return [] }
        return (try? JSONDecoder().decode([PeachFrontierItem].self, from: data)) ?? []
    }

    private func saveLocked(_ items: [PeachFrontierItem]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(items)
            try data.write(to: queueURL, options: .atomic)
        } catch {
            throw PeachFrontierError.storeFailure(error.localizedDescription)
        }
    }

    private static func normalizedKey(url: String, method: String) -> String {
        if let parsed = URL(string: url), let canonical = PeachLinkExtractor.canonicalize(parsed) {
            return "\(method.uppercased()) \(canonical.absoluteString)"
        }
        return "\(method.uppercased()) \(url)"
    }

    // MARK: - 入队 / 出队 / 确认

    @discardableResult
    public func enqueue(
        url: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        depth: Int = 0,
        priority: Int = 0,
        sessionID: String = "default",
        maxRetries: Int = 2,
        dedupeKey: String? = nil,
        availableAt: TimeInterval = Date().timeIntervalSince1970
    ) throws -> PeachFrontierItem? {
        let normalizedMethod = method.uppercased()
        let key = dedupeKey ?? Self.normalizedKey(url: url, method: normalizedMethod)
        return try withFileLock {
            var items = loadLocked()
            if items.contains(where: { $0.dedupeKey == key && $0.state != .failed }) { return nil }
            let now = Date().timeIntervalSince1970
            let item = PeachFrontierItem(
                id: UUID().uuidString,
                url: url,
                method: normalizedMethod,
                headers: headers,
                bodyBase64: body?.base64EncodedString(),
                depth: depth,
                priority: priority,
                sessionID: sessionID,
                dedupeKey: key,
                maxRetries: max(0, maxRetries),
                createdAt: now,
                state: .pending,
                retries: 0,
                availableAt: availableAt,
                updatedAt: now,
                leaseOwner: nil,
                leaseUntil: nil,
                lastError: nil,
                statusCode: nil
            )
            items.append(item)
            try saveLocked(items)
            return item
        }
    }

    @discardableResult
    public func enqueue(url: String, request: PeachSpiderRequest, maxRetries: Int) throws -> PeachFrontierItem? {
        try enqueue(
            url: request.urlString.isEmpty ? url : request.urlString,
            method: request.method,
            headers: request.headers,
            body: request.body,
            depth: request.depth,
            priority: request.priority,
            sessionID: request.sessionID,
            maxRetries: maxRetries
        )
    }

    private func reclaimExpiredLocked(_ items: inout [PeachFrontierItem], now: TimeInterval) -> Int {
        var reclaimed = 0
        for index in items.indices where items[index].state == .inFlight {
            if let leaseUntil = items[index].leaseUntil, leaseUntil <= now {
                items[index].state = .pending
                items[index].leaseOwner = nil
                items[index].leaseUntil = nil
                items[index].availableAt = now
                items[index].updatedAt = now
                reclaimed += 1
            }
        }
        return reclaimed
    }

    public func dequeue(now: TimeInterval = Date().timeIntervalSince1970) throws -> PeachFrontierItem? {
        try withFileLock {
            var items = loadLocked()
            _ = reclaimExpiredLocked(&items, now: now)
            guard let index = items.indices.filter({ items[$0].state == .pending && items[$0].availableAt <= now }).sorted(by: { left, right in
                if items[left].priority != items[right].priority { return items[left].priority > items[right].priority }
                if items[left].createdAt != items[right].createdAt { return items[left].createdAt < items[right].createdAt }
                return items[left].id < items[right].id
            }).first else {
                try saveLocked(items)
                return nil
            }
            items[index].state = .inFlight
            items[index].leaseOwner = ownerID
            items[index].leaseUntil = now + leaseDuration
            items[index].updatedAt = now
            let item = items[index]
            try saveLocked(items)
            return item
        }
    }

    public func peek(id: String) throws -> PeachFrontierItem? {
        withFileLock {
            loadLocked().first { $0.id == id }
        }
    }

    public func allItems() throws -> [PeachFrontierItem] {
        withFileLock { loadLocked() }
    }

    @discardableResult
    public func ack(id: String, statusCode: Int? = nil) throws -> Bool {
        try withFileLock {
            var items = loadLocked()
            guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
            let now = Date().timeIntervalSince1970
            items[index].state = .done
            items[index].statusCode = statusCode
            items[index].leaseOwner = nil
            items[index].leaseUntil = nil
            items[index].lastError = nil
            items[index].updatedAt = now
            try saveLocked(items)
            return true
        }
    }

    /// 返回更新后的条目；若重试次数耗尽则状态为 failed。
    @discardableResult
    public func nack(id: String, error: String, retryAfter: TimeInterval = 0, now: TimeInterval = Date().timeIntervalSince1970) throws -> PeachFrontierItem? {
        try withFileLock {
            var items = loadLocked()
            guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
            items[index].retries += 1
            items[index].lastError = String(error.prefix(500))
            items[index].leaseOwner = nil
            items[index].leaseUntil = nil
            items[index].updatedAt = now
            if items[index].retries > items[index].maxRetries {
                items[index].state = .failed
            } else {
                items[index].state = .pending
                items[index].availableAt = now + max(0, retryAfter)
            }
            let item = items[index]
            try saveLocked(items)
            return item
        }
    }

    @discardableResult
    public func fail(id: String, error: String, statusCode: Int? = nil) throws -> Bool {
        try withFileLock {
            var items = loadLocked()
            guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
            let now = Date().timeIntervalSince1970
            items[index].state = .failed
            items[index].statusCode = statusCode
            items[index].lastError = String(error.prefix(500))
            items[index].leaseOwner = nil
            items[index].leaseUntil = nil
            items[index].updatedAt = now
            try saveLocked(items)
            return true
        }
    }

    @discardableResult
    public func release(id: String) throws -> Bool {
        try withFileLock {
            var items = loadLocked()
            guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .inFlight else { return false }
            items[index].state = .pending
            items[index].leaseOwner = nil
            items[index].leaseUntil = nil
            items[index].availableAt = Date().timeIntervalSince1970
            try saveLocked(items)
            return true
        }
    }

    @discardableResult
    public func retryFailed() throws -> Int {
        try withFileLock {
            var items = loadLocked()
            var count = 0
            let now = Date().timeIntervalSince1970
            for index in items.indices where items[index].state == .failed {
                items[index].state = .pending
                items[index].retries = 0
                items[index].availableAt = now
                items[index].lastError = nil
                items[index].updatedAt = now
                count += 1
            }
            try saveLocked(items)
            return count
        }
    }

    public func reclaimExpiredLeases(now: TimeInterval = Date().timeIntervalSince1970) throws -> Int {
        try withFileLock {
            var items = loadLocked()
            let count = reclaimExpiredLocked(&items, now: now)
            if count > 0 { try saveLocked(items) }
            return count
        }
    }

    public func stats() throws -> PeachFrontierStats {
        withFileLock {
            let items = loadLocked()
            return Self.stats(for: items)
        }
    }

    private static func stats(for items: [PeachFrontierItem]) -> PeachFrontierStats {
        PeachFrontierStats(
            pending: items.filter { $0.state == .pending }.count,
            inFlight: items.filter { $0.state == .inFlight }.count,
            done: items.filter { $0.state == .done }.count,
            failed: items.filter { $0.state == .failed }.count,
            total: items.count
        )
    }

    public func checkpoint() throws -> PeachFrontierCheckpoint {
        withFileLock {
            let items = loadLocked()
            let currentStats = Self.stats(for: items)
            let checkpoint = PeachFrontierCheckpoint(
                generatedAt: Date(),
                directoryPath: directoryURL.path,
                stats: currentStats,
                pendingPreview: items.filter { $0.state == .pending }.prefix(20).map(\.url),
                failedPreview: items.filter { $0.state == .failed }.prefix(20).map(\.url)
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(checkpoint) {
                try? data.write(to: checkpointURL, options: .atomic)
            }
            return checkpoint
        }
    }

    public func clear() throws {
        try withFileLock {
            try saveLocked([])
            try? FileManager.default.removeItem(at: checkpointURL)
        }
    }
}