import Foundation

// MARK: - 映射单模型（/MOM_STRM/<番号>.strm）

/// STRM 仅索引映射单：只描述番号、原视频 115 目录和产物状态，不写播放 URL、不写原视频 pickcode。
public struct PeachSTRMMapping: Equatable, Hashable, Sendable {
    public var code: String
    public var originalDirectoryID: String
    public var nfo: Bool
    public var poster: Bool
    public var stills: Int
    public var complete: Bool
    public var accountUID: String

    public init(code: String, originalDirectoryID: String, nfo: Bool = false, poster: Bool = false, stills: Int = 0, complete: Bool = false, accountUID: String = "") {
        self.code = code
        self.originalDirectoryID = originalDirectoryID
        self.nfo = nfo
        self.poster = poster
        self.stills = max(0, stills)
        self.complete = complete
        self.accountUID = accountUID
    }

    /// 只有 `complete=1` 且产物字段满足当前刮削配置时才视为已入库；NFO 恒为必需。
    public func satisfies(_ config: PeachArtifactConfig) -> Bool {
        guard complete, nfo else { return false }
        if config.scrapePoster && !poster { return false }
        if config.scrapeStill && stills <= 0 { return false }
        return true
    }

    public var text: String {
        var lines = [
            "code=\(code)",
            "original_dir=\(originalDirectoryID)",
            "nfo=\(nfo ? 1 : 0)",
            "poster=\(poster ? 1 : 0)",
            "stills=\(max(0, stills))",
            "complete=\(complete ? 1 : 0)",
        ]
        if !accountUID.isEmpty { lines.append("account_uid=\(accountUID)") }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func boolValue(_ raw: String) -> Bool {
        ["1", "true", "yes", "y", "on"].contains(raw.lowercased())
    }

    /// 解析 .strm 文本，容忍 UTF-8 BOM、CRLF、空行与未知字段；缺关键字段或目录 ID 非数字时返回 nil。
    public static func parse(_ raw: String) -> PeachSTRMMapping? {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var values: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { values[key] = value }
        }
        guard let rawCode = values["code"], !rawCode.isEmpty,
              let originalDir = values["original_dir"], !originalDir.isEmpty,
              originalDir.allSatisfy({ $0.isNumber }) else { return nil }
        let code = safeCode(rawCode)
        guard !code.isEmpty else { return nil }
        let stills = max(0, Int(values["stills"] ?? "") ?? 0)
        return PeachSTRMMapping(
            code: code,
            originalDirectoryID: originalDir,
            nfo: boolValue(values["nfo"] ?? ""),
            poster: boolValue(values["poster"] ?? ""),
            stills: stills,
            complete: boolValue(values["complete"] ?? ""),
            accountUID: values["account_uid"] ?? ""
        )
    }

    /// 与产物目录同一套安全番号规则：仅保留字母数字、连字符、下划线。
    public static func safeCode(_ input: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        var safe = input.uppercased().components(separatedBy: allowed.inverted).joined(separator: "-")
        while safe.contains("--") { safe = safe.replacingOccurrences(of: "--", with: "-") }
        return safe.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
    }
}

/// 同步结果回写：上传完成后记录最终 115 目录与产物状态，保留媒体库原条目 ID，避免重复扫描生成重复条目。
public struct PeachSTRMWriteback: Codable, Identifiable, Hashable, Sendable {
    public var id: String { recordID }
    public var recordID: String
    public var accountID: String
    public var code: String
    public var targetFolderID: String
    public var artifactFileNames: [String]
    public var updatedAt: Date

    public init(recordID: String, accountID: String, code: String, targetFolderID: String, artifactFileNames: [String], updatedAt: Date = Date()) {
        self.recordID = recordID
        self.accountID = accountID
        self.code = code
        self.targetFolderID = targetFolderID
        self.artifactFileNames = artifactFileNames
        self.updatedAt = updatedAt
    }

    public var artifactKinds: [PeachArtifactKind] {
        artifactFileNames.compactMap { PeachMediaScanner.classification(for: $0, code: code, videoFileName: "") }
    }
}

/// 本地 STRM 索引账本条目（`strm-index.json`）：记录每个 `/MOM_STRM/<番号>.strm` 的内容摘要和远端上传摘要。
public struct PeachSTRMIndexEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: String { "\(accountID)|\(code)" }
    public var recordID: String
    public var accountID: String
    public var accountUID: String
    public var code: String
    public var fileName: String
    public var originalDirectoryID: String
    public var nfo: Bool
    public var poster: Bool
    public var stills: Int
    public var complete: Bool
    public var writebackReady: Bool
    public var contentDigest: String
    public var uploadedDigest: String
    public var uploadedAt: Date?
    public var updatedAt: Date
    public var sourceState: String

    public init(
        recordID: String,
        accountID: String,
        accountUID: String,
        code: String,
        fileName: String,
        originalDirectoryID: String,
        nfo: Bool,
        poster: Bool,
        stills: Int,
        complete: Bool,
        writebackReady: Bool,
        contentDigest: String,
        uploadedDigest: String = "",
        uploadedAt: Date? = nil,
        updatedAt: Date = Date(),
        sourceState: String = "pending"
    ) {
        self.recordID = recordID
        self.accountID = accountID
        self.accountUID = accountUID
        self.code = code
        self.fileName = fileName
        self.originalDirectoryID = originalDirectoryID
        self.nfo = nfo
        self.poster = poster
        self.stills = max(0, stills)
        self.complete = complete
        self.writebackReady = writebackReady
        self.contentDigest = contentDigest
        self.uploadedDigest = uploadedDigest
        self.uploadedAt = uploadedAt
        self.updatedAt = updatedAt
        self.sourceState = sourceState
    }

    public var mapping: PeachSTRMMapping {
        PeachSTRMMapping(code: code, originalDirectoryID: originalDirectoryID, nfo: nfo, poster: poster, stills: stills, complete: complete, accountUID: accountUID)
    }

    public var isPendingUpload: Bool {
        uploadedDigest.isEmpty || uploadedDigest.lowercased() != contentDigest.lowercased()
    }
}

public struct PeachSTRMIndexState: Equatable, Sendable {
    public var running = false
    public var operation = ""
    public var message = "尚未生成 STRM 索引"
    public var writtenBack = 0
    public var generated = 0
    public var pendingUpload = 0
    public var failed = 0
    public var completed = 0
    public var total = 0
    public var remoteDirectoryID = ""
    public var lastUpdated: Date?

    public init() {}
}

// MARK: - 生成器 / 上传计划 / 上传闸门（纯逻辑，可被 Linux 仿真直接编译）

public enum PeachSTRMIndexGenerator {
    public static let readBatchSize = 40
    public static let readConcurrency = 4
    public static let uploadConcurrency = Peach115UploadPolicy.defaultChannels
    /// 上传初始化最小间隔：每条车道 1.5 秒（最多 2 条车道，合计约 1.3 次/秒）；票据可复用时整批只初始化一次。
    public static let uploadInitGap: TimeInterval = Peach115UploadPolicy.initLaneGap
    /// OSS 直传提交每条车道最小间隔 0.05 秒（多车道并行，最多约 80 个/秒）。
    public static let uploadCommitGap: TimeInterval = 0.05
    /// 115 返回 405/429 时暂停 120 秒，保留剩余文件为待上传，绝不原地重试风暴。
    public static let rateLimitPause: TimeInterval = 120.0

    private static func kindsFromNames(_ names: [String], code: String, videoFileName: String) -> [PeachArtifactKind] {
        names.compactMap { PeachMediaScanner.classification(for: $0, code: code, videoFileName: videoFileName) }
    }

    private static func artifactFlags(from kinds: [PeachArtifactKind]) -> (nfo: Bool, poster: Bool, stills: Int) {
        (kinds.contains(.nfo), kinds.contains(.poster), kinds.filter { $0 == .still }.count)
    }

    public static func buildEntries(
        items: [PeachLibraryItem],
        uploadTasks: [PeachUploadTask],
        writebacks: [String: PeachSTRMWriteback],
        localKindsByCode: [String: [PeachArtifactKind]],
        config: PeachPipelineConfig,
        accountUIDByID: [String: String],
        existing: [PeachSTRMIndexEntry] = [],
        now: Date = Date()
    ) -> [PeachSTRMIndexEntry] {
        var latestTaskByRecord: [String: PeachUploadTask] = [:]
        for task in uploadTasks {
            if let current = latestTaskByRecord[task.recordID], current.updatedAt > task.updatedAt { continue }
            latestTaskByRecord[task.recordID] = task
        }
        let existingByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        var candidates: [(entry: PeachSTRMIndexEntry, completeOrder: Int, writebackOrder: Int, normalOrder: Int)] = []

        for item in items {
            let record = item.record
            // 只从真实 115 条目生成；允许仅索引条目在补刮回写/重建映射时更新自己的 .strm。
            guard record.source == .cloud115, !record.directoryIdentifier.isEmpty || !record.strmOriginalDirectoryID.isEmpty else { continue }
            let task = latestTaskByRecord[record.id]
            let filenameCode = PeachFilenameCodeRules.code(fromFileName: record.name)
            let rawCode = (task?.code.isEmpty == false ? task!.code : (filenameCode.isEmpty ? item.metadata.normalizedNumber : filenameCode))
            let code = PeachSTRMMapping.safeCode(rawCode)
            guard !code.isEmpty else { continue }
            let accountID = record.accountID.isEmpty ? (task?.accountID ?? "") : record.accountID
            let originalDir: String
            let nfo: Bool
            let poster: Bool
            let stills: Int
            let complete: Bool
            let writebackReady: Bool
            let sourceState: String

            if let wb = writebacks[record.id], !wb.targetFolderID.isEmpty {
                originalDir = wb.targetFolderID
                let flags = artifactFlags(from: wb.artifactKinds)
                nfo = flags.nfo
                poster = flags.poster
                stills = flags.stills
                complete = nfo && (!config.artifactConfig.scrapePoster || poster) && (!config.artifactConfig.scrapeStill || stills > 0)
                writebackReady = true
                sourceState = "synced"
            } else if let task, task.state == .completed, !task.targetFolderID.isEmpty {
                originalDir = task.targetFolderID
                let taskKinds = kindsFromNames(task.files.map { URL(fileURLWithPath: $0).lastPathComponent }, code: code, videoFileName: record.name)
                let kinds = taskKinds.isEmpty ? (localKindsByCode[code] ?? []) : taskKinds
                let flags = artifactFlags(from: kinds)
                nfo = flags.nfo
                poster = flags.poster
                stills = flags.stills
                complete = nfo && (!config.artifactConfig.scrapePoster || poster) && (!config.artifactConfig.scrapeStill || stills > 0)
                writebackReady = true
                sourceState = "synced"
            } else {
                originalDir = record.isSTRMIndexOnly && !record.strmOriginalDirectoryID.isEmpty ? record.strmOriginalDirectoryID : record.directoryIdentifier
                let taskKinds = task?.files.map { URL(fileURLWithPath: $0).lastPathComponent }.compactMap { PeachMediaScanner.classification(for: $0, code: code, videoFileName: record.name) } ?? []
                let localKinds = localKindsByCode[code] ?? []
                var flags = artifactFlags(from: taskKinds.isEmpty ? localKinds : taskKinds)
                let hasUnfinishedUpload = task.map { [.pending, .staging, .ready, .uploading, .failed, .blocked].contains($0.state) } ?? false
                if flags.nfo == false && flags.poster == false && flags.stills == 0, record.scanArtifactsComplete {
                    flags = (true, config.artifactConfig.scrapePoster, config.artifactConfig.scrapeStill ? 1 : 0)
                }
                nfo = flags.nfo
                poster = flags.poster
                stills = flags.stills
                let remoteKnown = record.scanArtifactsComplete && !hasUnfinishedUpload
                complete = remoteKnown && nfo && (!config.artifactConfig.scrapePoster || poster) && (!config.artifactConfig.scrapeStill || stills > 0)
                writebackReady = record.scanArtifactsComplete
                sourceState = remoteKnown ? "remote" : "pending"
            }

            if !complete && !config.strmIncludeIncomplete { continue }
            let mapping = PeachSTRMMapping(code: code, originalDirectoryID: originalDir, nfo: nfo, poster: poster, stills: stills, complete: complete, accountUID: accountUIDByID[accountID] ?? "")
            let digest = PeachHash.sha1Hex(data: Data(mapping.text.utf8))
            let id = "\(accountID)|\(code)"
            let previous = existingByID[id]
            let sameContent = previous?.contentDigest.lowercased() == digest.lowercased()
            let entry = PeachSTRMIndexEntry(
                recordID: record.id,
                accountID: accountID,
                accountUID: mapping.accountUID,
                code: code,
                fileName: "\(code).strm",
                originalDirectoryID: originalDir,
                nfo: nfo,
                poster: poster,
                stills: stills,
                complete: complete,
                writebackReady: writebackReady,
                contentDigest: digest,
                uploadedDigest: sameContent ? (previous?.uploadedDigest ?? "") : "",
                uploadedAt: sameContent ? previous?.uploadedAt : nil,
                updatedAt: now,
                sourceState: sourceState
            )
            candidates.append((entry, complete ? 1 : 0, writebackReady ? 1 : 0, record.isSTRMIndexOnly ? 0 : 1))
        }
        // 同名番号只保留一个：优先已同步完成、已回写、真实 115 视频条目。
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.completeOrder != rhs.completeOrder { return lhs.completeOrder > rhs.completeOrder }
            if lhs.writebackOrder != rhs.writebackOrder { return lhs.writebackOrder > rhs.writebackOrder }
            if lhs.normalOrder != rhs.normalOrder { return lhs.normalOrder > rhs.normalOrder }
            return lhs.entry.code < rhs.entry.code
        }
        var seenCodes = Set<String>()
        var output: [PeachSTRMIndexEntry] = []
        for candidate in sorted where seenCodes.insert(candidate.entry.code.lowercased()).inserted {
            output.append(candidate.entry)
        }
        return output
    }

    /// 把映射单写入本机暂存目录（仅 .strm）；清理已不在清单中的旧 .strm。
    @discardableResult
    public static func stage(entries: [PeachSTRMIndexEntry], in directory: URL) throws -> [PeachSTRMIndexEntry] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let wanted = Set(entries.map(\.fileName).map { $0.lowercased() })
        if let oldNames = try? fm.contentsOfDirectory(atPath: directory.path) {
            for name in oldNames where name.lowercased().hasSuffix(".strm") && !wanted.contains(name.lowercased()) {
                try? fm.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        var staged: [PeachSTRMIndexEntry] = []
        staged.reserveCapacity(entries.count)
        for var entry in entries {
            let data = Data(entry.mapping.text.utf8)
            let url = directory.appendingPathComponent(entry.fileName)
            try data.write(to: url, options: .atomic)
            entry.contentDigest = PeachHash.sha1Hex(data: data)
            staged.append(entry)
        }
        return staged
    }
}

public struct PeachSTRMUploadPlan: Sendable {
    public var uploads: [PeachSTRMIndexEntry]
    public var unchanged: [PeachSTRMIndexEntry]
    public var deleteIDs: [String]
    public var replacedNames: [String]
}

public enum PeachSTRMIndexPlanner {
    /// 对比 115 `/MOM_STRM` 现有文件：SHA1 相同跳过；同名内容变化先删除旧文件再上传；新文件直接上传。
    public static func planUpload(entries: [PeachSTRMIndexEntry], remoteFiles: [Peach115Entry]) -> PeachSTRMUploadPlan {
        var byName: [String: [Peach115Entry]] = [:]
        for file in remoteFiles where !file.isDirectory {
            byName[file.name.lowercased(), default: []].append(file)
        }
        var uploads: [PeachSTRMIndexEntry] = []
        var unchanged: [PeachSTRMIndexEntry] = []
        var deleteIDs: [String] = []
        var replacedNames: [String] = []
        for entry in entries {
            let matches = byName[entry.fileName.lowercased()] ?? []
            if matches.contains(where: { !$0.sha1.isEmpty && $0.sha1.lowercased() == entry.contentDigest.lowercased() }) {
                unchanged.append(entry)
                continue
            }
            uploads.append(entry)
            if !matches.isEmpty {
                replacedNames.append(entry.fileName)
                for old in matches {
                    let id = old.fileID.isEmpty ? old.entryID : old.fileID
                    if !id.isEmpty { deleteIDs.append(id) }
                }
            }
        }
        return PeachSTRMUploadPlan(uploads: uploads, unchanged: unchanged, deleteIDs: deleteIDs, replacedNames: replacedNames)
    }
}

/// 上传请求节流器：init 与 OSS commit 都按多车道排队，405/429 后进入有界冷却（默认 120s）。
/// 多车道独立间隔，既保留限流保护，又能让 115 的并发通道同时提交多个 STRM 小文件。
public actor PeachSTRMUploadPacer {
    public let initGap: TimeInterval
    public let commitGap: TimeInterval
    public let pauseSeconds: TimeInterval
    private let initLanes: Int
    private let commitLanes: Int
    private var nextInitSlots: [TimeInterval]
    private var nextCommitSlots: [TimeInterval]
    private var cooldownUntil: TimeInterval = 0

    public init(initGap: TimeInterval = PeachSTRMIndexGenerator.uploadInitGap,
                commitGap: TimeInterval = PeachSTRMIndexGenerator.uploadCommitGap,
                pauseSeconds: TimeInterval = PeachSTRMIndexGenerator.rateLimitPause,
                initLanes: Int = Peach115UploadPolicy.maximumInitLanes,
                commitLanes: Int = PeachSTRMIndexGenerator.uploadConcurrency) {
        self.initGap = max(0, initGap)
        self.commitGap = max(0, commitGap)
        self.pauseSeconds = max(0, pauseSeconds)
        let initCount = max(1, initLanes)
        let commitCount = max(1, commitLanes)
        self.initLanes = initCount
        self.commitLanes = commitCount
        self.nextInitSlots = Array(repeating: 0, count: initCount)
        self.nextCommitSlots = Array(repeating: 0, count: commitCount)
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func waitForInitSlot() async {
        await waitForSlot(initSlots: true, gap: initGap)
    }

    public func waitForCommitSlot() async {
        await waitForSlot(initSlots: false, gap: commitGap)
    }

    private func waitForSlot(initSlots: Bool, gap: TimeInterval) async {
        while true {
            if Task.isCancelled { return }
            let wait = reserve(initSlots: initSlots, gap: gap)
            if wait <= 0.001 { return }
            let slice = min(max(wait, 0.05), 0.25)
            try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
        }
    }

    private func reserve(initSlots: Bool, gap: TimeInterval) -> TimeInterval {
        let current = now()
        var lane = 0
        var earliest = TimeInterval.greatestFiniteMagnitude
        let count = initSlots ? initLanes : commitLanes
        for index in 0..<count {
            let value = initSlots ? nextInitSlots[index] : nextCommitSlots[index]
            let candidate = max(value, cooldownUntil)
            if candidate < earliest {
                earliest = candidate
                lane = index
                if candidate <= current + 0.001 { break }
            }
        }
        let target = max(current, max(earliest, cooldownUntil))
        let wait = target - current
        if wait <= 0.001 {
            if initSlots { nextInitSlots[lane] = current + gap }
            else { nextCommitSlots[lane] = current + gap }
            return 0
        }
        return wait
    }

    public func enterCooldown(retryAfter: TimeInterval = 0) {
        let current = now()
        let until = current + max(pauseSeconds, retryAfter)
        cooldownUntil = max(cooldownUntil, until)
        nextInitSlots = nextInitSlots.map { max($0, cooldownUntil) }
        nextCommitSlots = nextCommitSlots.map { max($0, cooldownUntil) }
    }

    public var cooldownRemaining: TimeInterval {
        max(0, cooldownUntil - now())
    }
}

// MARK: - 115 传输协议与真实客户端适配（便于本机用同一套代码跑 3000 条仿真）

public protocol PeachSTRMIndexTransportClient: Sendable {
    func browseDirectory(cid: String, offset: Int, limit: Int, accountID: String) async throws -> Peach115BrowsePage
    func createDirectory(name: String, parentID: String, accountID: String) async throws -> String
    func deleteItems(itemIDs: [String], accountID: String) async throws
    func prepareUpload(fileName: String, fileSize: UInt64, directoryID: String, accountID: String) async throws -> Peach115UploadTicket
    func commitUpload(ticket: Peach115UploadTicket, fileData: Data, fileName: String, reuse: Bool) async throws
    func resolvePlaybackSources(pickCodes: [String], fileIDs: [String], accountID: String) async throws -> [String: [Peach115PlaybackSource]]
    func resolvePlaybackSources(pickCode: String, accountID: String) async throws -> [Peach115PlaybackSource]
    func downloadData(urlString: String, headers: [String: String], timeout: TimeInterval, maxBytes: Int) async throws -> Data
}

public struct PeachSTRMRealClientAdapter: PeachSTRMIndexTransportClient {
    public init() {}

    public func browseDirectory(cid: String, offset: Int, limit: Int, accountID: String) async throws -> Peach115BrowsePage {
        try await Peach115Client.shared.browseDirectory(cid: cid, offset: offset, limit: limit, accountID: accountID)
    }

    public func createDirectory(name: String, parentID: String, accountID: String) async throws -> String {
        try await Peach115Client.shared.createDirectory(name: name, parentID: parentID, accountID: accountID)
    }

    public func deleteItems(itemIDs: [String], accountID: String) async throws {
        try await Peach115Client.shared.deleteItems(itemIDs: itemIDs, accountID: accountID)
    }

    public func prepareUpload(fileName: String, fileSize: UInt64, directoryID: String, accountID: String) async throws -> Peach115UploadTicket {
        try await Peach115Client.shared.prepareUpload(fileName: fileName, fileSize: fileSize, directoryID: directoryID, accountID: accountID)
    }

    public func commitUpload(ticket: Peach115UploadTicket, fileData: Data, fileName: String, reuse: Bool) async throws {
        try await Peach115Client.shared.commitUpload(ticket: ticket, fileData: fileData, fileName: fileName, reuse: reuse)
    }

    public func resolvePlaybackSources(pickCodes: [String], fileIDs: [String], accountID: String) async throws -> [String: [Peach115PlaybackSource]] {
        try await Peach115Client.shared.resolvePlaybackSources(pickCodes: pickCodes, fileIDs: fileIDs, accountID: accountID, fallbackCookie: "")
    }

    public func resolvePlaybackSources(pickCode: String, accountID: String) async throws -> [Peach115PlaybackSource] {
        try await Peach115Client.shared.resolvePlaybackSources(pickCode: pickCode, accountID: accountID, fallbackCookie: "")
    }

    public func downloadData(urlString: String, headers: [String: String], timeout: TimeInterval, maxBytes: Int) async throws -> Data {
        try await Peach115Client.shared.downloadData(urlString: urlString, headers: headers, timeout: timeout, maxBytes: maxBytes)
    }
}

public enum PeachSTRMIndexError {
    public static func isRateLimit(_ error: Error) -> Bool {
        if let peach = error as? PeachError, case .network(let status, _) = peach, status == 405 || status == 429 { return true }
        let text = error.localizedDescription
        return text.contains("405") || text.contains("429")
    }

    public static func isAuth(_ error: Error) -> Bool {
        if let peach = error as? PeachError, case .auth = peach { return true }
        return false
    }
}

// MARK: - `.strm` 内容读取（真实扫描器使用）

public enum PeachSTRMIndexReader {
    /// 分块批量取链 + 4 路并发下载文本，内存中只保留当前 40 个 .strm 的临时内容。
    /// 批量取链失败时只对缺失项回退单文件取链；405/429 直接抛出，由扫描器保存断点并进入冷却。
    public static func fetchMappings(
        entries: [Peach115Entry],
        accountID: String,
        expectedAccountUID: String,
        config: PeachArtifactConfig,
        client: PeachSTRMIndexTransportClient = PeachSTRMRealClientAdapter(),
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [String: PeachSTRMMapping] {
        guard !entries.isEmpty else { return [:] }
        // 极少数目录条目只返回 fid / 无 pc：先按父目录分页找回真实 pickcode；找不到就跳过，绝不拿 fid 冒充 pickcode
        // 塞进批量 downurl（一个坏 pickcode 会让整批 40 条取链失败，再触发逐条回退把 0.7/s 的限速槽打满）。
        var resolvedEntries = entries
        for index in resolvedEntries.indices where resolvedEntries[index].pickCode.isEmpty {
            try Task.checkCancellation()
            resolvedEntries[index].pickCode = await recoverPickCode(
                for: resolvedEntries[index],
                accountID: accountID,
                client: client
            )
        }
        var result: [String: PeachSTRMMapping] = [:]
        var processed = 0
        var start = 0
        while start < resolvedEntries.count {
            try Task.checkCancellation()
            let end = min(resolvedEntries.count, start + PeachSTRMIndexGenerator.readBatchSize)
            let chunk = Array(resolvedEntries[start..<end])
            start = end
            let usable = chunk.filter { !$0.pickCode.isEmpty }
            var sourceMap: [String: [Peach115PlaybackSource]] = [:]
            if !usable.isEmpty {
                let pickCodes = usable.map { $0.pickCode }
                let fileIDs = usable.map { $0.fileID.isEmpty ? $0.pickCode : $0.fileID }
                do {
                    sourceMap = try await client.resolvePlaybackSources(pickCodes: pickCodes, fileIDs: fileIDs, accountID: accountID)
                } catch {
                    if PeachSTRMIndexError.isRateLimit(error) || PeachSTRMIndexError.isAuth(error) || Task.isCancelled { throw error }
                    PeachLog("STRM 批量取链失败，回退单项取链 chunk=\(usable.count) err=\(error.localizedDescription)")
                }
            }
            let downloaded = await withTaskGroup(of: (String, Data?).self, returning: [String: Data].self) { group in
                var next = 0
                var active = 0
                func enqueue(_ entry: Peach115Entry) {
                    group.addTask {
                        guard !entry.pickCode.isEmpty else { return (entry.id, nil) }
                        do { try Task.checkCancellation() } catch { return (entry.id, nil) }
                        let pick = entry.pickCode
                        let key = entry.fileID.isEmpty ? pick : entry.fileID
                        if let source = sourceMap[key]?.first ?? sourceMap[pick]?.first,
                           let data = try? await client.downloadData(urlString: source.urlString, headers: source.headers, timeout: 30, maxBytes: 64 * 1024),
                           !data.isEmpty {
                            return (entry.id, data)
                        }
                        if Task.isCancelled { return (entry.id, nil) }
                        if let sources = try? await client.resolvePlaybackSources(pickCode: pick, accountID: accountID),
                           let source = sources.first,
                           let data = try? await client.downloadData(urlString: source.urlString, headers: source.headers, timeout: 30, maxBytes: 64 * 1024),
                           !data.isEmpty {
                            return (entry.id, data)
                        }
                        return (entry.id, nil)
                    }
                }
                while next < chunk.count && active < PeachSTRMIndexGenerator.readConcurrency {
                    let entry = chunk[next]; next += 1; active += 1; enqueue(entry)
                }
                var output: [String: Data] = [:]
                while active > 0, let sourceNext = await group.next() {
                    active -= 1
                    let (id, data) = sourceNext
                    if let data { output[id] = data }
                    if next < chunk.count, !Task.isCancelled {
                        let entry = chunk[next]; next += 1; active += 1; enqueue(entry)
                    }
                }
                return output
            }
            if Task.isCancelled { throw PeachError.cancelled }
            for entry in chunk {
                guard let data = downloaded[entry.id], let text = String(data: data, encoding: .utf8),
                      let mapping = PeachSTRMMapping.parse(text) else { continue }
                let fileCode = PeachFilenameCodeRules.code(fromFileName: entry.name)
                guard !fileCode.isEmpty, mapping.code == PeachSTRMMapping.safeCode(fileCode) else { continue }
                if !expectedAccountUID.isEmpty, !mapping.accountUID.isEmpty, mapping.accountUID != expectedAccountUID { continue }
                result[entry.id] = mapping
            }
            processed += chunk.count
            progress?(processed, resolvedEntries.count)
        }
        _ = config
        return result
    }

    /// 目录条目缺少 pc 时的兜底：按父目录分页查找同 fid / 同名的真实 pickcode，最多 40 页；失败或找不到返回空。
    private static func recoverPickCode(
        for entry: Peach115Entry,
        accountID: String,
        client: PeachSTRMIndexTransportClient
    ) async -> String {
        let parentID = entry.parentID
        guard !parentID.isEmpty else { return "" }
        var offset = 0
        for _ in 0..<40 {
            if Task.isCancelled { return "" }
            guard let page = try? await client.browseDirectory(cid: parentID, offset: offset, limit: 1000, accountID: accountID) else { return "" }
            if let hit = page.entries.first(where: { candidate in
                !candidate.isDirectory && (
                    (!entry.fileID.isEmpty && candidate.fileID == entry.fileID) ||
                    (!entry.entryID.isEmpty && candidate.entryID == entry.entryID) ||
                    candidate.name == entry.name
                )
            }), !hit.pickCode.isEmpty {
                return hit.pickCode
            }
            let received = max(0, page.receivedCount)
            offset += received
            if received <= 0 || page.reachedEnd || offset >= page.totalCount { break }
        }
        PeachLog("STRM 映射单缺少 pickcode 且父目录兜底未命中 file=\(entry.name) cid=\(parentID.prefix(12))")
        return ""
    }
}

// MARK: - 平铺上传传输（真实上传与 Linux 仿真共用）

public struct PeachSTRMUploadOutcome: Sendable {
    public var uploaded: [String] = []
    public var skipped: [String] = []
    public var failed: [String: String] = [:]
    public var deletedCount = 0
    public var rateLimited = false
    public var message = ""
}

public enum PeachSTRMIndexTransport {
    public static func listAllEntries(client: PeachSTRMIndexTransportClient, directoryID: String, accountID: String, filesOnly: Bool = false) async throws -> [Peach115Entry] {
        var all: [Peach115Entry] = []
        var offset = 0
        var total = Int.max
        let limit = 1000
        for pageIndex in 0..<40 {
            try Task.checkCancellation()
            let page = try await client.browseDirectory(cid: directoryID, offset: offset, limit: limit, accountID: accountID)
            if page.totalCount > 0 { total = page.totalCount }
            if filesOnly {
                all.append(contentsOf: page.entries.filter { !$0.isDirectory })
            } else {
                all.append(contentsOf: page.entries)
            }
            let received = max(0, page.receivedCount)
            if received <= 0 { break }
            offset += received
            if page.reachedEnd || offset >= total { break }
            if pageIndex == 39 { PeachLog("STRM 远端目录列举达到 40 页上限 cid=\(directoryID) offset=\(offset) total=\(total)") }
        }
        return all
    }

    public static func ensureRemoteDirectory(client: PeachSTRMIndexTransportClient, accountID: String, cachedID: String) async throws -> String {
        if !cachedID.isEmpty { return cachedID }
        let rootEntries = try await listAllEntries(client: client, directoryID: "0", accountID: accountID)
        if let existing = rootEntries.first(where: { $0.isDirectory && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "MOM_STRM" }) {
            let id = existing.entryID.isEmpty ? existing.fileID : existing.entryID
            if !id.isEmpty { return id }
        }
        return try await client.createDirectory(name: "MOM_STRM", parentID: "0", accountID: accountID)
    }

    private actor TicketProvider {
        let client: PeachSTRMIndexTransportClient
        let accountID: String
        let directoryID: String
        let pacer: PeachSTRMUploadPacer
        var cached: Peach115UploadTicket?

        init(client: PeachSTRMIndexTransportClient, accountID: String, directoryID: String, pacer: PeachSTRMUploadPacer) {
            self.client = client
            self.accountID = accountID
            self.directoryID = directoryID
            self.pacer = pacer
        }

        func ticket(fileName: String, size: UInt64) async throws -> (Peach115UploadTicket, Bool) {
            if let cached, cached.isValidAt, cached.reusable { return (cached, true) }
            await pacer.waitForInitSlot()
            if let cached, cached.isValidAt, cached.reusable { return (cached, true) }
            let ticket = try await client.prepareUpload(fileName: fileName, fileSize: size, directoryID: directoryID, accountID: accountID)
            if ticket.reusable { cached = ticket }
            return (ticket, false)
        }

        func invalidate() { cached = nil }
        func storeIfReusable(_ ticket: Peach115UploadTicket) { if ticket.reusable { cached = ticket } }
    }

    private static func uploadOne(
        entry: PeachSTRMIndexEntry,
        data: Data,
        client: PeachSTRMIndexTransportClient,
        provider: TicketProvider,
        pacer: PeachSTRMUploadPacer,
        accountID: String
    ) async throws {
        try Task.checkCancellation()
        guard !data.isEmpty else { throw PeachError.message("STRM 文件为空：\(entry.fileName)") }
        let (ticket, reuse) = try await provider.ticket(fileName: entry.fileName, size: UInt64(data.count))
        do {
            await pacer.waitForCommitSlot()
            try await client.commitUpload(ticket: ticket, fileData: data, fileName: entry.fileName, reuse: reuse)
        } catch let failure as Peach115UploadFailure {
            if case .refreshTicket = failure {
                await provider.invalidate()
                let (refreshed, _) = try await provider.ticket(fileName: entry.fileName, size: UInt64(data.count))
                await pacer.waitForCommitSlot()
                try await client.commitUpload(ticket: refreshed, fileData: data, fileName: entry.fileName, reuse: false)
                await provider.storeIfReusable(refreshed)
            } else {
                throw failure
            }
        }
    }

    /// 平铺上传：不建番号子目录、不移动原视频；same-name+same-SHA1 跳过，变化项先删旧再传。
    public static func upload(
        entries: [PeachSTRMIndexEntry],
        stagingDirectory: URL,
        accountID: String,
        directoryID: String,
        remoteFiles: [Peach115Entry],
        client: PeachSTRMIndexTransportClient,
        pacer: PeachSTRMUploadPacer = PeachSTRMUploadPacer(),
        maxConcurrency: Int = PeachSTRMIndexGenerator.uploadConcurrency,
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> PeachSTRMUploadOutcome {
        var outcome = PeachSTRMUploadOutcome()
        let channels = max(1, min(Peach115UploadPolicy.maximumChannels, maxConcurrency))
        let plan = PeachSTRMIndexPlanner.planUpload(entries: entries, remoteFiles: remoteFiles)
        outcome.skipped = plan.unchanged.map(\.fileName)
        let pending = plan.uploads
        let total = max(1, entries.count)
        var done = outcome.skipped.count
        progress?(done, entries.count, "检查远端同名文件")

        if !plan.deleteIDs.isEmpty {
            let invalid = plan.deleteIDs.filter { id in !id.allSatisfy({ $0.isNumber }) }
            if !invalid.isEmpty {
                for entry in pending where plan.replacedNames.contains(entry.fileName) {
                    outcome.failed[entry.fileName] = "远端同名旧文件 ID 非数字，无法安全替换"
                }
                outcome.message = "远端同名旧文件 ID 异常，已中止上传以保留现场"
                return outcome
            }
            do {
                try await client.deleteItems(itemIDs: plan.deleteIDs, accountID: accountID)
                outcome.deletedCount = plan.deleteIDs.count
            } catch {
                if PeachSTRMIndexError.isRateLimit(error) {
                    await pacer.enterCooldown()
                    outcome.rateLimited = true
                    outcome.message = "115 删除旧映射单触发 405/429，已暂停"
                } else {
                    for entry in pending where plan.replacedNames.contains(entry.fileName) {
                        outcome.failed[entry.fileName] = error.localizedDescription
                    }
                    outcome.message = "删除旧映射单失败：\(error.localizedDescription)"
                }
                return outcome
            }
        }

        let provider = TicketProvider(client: client, accountID: accountID, directoryID: directoryID, pacer: pacer)
        await withTaskGroup(of: (PeachSTRMIndexEntry, Result<Void, Error>).self) { group in
            var next = 0
            var stop = false
            // 多通道流水线：始终保持最多 channels 个在途上传，单个完成立刻补位，不再等整批 barrier。
            let initial = min(channels, pending.count)
            while next < initial {
                let entry = pending[next]
                next += 1
                group.addTask {
                    let url = stagingDirectory.appendingPathComponent(entry.fileName)
                    do {
                        let data = try Data(contentsOf: url)
                        try await uploadOne(entry: entry, data: data, client: client, provider: provider, pacer: pacer, accountID: accountID)
                        return (entry, .success(()))
                    } catch {
                        return (entry, .failure(error))
                    }
                }
            }
            while let (entry, result) = await group.next() {
                switch result {
                case .success:
                    // 触发 405/429 时，已在途的并发提交仍可能成功落盘；必须如实记账，否则下一轮幂等扫描会与账本不一致。
                    outcome.uploaded.append(entry.fileName)
                    done += 1
                    if !stop { progress?(done, entries.count, "已上传 \(done)/\(entries.count) · \(channels) 路并发") }
                case .failure(let error):
                    if stop { continue }
                    if PeachSTRMIndexError.isRateLimit(error) {
                        await pacer.enterCooldown()
                        outcome.rateLimited = true
                        outcome.message = "115 上传接口返回 405/429，已暂停并保留剩余待上传；120 秒后再试"
                        stop = true
                        group.cancelAll()
                    } else if PeachSTRMIndexError.isAuth(error) {
                        outcome.failed[entry.fileName] = error.localizedDescription
                        outcome.message = "115 登录失效：\(error.localizedDescription)"
                        stop = true
                        group.cancelAll()
                    } else {
                        outcome.failed[entry.fileName] = error.localizedDescription
                        done += 1
                        progress?(done, entries.count, "失败 \(outcome.failed.count) · 已处理 \(done)/\(entries.count)")
                    }
                }
                if !stop && !Task.isCancelled && next < pending.count {
                    let entry = pending[next]
                    next += 1
                    group.addTask {
                        let url = stagingDirectory.appendingPathComponent(entry.fileName)
                        do {
                            let data = try Data(contentsOf: url)
                            try await uploadOne(entry: entry, data: data, client: client, provider: provider, pacer: pacer, accountID: accountID)
                            return (entry, .success(()))
                        } catch {
                            return (entry, .failure(error))
                        }
                    }
                }
            }
        }
        if outcome.message.isEmpty {
            outcome.message = "已上传 \(outcome.uploaded.count) · 跳过相同 \(outcome.skipped.count) · 失败 \(outcome.failed.count)"
        }
        _ = total
        return outcome
    }
}
