import Foundation

/// 流水线会话恢复（对齐 5.1 PeachPipelineSessionStore）：
/// 用 systemUptime 区分本次进程与上次进程遗留；上次进程仍在 active 的扫描/刮削会话都视为可恢复，
/// 不要求 paused==true（进程被杀/闪退时没有机会写 paused）。恢复时按原动作、原队列与原模式继续。
/// 扫描/刮削的逐项断点分别落在 scan-checkpoint-115.json 与 scrape-checkpoint-115.json，本文件只记录会话摘要。
public final class PeachPipelineSessionStore {
    public static let shared = PeachPipelineSessionStore()

    public struct RecoverableSession: Codable, Sendable {
        public var scanActive: Bool
        public var scanPaused: Bool
        public var scanSource: Int
        public var scanResumed: [String]
        public var scanFound: Int
        public var scanImportAfterScan: Bool
        public var scanDirectories: Int
        public var scanTotal: Int
        public var scrapeActive: Bool
        public var scrapePaused: Bool
        public var scrapeCompleted: Int
        public var scrapeTotal: Int
        public var scrapeMode: String
        public var scrapeForceFresh: Bool
        public var scrapeRecordIDs: [String]
    }

    private struct ScanPayload: Codable {
        var active: Bool
        var paused: Bool
        var source: Int
        var resumed: [String]
        var found: Int
        var importAfterScan: Bool?
        var directoriesProcessed: Int?
        var directoriesTotal: Int?
    }

    private struct ScrapePayload: Codable {
        var active: Bool
        var paused: Bool
        var completed: Int
        var total: Int
        var mode: String?
        var forceFresh: Bool?
        var recordIDs: [String]?
    }

    private struct Payload: Codable {
        var stamp: TimeInterval
        var scan: ScanPayload?
        var scrape: ScrapePayload?
    }

    private let lock = PeachLock()
    private let launchStamp = ProcessInfo.processInfo.systemUptime
    private let storeURL = PeachPaths.supportFile("PeachPipelineSession.json")

    private init() {}

    private func loadLocked() -> Payload? {
        PeachJSON.load(Payload.self, from: storeURL)
    }

    private func persistLocked(_ payload: Payload) {
        let scanActive = payload.scan?.active == true
        let scrapeActive = payload.scrape?.active == true
        if !scanActive && !scrapeActive {
            try? FileManager.default.removeItem(at: storeURL)
            return
        }
        PeachJSON.save(payload, to: storeURL)
    }

    private func mutate(_ block: (inout Payload) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var payload = loadLocked() ?? Payload(stamp: launchStamp, scan: nil, scrape: nil)
        payload.stamp = launchStamp
        block(&payload)
        persistLocked(payload)
    }

    public func noteScanSessionActive(
        _ active: Bool,
        paused: Bool,
        source: Int,
        resumedIdentifiers: Set<String>,
        foundCount: Int,
        importAfterScan: Bool = false,
        directoriesProcessed: Int = 0,
        directoriesTotal: Int = 0
    ) {
        mutate { payload in
            payload.scan = ScanPayload(
                active: active,
                paused: paused,
                source: source,
                resumed: Array(resumedIdentifiers),
                found: foundCount,
                importAfterScan: importAfterScan,
                directoriesProcessed: max(0, directoriesProcessed),
                directoriesTotal: max(0, directoriesTotal)
            )
        }
    }

    public func noteScrapeSessionActive(
        _ active: Bool,
        paused: Bool,
        completed: Int,
        total: Int,
        mode: String = "queue",
        forceFresh: Bool = false,
        recordIDs: [String] = []
    ) {
        mutate { payload in
            payload.scrape = ScrapePayload(
                active: active,
                paused: paused,
                completed: completed,
                total: total,
                mode: mode,
                forceFresh: forceFresh,
                recordIDs: recordIDs
            )
        }
    }

    public func clearScanSession() {
        mutate { payload in payload.scan = nil }
    }

    public func clearScrapeSession() {
        mutate { payload in payload.scrape = nil }
    }

    public func hasActiveSession() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let payload = loadLocked() else { return false }
        return payload.scan?.active == true || payload.scrape?.active == true
    }

    private func recoverable(from payload: Payload) -> RecoverableSession? {
        if abs(payload.stamp - launchStamp) < 0.001 { return nil }
        let scan = payload.scan
        let scrape = payload.scrape
        // 跨进程遗留的 active 会话一律可恢复；旧版本写入的 paused 字段不再作为恢复门槛。
        let scanRecoverable = scan?.active == true
        let scrapeRecoverable = scrape?.active == true
        guard scanRecoverable || scrapeRecoverable else { return nil }
        return RecoverableSession(
            scanActive: scanRecoverable,
            scanPaused: scan?.paused ?? false,
            scanSource: scan?.source ?? -1,
            scanResumed: scan?.resumed ?? [],
            scanFound: scan?.found ?? 0,
            scanImportAfterScan: scan?.importAfterScan ?? false,
            scanDirectories: scan?.directoriesProcessed ?? 0,
            scanTotal: scan?.directoriesTotal ?? 0,
            scrapeActive: scrapeRecoverable,
            scrapePaused: scrape?.paused ?? false,
            scrapeCompleted: scrape?.completed ?? 0,
            scrapeTotal: scrape?.total ?? 0,
            scrapeMode: scrape?.mode ?? "queue",
            scrapeForceFresh: scrape?.forceFresh ?? false,
            scrapeRecordIDs: scrape?.recordIDs ?? []
        )
    }

    public func recoverableSession() -> RecoverableSession? {
        lock.lock(); defer { lock.unlock() }
        guard let payload = loadLocked() else { return nil }
        return recoverable(from: payload)
    }

    public func adoptRecoverableSession() -> RecoverableSession? {
        lock.lock(); defer { lock.unlock() }
        guard let payload = loadLocked() else { return nil }
        let session = recoverable(from: payload)
        try? FileManager.default.removeItem(at: storeURL)
        return session
    }

    public func discardRecoverableSession() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: storeURL)
    }
}