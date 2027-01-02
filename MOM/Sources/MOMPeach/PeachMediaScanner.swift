import Foundation

/// 扫描进度快照（对齐 5.1 PeachMediaScanner 的逐页/逐目录进度回调）。
public struct PeachScanUpdate: Sendable {
    public var found: Int
    public var directoriesProcessed: Int
    public var directoriesQueued: Int
    public var pages: Int
    public var current: String
    /// 已发现的目录总数（含尚未处理、正在排队与 115 根目录分页中刚列出的子文件夹），用于消除根目录分页“前几页 0 条”的误解。
    public var directoriesDiscovered: Int
    /// 本轮常规扫描直接识别的垃圾候选数；仅在最终垃圾结果已计算时发布。
    public var junkCandidateCount: Int
    public var junkScanCompleted: Bool

    public init(found: Int, directoriesProcessed: Int, directoriesQueued: Int, pages: Int, current: String, directoriesDiscovered: Int = 0, junkCandidateCount: Int = 0, junkScanCompleted: Bool = false) {
        self.found = found
        self.directoriesProcessed = directoriesProcessed
        self.directoriesQueued = directoriesQueued
        self.pages = pages
        self.current = current
        self.directoriesDiscovered = max(directoriesDiscovered, max(directoriesQueued, directoriesProcessed))
        self.junkCandidateCount = junkCandidateCount
        self.junkScanCompleted = junkScanCompleted
    }
}

/// 115 扫描启动方式（在真正列目录前回调给流水线做媒体库对账）：
/// fresh=全新全量（清理上一轮旧未刮削）；resumed=从断点续扫；incremental=从目录快照增量扫描。
public enum PeachCloudScanPrepared: Sendable {
    case fresh
    case resumed([PeachMediaRecord])
    case incremental([PeachMediaRecord])
}

/// 扫描心跳共享快照：actor 内更新，分离的心跳任务读取，避免心跳拿旧目录/旧计数覆盖新进度。
private final class ScanHeartbeatBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PeachScanUpdate

    init(initial: PeachScanUpdate) {
        self.value = initial
    }

    func update(_ newValue: PeachScanUpdate) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func snapshot() -> PeachScanUpdate {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// 媒体扫描器：本地目录枚举 + 115 多账号挂载递归列目录（对齐 5.1 PeachMediaScanner 的产物齐全判定、深度/目录上限与风控闸门）。
/// 使用 actor 隔离全部扫描工作到协作线程池，主线程只接收进度快照，避免扫描大目录时界面卡死。
public actor PeachMediaScanner {
    public static let shared = PeachMediaScanner()
    private let client = Peach115Client.shared

    private init() {}

    public func scan(
        config: PeachPipelineConfig,
        progress: @escaping @Sendable (PeachScanUpdate) -> Void,
        onBatch: (@Sendable ([PeachMediaRecord]) -> Void)? = nil,
        onCloudPrepared: (@Sendable (PeachCloudScanPrepared) async -> Void)? = nil,
        onJunkResults: (@Sendable (PeachJunkScanResult) async -> Void)? = nil,
        forceFullScan: Bool = false
    ) async throws -> [PeachMediaRecord] {
        Peach115RateGate.shared.configureListRate(qps: config.qps, qpm: config.qpm)
        var records: [PeachMediaRecord] = []
        let source = config.fileSource
        if source == "all" || source == "local" {
            let local = try await scanLocal(config: config, progress: progress)
            records.append(contentsOf: local)
            if !local.isEmpty { onBatch?(local) }
        }
        if source == "all" || source == "cloud115" {
            let cloud = try await scanCloud115(config: config, progress: progress, onBatch: onBatch, onCloudPrepared: onCloudPrepared, onJunkResults: onJunkResults, forceFullScan: forceFullScan)
            records.append(contentsOf: cloud)
        }
        PeachLog("扫描完成：共 \(records.count) 条（source=\(source)）")
        return records
    }

    // MARK: - 本地

    public func scanLocal(config: PeachPipelineConfig, progress: @escaping @Sendable (PeachScanUpdate) -> Void) async throws -> [PeachMediaRecord] {
        let fm = FileManager.default
        var root: URL
        let configured = config.localScanDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty {
            let expanded = (configured as NSString).expandingTildeInPath
            let candidate = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : PeachPaths.documentsRoot.appendingPathComponent(expanded)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                root = candidate
            } else {
                PeachLog("本地扫描目录不存在，回退 Documents：\(configured)")
                root = PeachPaths.documentsRoot
            }
        } else {
            root = PeachPaths.documentsRoot
        }
        let extensions = Set(config.videoExtensions.map { $0.lowercased() })
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        var namesByDirectory: [String: Set<String>] = [:]
        struct LocalCandidate {
            var url: URL
            var name: String
            var ext: String
            var bytes: UInt64
            var directory: String
            var code: String
        }
        var candidates: [LocalCandidate] = []

        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else {
            return []
        }
        var visitedFiles = 0
        while let object = enumerator.nextObject() {
            guard let url = object as? URL else { continue }
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true {
                let relative = relativePath(of: url, under: root)
                let first = relative.components(separatedBy: "/").first ?? ""
                if first == "Artifacts" || first == "MOMPeach" || first.hasPrefix(".") {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            let directory = url.deletingLastPathComponent().path
            let relative = relativePath(of: url, under: root)
            let firstComponent = relative.components(separatedBy: "/").first ?? ""
            if firstComponent == "Artifacts" {
                continue
            }
            namesByDirectory[directory, default: []].insert(name)
            let ext = url.pathExtension.lowercased()
            guard extensions.contains(ext) else { continue }
            let bytes = UInt64(max(0, values?.fileSize ?? 0))
            // STRM 仅作为 115 /MOM_STRM 索引映射单使用，不参与本地播放或本地入库。
            if ext == "strm" { continue }
            if bytes < config.minimumFileBytes { continue }
            let code = PeachFilenameCodeRules.code(fromFileName: name)
            candidates.append(LocalCandidate(url: url, name: name, ext: ext, bytes: bytes, directory: directory, code: code))
            visitedFiles += 1
            if visitedFiles % 24 == 0 {
                progress(PeachScanUpdate(found: candidates.count, directoriesProcessed: 0, directoriesQueued: 0, pages: 0, current: "本地扫描 \(name)"))
                await Task.yield()
            }
        }

        var records: [PeachMediaRecord] = []
        for candidate in candidates {
            try Task.checkCancellation()
            let complete = !candidate.code.isEmpty && Self.artifactsComplete(
                names: namesByDirectory[candidate.directory] ?? [],
                code: candidate.code,
                videoFileName: candidate.name,
                config: config.artifactConfig
            )
            let stableID = PeachMediaRecord.stableIdentifier(path: candidate.url.path, source: .local, accountID: "")
            records.append(PeachMediaRecord(
                id: stableID,
                source: .local,
                path: candidate.url.path,
                name: candidate.name,
                fileExtension: candidate.ext,
                bytes: candidate.bytes,
                directoryIdentifier: candidate.directory,
                remoteIdentifier: "",
                remotePickCode: "",
                accountID: "",
                createdAt: Date(),
                scanArtifactsComplete: complete
            ))
        }
        progress(PeachScanUpdate(found: records.count, directoriesProcessed: 0, directoriesQueued: 0, pages: 0, current: "本地扫描完成"))
        PeachLog("本地扫描：根目录 \(root.path)，发现 \(records.count) 条，产物齐全 \(records.filter(\.scanArtifactsComplete).count) 条")
        return records
    }

    private func relativePath(of url: URL, under root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath) else { return url.lastPathComponent }
        var relative = String(path.dropFirst(rootPath.count))
        while relative.hasPrefix("/") { relative.removeFirst() }
        return relative
    }

    // MARK: - 115 网盘

    private struct CloudScanCheckpoint: Codable {
        /// v2 为含 mode 的完整签名；v3 起 signature 固定为 baseSignature，另有 incrementalMode。
        var version: Int?
        var signature: String
        var incrementalMode: Bool?
        var completedKeys: [String]
        var records: [PeachMediaRecord]
        var namesByDirectory: [String: [String]]?
        var foldersByDirectory: [String: [CloudFolder]]?
        var pending: [CloudDir]?
        var queueIndex: Int?
        var visited: [String]?
        var knownFolderKeys: [String]?
        var directoriesProcessed: Int?
        var directoriesSkipped: Int?
        var failedDirectories: Int?
        var totalPages: Int?
        /// 每个已完成目录的原始条目快照（含 NFO/封面/剧照的 pickcode）：供增量续扫与刮削齐全条目水化复用。
        var entriesByDirectory: [String: [Peach115Entry]]?
    }

    private struct CloudFolder: Codable, Sendable {
        var name: String
        var id: String
    }

    /// 成功扫描后的持久目录快照：24–72 小时（默认 72h）内再次扫描只列根目录并处理新增顶层文件夹，
    /// 旧目录、记录与原始条目（含产物 pickcode）直接复用快照，避免每次全量重扫 3000+ 目录；
    /// 超时、关闭增量或手动全量对账后重新全量列目录。
    private struct CloudDirectoryCatalog: Codable {
        var version: Int
        var signature: String
        var completedKeys: [String]
        var records: [PeachMediaRecord]
        var namesByDirectory: [String: [String]]
        var foldersByDirectory: [String: [CloudFolder]]
        var lastFullScanAt: Date
        var lastIncrementalAt: Date
        /// 价值最高的一层缓存：齐全条目水化时直接用这里的 pickcode 下载 NFO/封面/剧照，不再逐条复列 115。
        var entriesByDirectory: [String: [Peach115Entry]]?
    }

    private struct CloudDirectoryFetchOutcome: Sendable {
        var entries: [Peach115Entry]
        var pageCount: Int
        var totalCount: Int
        var error: PeachError?
    }

    public nonisolated static var catalogFileURL: URL {
        PeachPaths.databaseFile("scan-catalog-115.json")
    }

    private var cloudCheckpointURL: URL {
        PeachPaths.databaseFile("scan-checkpoint-115.json")
    }

    private var cloudCatalogURL: URL {
        Self.catalogFileURL
    }

    /// 读取最近一次成功扫描的目录条目快照（key = "accountID|directoryID"）。
    /// 刮削阶段用它给 Peach115MetadataReader 填充条目缓存：扫描判定齐全的条目直接按快照 pickcode 水化，不再复列 115。
    public nonisolated static func loadCachedDirectoryEntries() -> [String: [Peach115Entry]] {
        guard let catalog = PeachJSON.load(CloudDirectoryCatalog.self, from: catalogFileURL),
              let entries = catalog.entriesByDirectory, !entries.isEmpty else { return [:] }
        return entries
    }

    /// 新版快照保留目录内的完整条目：垃圾识别需要网页快捷方式、推广附件、无番号视频及正片兄弟文件。
    /// 扫描签名已升级，旧版过滤快照会在首次扫描自动完整对账一次；之后增量与断点续扫无需重复列旧目录。
    private nonisolated static func persistedSnapshotEntries(_ entries: [Peach115Entry]) -> [Peach115Entry] {
        entries
    }

    /// 从常规媒体扫描已经取得的目录快照直接生成垃圾结果，不执行任何网络请求或删除。
    public nonisolated static func identifyJunkFiles(
        entriesByDirectory: [String: [Peach115Entry]],
        roots: [Peach115Mount],
        failedDirectoryCount: Int = 0,
        startedAt: Date = Date()
    ) -> PeachJunkScanResult {
        func splitKey(_ key: String) -> (accountID: String, directoryID: String) {
            guard let separator = key.lastIndex(of: "|") else { return ("", key) }
            return (String(key[..<separator]), String(key[key.index(after: separator)...]))
        }
        var childNameByKey: [String: String] = [:]
        var childrenByParent: [String: [String]] = [:]
        for (parentKey, entries) in entriesByDirectory {
            let parentAccount = splitKey(parentKey).accountID
            for entry in entries where entry.isDirectory && !entry.entryID.isEmpty {
                let accountID = entry.accountID.isEmpty ? parentAccount : entry.accountID
                let childKey = "\(accountID)|\(entry.entryID)"
                childNameByKey[childKey] = entry.name
                childrenByParent[parentKey, default: []].append(childKey)
            }
        }
        var pathByKey: [String: String] = [:]
        var queue: [String] = []
        for root in roots {
            let key = "\(root.accountID)|\(root.directoryID)"
            let configured = root.path.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = root.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = configured.isEmpty ? "/" + (name.isEmpty ? "115" : name) : configured
            if pathByKey[key] == nil {
                pathByKey[key] = path
                queue.append(key)
            }
        }
        var index = 0
        while index < queue.count {
            let parent = queue[index]
            index += 1
            let parentPath = pathByKey[parent] ?? "/115"
            for child in childrenByParent[parent] ?? [] where pathByKey[child] == nil {
                let name = childNameByKey[child] ?? "115"
                pathByKey[child] = (parentPath == "/" ? "" : parentPath) + "/" + name
                queue.append(child)
            }
        }

        var snapshots: [PeachJunkDirectorySnapshot] = []
        var fileCount = 0
        let includedKeys = entriesByDirectory.keys.sorted().filter { key in
            roots.isEmpty || pathByKey[key] != nil
        }
        for key in includedKeys {
            let identity = splitKey(key)
            let entries = entriesByDirectory[key] ?? []
            let files = entries.filter { !$0.isDirectory }
            fileCount += files.count
            let path = pathByKey[key] ?? "/" + (childNameByKey[key] ?? "115")
            let directoryName = (path as NSString).lastPathComponent
            let descriptors = files.map { entry in
                PeachJunkFileDescriptor(
                    id: entry.id,
                    fileID: entry.fileID.isEmpty ? entry.entryID : entry.fileID,
                    name: entry.name,
                    bytes: entry.bytes,
                    code: PeachFilenameCodeRules.code(fromFileName: entry.name)
                )
            }
            snapshots.append(PeachJunkDirectorySnapshot(
                directoryID: identity.directoryID,
                path: path,
                releaseCode: PeachFilenameCodeRules.code(fromFileName: directoryName),
                files: descriptors,
                accountID: identity.accountID
            ))
        }
        let candidates = PeachJunkFileRules.candidates(in: snapshots)
        let partial = failedDirectoryCount > 0
        let status = partial
            ? "常规媒体扫描已直接识别，但有 \(failedDirectoryCount) 个目录读取失败；当前覆盖 \(snapshots.count) 个目录、\(fileCount) 个文件，发现 \(candidates.count) 个候选"
            : "常规媒体扫描已直接识别：\(snapshots.count) 个目录、\(fileCount) 个文件，发现 \(candidates.count) 个候选"
        return PeachJunkScanResult(
            candidates: candidates,
            directoryCount: snapshots.count,
            fileCount: fileCount,
            isPartial: partial,
            source: "常规媒体扫描",
            startedAt: startedAt,
            status: status
        )
    }

    /// 纯函数：从目录条目快照中取某番号的候选文件（本目录文件 + 名字含番号的一层子目录文件），与 5.1 远端候选口径一致。
    public nonisolated static func artifactCandidateEntries(
        entriesByDirectory: [String: [Peach115Entry]],
        accountID: String,
        directoryID: String,
        code: String
    ) -> [Peach115Entry]? {
        let parentKey = "\(accountID)|\(directoryID)"
        guard let parent = entriesByDirectory[parentKey] else { return nil }
        // 完整目录快照同时服务垃圾识别；作品资料水化仍只读取原有的 STRM/NFO/图片候选。
        let artifactExtensions: Set<String> = ["strm", "nfo", "jpg", "jpeg", "png", "webp"]
        func isArtifact(_ entry: Peach115Entry) -> Bool {
            !entry.isDirectory && artifactExtensions.contains((entry.name as NSString).pathExtension.lowercased())
        }
        var candidates = parent.filter(isArtifact)
        let codeLower = code.lowercased()
        for folder in parent where folder.isDirectory && folder.name.lowercased().contains(codeLower) {
            let folderID = folder.entryID.isEmpty ? folder.id : folder.entryID
            if let child = entriesByDirectory["\(accountID)|\(folderID)"] {
                candidates.append(contentsOf: child.filter(isArtifact))
            }
        }
        return candidates
    }

    private func saveCloudCatalog(
        signature: String,
        completedKeys: Set<String>,
        records: [PeachMediaRecord],
        namesByDirectory: [String: Set<String>],
        foldersByDirectory: [String: [CloudFolder]],
        entriesByDirectory: [String: [Peach115Entry]],
        lastFullScanAt: Date,
        lastIncrementalAt: Date
    ) {
        let catalog = CloudDirectoryCatalog(
            version: 2,
            signature: signature,
            completedKeys: Array(completedKeys).sorted(),
            records: records,
            namesByDirectory: namesByDirectory.mapValues { Array($0).sorted() },
            foldersByDirectory: foldersByDirectory,
            lastFullScanAt: lastFullScanAt,
            lastIncrementalAt: lastIncrementalAt,
            entriesByDirectory: entriesByDirectory
        )
        PeachJSON.save(catalog, to: cloudCatalogURL)
    }

    private func saveCloudCheckpoint(
        baseSignature: String,
        incrementalMode: Bool,
        completedKeys: Set<String>,
        records: [PeachMediaRecord],
        namesByDirectory: [String: Set<String>],
        foldersByDirectory: [String: [CloudFolder]],
        pending: [CloudDir],
        visited: Set<String>,
        knownFolderKeys: Set<String>,
        directoriesProcessed: Int,
        directoriesSkipped: Int,
        failedDirectories: Int,
        totalPages: Int,
        entriesByDirectory: [String: [Peach115Entry]]
    ) {
        let checkpoint = CloudScanCheckpoint(
            version: 3,
            signature: baseSignature,
            incrementalMode: incrementalMode,
            completedKeys: Array(completedKeys),
            records: records,
            namesByDirectory: namesByDirectory.mapValues { Array($0).sorted() },
            foldersByDirectory: foldersByDirectory,
            pending: pending,
            queueIndex: 0,
            visited: Array(visited),
            knownFolderKeys: Array(knownFolderKeys),
            directoriesProcessed: directoriesProcessed,
            directoriesSkipped: directoriesSkipped,
            failedDirectories: failedDirectories,
            totalPages: totalPages,
            entriesByDirectory: entriesByDirectory
        )
        PeachJSON.save(checkpoint, to: cloudCheckpointURL)
    }

    public func scanCloud115(
        config: PeachPipelineConfig,
        progress: @escaping @Sendable (PeachScanUpdate) -> Void,
        onBatch: (@Sendable ([PeachMediaRecord]) -> Void)? = nil,
        onCloudPrepared: (@Sendable (PeachCloudScanPrepared) async -> Void)? = nil,
        onJunkResults: (@Sendable (PeachJunkScanResult) async -> Void)? = nil,
        forceFullScan: Bool = false
    ) async throws -> [PeachMediaRecord] {
        let junkScanStartedAt = Date()
        let store = Peach115AccountStore.shared
        // 115 扫描固定识别 .strm，即使用户自定义的视频扩展名列表里没有 strm，否则 /MOM_STRM 映射单会被扩展名过滤直接吞掉。
        var extensions = Set(config.videoExtensions.map { $0.lowercased() })
        extensions.insert("strm")
        let pageLimit = min(1000, max(20, config.pageSize))
        let maxDepth = min(16, max(1, config.maxScanDepth))
        let minBytes = config.minimumFileBytes
        let strmFolderName = "MOM_STRM"
        var mounts: [(accountID: String, directoryID: String, name: String)] = []
        var userMountSignatureParts: [String] = []
        var strmDirectoryKeys = Set<String>() // "accountID|cid"，命中的目录始终重读，不被增量/断点跳过
        let accounts = store.accounts
        if accounts.isEmpty { return [] }
        for account in accounts {
            let accountMounts = store.mounts(for: account.id)
            let hasCookie = !store.cookie(for: account.id).isEmpty
            if accountMounts.isEmpty {
                if hasCookie {
                    mounts.append((account.id, "0", "根目录"))
                    userMountSignatureParts.append("\(account.id):0:根目录")
                }
                continue
            }
            let rootMounted = accountMounts.contains { $0.directoryID == "0" }
            for mount in accountMounts {
                let mountName = mount.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let isSTRMMount = mountName.uppercased() == strmFolderName
                // 根目录已挂载时根下 /MOM_STRM 本来就会被扫到，跳过重复的显式 /MOM_STRM 挂载，避免同批重复读两遍。
                if rootMounted && isSTRMMount { continue }
                if isSTRMMount {
                    strmDirectoryKeys.insert("\(account.id)|\(mount.directoryID)")
                }
                mounts.append((account.id, mount.directoryID, mount.name))
                userMountSignatureParts.append("\(account.id):\(mount.directoryID):\(mount.name)")
            }
            // 只扫描用户明确挂载的目录：不再自动把 115 根目录的 /MOM_STRM 追加进扫描。
            // 旧版自动追加会在用户只挂「精选」等业务目录时把整个 /MOM_STRM 全站目录树扫一遍；
            // 需要读取 STRM 索引时，请由用户在挂载设置中显式挂载 MOM_STRM 目录（或挂载 115 根目录）。
            if !accountMounts.isEmpty {
                PeachLog("115 扫描：严格按已挂载目录扫描（\(accountMounts.count) 个），不自动追加 /MOM_STRM")
            }
        }
        guard !mounts.isEmpty else { return [] }

        // 目录级断点 v2 + 持久目录快照：
        // - 相同扫描参数下，断点续扫跳过已完成目录，保留产物文件清单与待处理队列；
        // - 成功扫描后保存 scan-catalog-115.json；fullScanIntervalHours 内再次扫描进入增量模式，
        //   只列根目录并处理新增文件夹，旧目录记录复用快照；超时/关闭增量/参数变化时全量对账。
        // 自动附加的 /MOM_STRM 不写进签名：它在首次上传后才出现/变化，不应让整库快照作废重扫全部视频目录。
        let baseSignature = ([userMountSignatureParts.sorted().joined(separator: ","),
                              "strictMounts=v2-junk-full-entries",
                              "\(pageLimit)", "\(maxDepth)", "\(minBytes)",
                              "poster=\(config.artifactConfig.scrapePoster)", "still=\(config.artifactConfig.scrapeStill)",
                              extensions.sorted().joined(separator: ",")]).joined(separator: "|")
        let savedCatalog = PeachJSON.load(CloudDirectoryCatalog.self, from: cloudCatalogURL)
        let catalogHasEntries = !(savedCatalog?.entriesByDirectory?.isEmpty ?? true)
        let catalogValid = savedCatalog?.signature == baseSignature && catalogHasEntries
        if savedCatalog?.signature == baseSignature, !catalogHasEntries {
            PeachLog("115 增量扫描：旧目录快照不含条目 pickcode 缓存，首轮升级自动全量一次补齐（完成后恢复 24–72h 增量）")
        }
        let clampedIntervalHours = min(72.0, max(24.0, config.fullScanIntervalHours))
        let fullScanInterval = clampedIntervalHours * 3600.0
        var incrementalMode: Bool = {
            guard !forceFullScan, config.incrementalScanEnabled, catalogValid, let savedCatalog else { return false }
            let age = Date().timeIntervalSince(savedCatalog.lastFullScanAt)
            return age >= 0 && age < fullScanInterval
        }()
        if forceFullScan {
            PeachLog("115 手动全量对账：忽略目录快照与增量判定，重新列全部目录（完成后刷新 lastFullScanAt）")
        }
        let legacyFullSignature = baseSignature + "|mode=full"
        let legacyIncrementalSignature = baseSignature + "|mode=incremental"
        var completedKeys = Set<String>()
        var records: [PeachMediaRecord] = []
        var knownRecordIDs = Set<String>()
        var namesByDirectory: [String: Set<String>] = [:]
        var foldersByDirectory: [String: [CloudFolder]] = [:]
        var entriesByDirectory: [String: [Peach115Entry]] = [:]
        var visited = Set<String>()
        var queueIndex = 0
        var directoriesProcessed = 0
        var directoriesSkipped = 0
        var failedDirectories = 0
        var totalPages = 0
        var incrementalSkippedCount = 0
        // 失败目录留到下次续扫重试：本轮继续扫别的目录，不原地死磕，也不永久丢掉这个目录。
        var deferredFailedDirs: [CloudDir] = []
        let initialPending = mounts.map { CloudDir(accountID: $0.accountID, cid: $0.directoryID, relative: [], mountName: $0.name, depth: 0) }
        var pending: [CloudDir] = initialPending
        var knownFolderKeys = Set(initialPending.map { "\($0.accountID)|\($0.cid)" })
        var restoredCheckpoint = false

        var loadedIncrementalSnapshot = false
        if forceFullScan {
            if FileManager.default.fileExists(atPath: cloudCheckpointURL.path) {
                try? FileManager.default.removeItem(at: cloudCheckpointURL)
                PeachLog("115 手动全量对账：已清理旧扫描断点，从头全量列目录")
            }
        } else if let checkpoint = PeachJSON.load(CloudScanCheckpoint.self, from: cloudCheckpointURL) {
            let checkpointVersion = checkpoint.version ?? 2
            let checkpointIncremental: Bool
            let baseMatches: Bool
            if checkpointVersion >= 3, let savedIncremental = checkpoint.incrementalMode {
                checkpointIncremental = savedIncremental
                baseMatches = checkpoint.signature == baseSignature
            } else if checkpoint.signature == legacyFullSignature || checkpoint.signature == legacyIncrementalSignature {
                checkpointIncremental = checkpoint.signature == legacyIncrementalSignature
                baseMatches = true
            } else {
                checkpointIncremental = incrementalMode
                baseMatches = false
            }
            if baseMatches,
               let savedNames = checkpoint.namesByDirectory,
               let savedPending = checkpoint.pending,
               let savedVisited = checkpoint.visited,
               let savedKnown = checkpoint.knownFolderKeys {
                // 断点只依赖挂载与扫描参数：暂停期间即使增量/全量模式切换（例如跨过 24–72h 对账间隔），
                // 也按断点原模式继续扫完，绝不清空断点从头再来；下一轮扫描再自动做全量对账。
                if checkpointIncremental != incrementalMode {
                    PeachLog("115 扫描续扫：断点模式=\(checkpointIncremental ? "增量" : "全量") 当前模式=\(incrementalMode ? "增量" : "全量")，按断点继续")
                    incrementalMode = checkpointIncremental
                }
                completedKeys = Set(checkpoint.completedKeys)
                for record in checkpoint.records where knownRecordIDs.insert(record.id).inserted {
                    records.append(record)
                }
                namesByDirectory = savedNames.mapValues { Set($0) }
                foldersByDirectory = checkpoint.foldersByDirectory ?? [:]
                entriesByDirectory = checkpoint.entriesByDirectory ?? [:]
                pending = savedPending
                visited = Set(savedVisited)
                knownFolderKeys = Set(savedKnown)
                directoriesProcessed = checkpoint.directoriesProcessed ?? 0
                directoriesSkipped = checkpoint.directoriesSkipped ?? 0
                failedDirectories = checkpoint.failedDirectories ?? 0
                totalPages = checkpoint.totalPages ?? 0
                queueIndex = 0
                restoredCheckpoint = true
                PeachLog("115 扫描续扫断点 v\(checkpointVersion)[\(incrementalMode ? "增量" : "全量")]：已扫描目录=\(directoriesProcessed) 已完成=\(completedKeys.count) 已保留记录=\(records.count) 待处理目录=\(pending.count) 已发现目录=\(knownFolderKeys.count)")
            } else if baseMatches {
                try? FileManager.default.removeItem(at: cloudCheckpointURL)
                PeachLog("115 扫描断点结构不完整，已丢弃并重新扫描")
            } else {
                try? FileManager.default.removeItem(at: cloudCheckpointURL)
                PeachLog("115 扫描断点签名不匹配：挂载目录或扫描参数已变化，旧断点作废")
            }
        } else if FileManager.default.fileExists(atPath: cloudCheckpointURL.path) {
            try? FileManager.default.removeItem(at: cloudCheckpointURL)
            PeachLog("115 扫描断点文件无法解析，已丢弃")
        }
        if !restoredCheckpoint, incrementalMode, catalogValid, let savedCatalog {
            completedKeys = Set(savedCatalog.completedKeys)
            for record in savedCatalog.records where knownRecordIDs.insert(record.id).inserted {
                records.append(record)
            }
            namesByDirectory = savedCatalog.namesByDirectory.mapValues { Set($0) }
            foldersByDirectory = savedCatalog.foldersByDirectory
            entriesByDirectory = savedCatalog.entriesByDirectory ?? [:]
            loadedIncrementalSnapshot = true
            PeachLog("115 增量扫描：载入目录快照 \(completedKeys.count) 个目录 · \(records.count) 条记录 · 条目缓存 \(entriesByDirectory.count) 个目录（齐全产物水化可直接复用 pickcode），仅列根目录并扫描新增顶层文件夹")
        }

        var recordIndexByID: [String: Int] = [:]
        recordIndexByID.reserveCapacity(records.count * 2)
        for (index, record) in records.enumerated() { recordIndexByID[record.id] = index }
        var recordIDsByDirectory: [String: [String]] = [:]
        for record in records {
            recordIDsByDirectory["\(record.accountID)|\(record.directoryIdentifier)", default: []].append(record.id)
        }
        var parentKeyByKey: [String: String] = [:]

        // 心跳线程只读这个线程安全的最新快照，保证分页/目录切换时计数不会倒退。
        let liveSnapshot = ScanHeartbeatBox(initial: PeachScanUpdate(
            found: records.count,
            directoriesProcessed: directoriesProcessed,
            directoriesQueued: pending.count,
            pages: totalPages,
            current: "准备扫描",
            directoriesDiscovered: knownFolderKeys.count
        ))
        func emit(_ update: PeachScanUpdate) {
            let normalized = PeachScanUpdate(
                found: update.found,
                directoriesProcessed: update.directoriesProcessed,
                directoriesQueued: update.directoriesQueued,
                pages: update.pages,
                current: update.current,
                directoriesDiscovered: max(update.directoriesDiscovered, knownFolderKeys.count),
                junkCandidateCount: update.junkCandidateCount,
                junkScanCompleted: update.junkScanCompleted
            )
            liveSnapshot.update(normalized)
            progress(normalized)
        }
        // 在真正列目录之前通知流水线做媒体库对账：全新扫描清掉上一轮旧未刮削，续扫/增量把断点记录补回媒体库。
        let prepared: PeachCloudScanPrepared
        if restoredCheckpoint {
            prepared = .resumed(records)
        } else if loadedIncrementalSnapshot {
            prepared = .incremental(records)
        } else {
            prepared = .fresh
        }
        if let onCloudPrepared {
            await onCloudPrepared(prepared)
        }
        emit(PeachScanUpdate(
            found: records.count,
            directoriesProcessed: directoriesProcessed,
            directoriesQueued: pending.count,
            pages: totalPages,
            current: restoredCheckpoint ? "从断点继续扫描，已完成 \(directoriesProcessed) 个目录" : (loadedIncrementalSnapshot ? "增量扫描：已载入快照，检查新增目录" : "准备扫描"),
            directoriesDiscovered: knownFolderKeys.count
        ))
        if restoredCheckpoint {
            PeachLog("115 扫描续扫已启动：从第 \(queueIndex + 1) 个待处理目录继续，剩余 \(pending.count)")
        } else if !loadedIncrementalSnapshot {
            PeachLog("115 扫描起点：全新全量扫描，已清理旧扫描状态，媒体库当前未刮削 \(records.count)")
        }

        func persist(includeCurrent: CloudDir? = nil) {
            var merged: [CloudDir] = []
            var seenKeys = Set<String>()
            let tail = (includeCurrent.map { [$0] } ?? []) + Array(pending[queueIndex...])
            for item in tail {
                if seenKeys.insert("\(item.accountID)|\(item.cid)").inserted { merged.append(item) }
            }
            var visitedToSave = visited
            if let includeCurrent {
                visitedToSave.remove("\(includeCurrent.accountID)|\(includeCurrent.cid)")
            }
            for item in deferredFailedDirs {
                let key = "\(item.accountID)|\(item.cid)"
                if seenKeys.insert(key).inserted {
                    merged.append(item)
                    visitedToSave.remove(key)
                }
            }
            saveCloudCheckpoint(
                baseSignature: baseSignature,
                incrementalMode: incrementalMode,
                completedKeys: completedKeys,
                records: records,
                namesByDirectory: namesByDirectory,
                foldersByDirectory: foldersByDirectory,
                pending: merged,
                visited: visitedToSave,
                knownFolderKeys: knownFolderKeys,
                directoriesProcessed: directoriesProcessed,
                directoriesSkipped: directoriesSkipped,
                failedDirectories: failedDirectories,
                totalPages: totalPages,
                entriesByDirectory: entriesByDirectory
            )
            PeachLog("115 扫描断点已保存：模式=\(incrementalMode ? "增量" : "全量") 已扫描目录=\(directoriesProcessed) 已完成=\(completedKeys.count) 保留记录=\(records.count) 待处理=\(merged.count)")
        }
        func applyFinalized(_ list: [PeachMediaRecord]) -> [PeachMediaRecord] {
            var updatedRecords: [PeachMediaRecord] = []
            for record in list {
                guard let index = recordIndexByID[record.id] else { continue }
                if records[index] != record {
                    records[index] = record
                    updatedRecords.append(record)
                }
            }
            return updatedRecords
        }

        var consecutiveTransientFailures = 0
        let maxConsecutiveTransientFailures = 5
        var lastCheckpointCount = completedKeys.count
        var lastCheckpointAt = Date()
        // 双路预取：当前目录在途时提前拉下一个目录；真正的在途上限/升档由 Peach115RateGate 控制。
        var prefetchedTasks: [String: Task<CloudDirectoryFetchOutcome, Never>] = [:]
        var prefetchKeys = Set<String>()
        defer {
            for task in prefetchedTasks.values { task.cancel() }
        }

        while queueIndex < pending.count {
            if Task.isCancelled {
                persist(includeCurrent: pending[queueIndex])
                PeachLog("115 扫描暂停：断点已保存，已扫描目录=\(directoriesProcessed) 保留记录=\(records.count) 待处理=\(pending.count - queueIndex)")
                throw PeachError.cancelled
            }
            let dir = pending[queueIndex]
            queueIndex += 1
            let visitKey = "\(dir.accountID)|\(dir.cid)"
            guard !visited.contains(visitKey) else { continue }
            visited.insert(visitKey)
            if dir.depth > maxDepth {
                PeachLog("115 扫描超过最大深度 \(maxDepth)，跳过 \(dir.cid)")
                continue
            }
            let directoryLabel = ([dir.mountName] + dir.relative).joined(separator: "/")
            // /MOM_STRM 目录永远重读：增量扫描新增/变化的映射单必须立刻反映到媒体库，不受 completedKeys 跳过。
            if dir.relative.isEmpty, dir.mountName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == strmFolderName {
                strmDirectoryKeys.insert(visitKey)
            }
            let isSTRMDirectory = strmDirectoryKeys.contains(visitKey)
            if dir.depth > 0, completedKeys.contains(visitKey), !isSTRMDirectory {
                directoriesProcessed += 1
                directoriesSkipped += 1
                if directoriesSkipped % 50 == 0 {
                    emit(PeachScanUpdate(
                        found: records.count,
                        directoriesProcessed: directoriesProcessed,
                        directoriesQueued: pending.count - queueIndex,
                        pages: totalPages,
                        current: "跳过断点已完成目录 \(directoriesSkipped) 个",
                        directoriesDiscovered: knownFolderKeys.count
                    ))
                }
                continue
            }
            let previousEntries = entriesByDirectory[visitKey] ?? []
            // 断点/失败重试时目录可能残留半成品记录：先清掉本目录未完成记录，避免重复或漏算产物齐全。
            var removedIDs = Set<String>()
            records.removeAll { record in
                if record.isSTRMIndexOnly { return false }
                let matches = record.accountID == dir.accountID && record.directoryIdentifier == dir.cid
                if matches { removedIDs.insert(record.id) }
                return matches
            }
            entriesByDirectory.removeValue(forKey: visitKey)
            if !removedIDs.isEmpty {
                knownRecordIDs.subtract(removedIDs)
                recordIndexByID = Dictionary(uniqueKeysWithValues: records.enumerated().map { ($0.element.id, $0.offset) })
                recordIDsByDirectory = [:]
                for record in records {
                    recordIDsByDirectory["\(record.accountID)|\(record.directoryIdentifier)", default: []].append(record.id)
                }
            }
            let namesKey = visitKey
            var fileNames = Set<String>()
            var childFolders: [CloudFolder] = []
            var directoryRecords: [PeachMediaRecord] = []
            var strmEntries: [Peach115Entry] = []
            emit(PeachScanUpdate(
                found: records.count,
                directoriesProcessed: directoriesProcessed,
                directoriesQueued: pending.count - queueIndex,
                pages: totalPages,
                current: "\(directoryLabel) · 请求中（已发现目录 \(knownFolderKeys.count) 个）",
                directoriesDiscovered: knownFolderKeys.count
            ))
            let allowTransientRetry = dir.depth == 0 || dir.retryCount > 0
            let fetchTask: Task<CloudDirectoryFetchOutcome, Never>
            if let prefetched = prefetchedTasks.removeValue(forKey: visitKey) {
                prefetchKeys.remove(visitKey)
                fetchTask = prefetched
            } else {
                let cid = dir.cid
                let accountID = dir.accountID
                fetchTask = Task.detached(priority: .utility) { [self] in
                    await self.fetchAllDirectoryEntries(
                        cid: cid,
                        limit: pageLimit,
                        accountID: accountID,
                        allowTransientRetry: allowTransientRetry
                    )
                }
            }
            // 提前为下一个候选目录占据队伍位置：第一档只有 1 个在途，预取任务会在闸门排队；
            // 升到第二/三档后允许 2 路在途，预取结果直接复用，不再重复请求。
            if queueIndex < pending.count {
                var lookahead = queueIndex
                while lookahead < pending.count {
                    let candidate = pending[lookahead]
                    lookahead += 1
                    let candidateKey = "\(candidate.accountID)|\(candidate.cid)"
                    if visited.contains(candidateKey) { continue }
                    if candidate.depth > maxDepth { continue }
                    if candidate.depth > 0 && completedKeys.contains(candidateKey) && !strmDirectoryKeys.contains(candidateKey) { continue }
                    if prefetchKeys.contains(candidateKey) { continue }
                    prefetchKeys.insert(candidateKey)
                    let candidateCID = candidate.cid
                    let candidateAccount = candidate.accountID
                    let candidateAllowRetry = candidate.depth == 0 || candidate.retryCount > 0
                    prefetchedTasks[candidateKey] = Task.detached(priority: .utility) { [self] in
                        await self.fetchAllDirectoryEntries(
                            cid: candidateCID,
                            limit: pageLimit,
                            accountID: candidateAccount,
                            allowTransientRetry: candidateAllowRetry
                        )
                    }
                    break
                }
            }
            let heartbeat = Task.detached(priority: .utility) {
                var waited = 1
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { break }
                    let snap = liveSnapshot.snapshot()
                    progress(PeachScanUpdate(
                        found: snap.found,
                        directoriesProcessed: snap.directoriesProcessed,
                        directoriesQueued: snap.directoriesQueued,
                        pages: snap.pages,
                        current: "\(directoryLabel) · 等待 115 响应 \(waited)s（已发现目录 \(snap.directoriesDiscovered)）",
                        directoriesDiscovered: snap.directoriesDiscovered
                    ))
                    waited += 1
                }
            }
            defer { heartbeat.cancel() }
            do {
                let outcome: CloudDirectoryFetchOutcome = await withTaskCancellationHandler {
                    await fetchTask.value
                } onCancel: {
                    fetchTask.cancel()
                }
                totalPages += outcome.pageCount
                if let error = outcome.error { throw error }
                // 保留本目录目录项与 NFO/封面/剧照条目（含 pickcode），供增量续扫、下一轮增量与刮削齐全条目水化复用。
                entriesByDirectory[visitKey] = Self.persistedSnapshotEntries(outcome.entries)
                for entry in outcome.entries {
                    let name = entry.name
                    if name.isEmpty { continue }
                    if entry.isDirectory {
                        if name.hasPrefix(".") || name == "__MACOSX" { continue }
                        if !entry.entryID.isEmpty {
                            childFolders.append(CloudFolder(name: name, id: entry.entryID))
                        }
                        continue
                    }
                    fileNames.insert(name)
                    let ext = (name as NSString).pathExtension.lowercased()
                    guard extensions.contains(ext) else { continue }
                    if ext == "strm" {
                        // 延迟到目录页列完后批量读取映射单，绝不把 .strm 自己的 pickcode 当视频。
                        strmEntries.append(entry)
                        continue
                    }
                    if entry.bytes > 0 && entry.bytes < minBytes { continue }
                    let displayPath = ([dir.mountName] + dir.relative + [name]).joined(separator: "/")
                    let stableID = PeachMediaRecord.stableIdentifier(path: displayPath, source: .cloud115, accountID: dir.accountID)
                    guard knownRecordIDs.insert(stableID).inserted else { continue }
                    let remoteID = entry.fileID.isEmpty ? entry.entryID : entry.fileID
                    let record = PeachMediaRecord(
                        id: stableID,
                        source: .cloud115,
                        path: displayPath,
                        name: name,
                        fileExtension: ext,
                        bytes: entry.bytes,
                        directoryIdentifier: dir.cid,
                        remoteIdentifier: remoteID,
                        remotePickCode: entry.pickCode,
                        accountID: dir.accountID,
                        createdAt: Date(),
                        scanArtifactsComplete: false
                    )
                    directoryRecords.append(record)
                    records.append(record)
                    recordIndexByID[record.id] = records.count - 1
                    recordIDsByDirectory[visitKey, default: []].append(record.id)
                }
                emit(PeachScanUpdate(
                    found: records.count,
                    directoriesProcessed: directoriesProcessed,
                    directoriesQueued: pending.count - queueIndex,
                    pages: totalPages,
                    current: "\(directoryLabel) · 已列完 \(outcome.pageCount) 页 · 已发现目录 \(knownFolderKeys.count) 个",
                    directoriesDiscovered: knownFolderKeys.count
                ))
                if isSTRMDirectory || !strmEntries.isEmpty {
                    let expectedUID = accounts.first(where: { $0.id == dir.accountID })?.userID ?? ""
                    let oldIndexRecords = isSTRMDirectory
                        ? records.filter { $0.isSTRMIndexOnly && $0.accountID == dir.accountID }
                        : []
                    let oldByName = Dictionary(oldIndexRecords.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                    let previousByName = Dictionary(
                        previousEntries.filter { entry in
                            !entry.isDirectory && (entry.name as NSString).pathExtension.lowercased() == "strm"
                        }.map { ($0.name, $0) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    var reusableOld: [(entry: Peach115Entry, record: PeachMediaRecord)] = []
                    var fetchEntries: [Peach115Entry] = []
                    for entry in strmEntries {
                        if isSTRMDirectory,
                           let prev = previousByName[entry.name],
                           let old = oldByName[entry.name],
                           !old.strmOriginalDirectoryID.isEmpty,
                           prev.entryID == entry.entryID,
                           prev.fileID == entry.fileID,
                           prev.bytes == entry.bytes,
                           prev.sha1 == entry.sha1,
                           prev.modifiedAt == entry.modifiedAt {
                            reusableOld.append((entry, old))
                        } else {
                            fetchEntries.append(entry)
                        }
                    }
                    var mappings: [String: PeachSTRMMapping] = [:]
                    if !fetchEntries.isEmpty {
                        let total = fetchEntries.count
                        let reusedText = reusableOld.isEmpty ? "" : " · 复用 \(reusableOld.count)"
                        emit(PeachScanUpdate(
                            found: records.count,
                            directoriesProcessed: directoriesProcessed,
                            directoriesQueued: pending.count - queueIndex,
                            pages: totalPages,
                            current: "\(directoryLabel) · 读取 STRM 索引 0/\(total)\(reusedText)",
                            directoriesDiscovered: knownFolderKeys.count
                        ))
                        mappings = try await PeachSTRMIndexReader.fetchMappings(
                            entries: fetchEntries,
                            accountID: dir.accountID,
                            expectedAccountUID: expectedUID,
                            config: config.artifactConfig,
                            progress: { processed, total in
                                let snap = liveSnapshot.snapshot()
                                progress(PeachScanUpdate(
                                    found: snap.found,
                                    directoriesProcessed: snap.directoriesProcessed,
                                    directoriesQueued: snap.directoriesQueued,
                                    pages: snap.pages,
                                    current: "\(directoryLabel) · 读取 STRM 索引 \(processed)/\(total)\(reusedText)",
                                    directoriesDiscovered: snap.directoriesDiscovered
                                ))
                            }
                        )
                        try Task.checkCancellation()
                    }
                    // 读取成功后才替换旧的仅索引记录：目录读取/取链失败（限流、登录失效、取消）时旧条目原样保留；
                    // 成功时整批重建可同步映射单更新与删除，且避免 root 挂载 + 显式挂载重复导致双份条目。
                    if isSTRMDirectory {
                        let oldIDs = Set(oldIndexRecords.map(\.id))
                        if !oldIDs.isEmpty {
                            records.removeAll { oldIDs.contains($0.id) }
                            knownRecordIDs.subtract(oldIDs)
                            recordIndexByID = Dictionary(uniqueKeysWithValues: records.enumerated().map { ($0.element.id, $0.offset) })
                            recordIDsByDirectory = [:]
                            for record in records {
                                recordIDsByDirectory["\(record.accountID)|\(record.directoryIdentifier)", default: []].append(record.id)
                            }
                        }
                    }
                    var skipped = 0
                    var added = 0
                    // 1) 未变化的映射单直接复用上次读出的原目录与 complete 判定（路径按本次挂载名重建，稳定 ID 不变）。
                    for pair in reusableOld {
                        let entry = pair.entry
                        let old = pair.record
                        let displayPath = ([dir.mountName] + dir.relative + [entry.name]).joined(separator: "/")
                        let stableID = PeachMediaRecord.stableIdentifier(path: displayPath, source: .cloud115, accountID: dir.accountID)
                        guard knownRecordIDs.insert(stableID).inserted else { continue }
                        let record = PeachMediaRecord(
                            id: stableID,
                            source: .cloud115,
                            path: displayPath,
                            name: entry.name,
                            fileExtension: "strm",
                            bytes: entry.bytes,
                            directoryIdentifier: old.directoryIdentifier,
                            remoteIdentifier: "",
                            remotePickCode: "",
                            accountID: dir.accountID,
                            createdAt: old.createdAt,
                            scanArtifactsComplete: old.scanArtifactsComplete,
                            isSTRMIndexOnly: true,
                            strmOriginalDirectoryID: old.strmOriginalDirectoryID
                        )
                        directoryRecords.append(record)
                        records.append(record)
                        recordIndexByID[record.id] = records.count - 1
                        recordIDsByDirectory[visitKey, default: []].append(record.id)
                        added += 1
                    }
                    // 2) 新增/变化/首次读取的映射单使用本次下载解析结果。
                    for entry in fetchEntries {
                        guard let mapping = mappings[entry.id] else { skipped += 1; continue }
                        let name = entry.name
                        let displayPath = ([dir.mountName] + dir.relative + [name]).joined(separator: "/")
                        let stableID = PeachMediaRecord.stableIdentifier(path: displayPath, source: .cloud115, accountID: dir.accountID)
                        guard knownRecordIDs.insert(stableID).inserted else { continue }
                        let complete = mapping.satisfies(config.artifactConfig)
                        let record = PeachMediaRecord(
                            id: stableID,
                            source: .cloud115,
                            path: displayPath,
                            name: name,
                            fileExtension: "strm",
                            bytes: entry.bytes,
                            directoryIdentifier: mapping.originalDirectoryID,
                            remoteIdentifier: "",
                            remotePickCode: "",
                            accountID: dir.accountID,
                            createdAt: Date(),
                            scanArtifactsComplete: complete,
                            isSTRMIndexOnly: true,
                            strmOriginalDirectoryID: mapping.originalDirectoryID
                        )
                        directoryRecords.append(record)
                        records.append(record)
                        recordIndexByID[record.id] = records.count - 1
                        recordIDsByDirectory[visitKey, default: []].append(record.id)
                        added += 1
                    }
                    PeachLog("STRM 索引目录 \(directoryLabel)：文件 \(strmEntries.count) 个，复用 \(reusableOld.count) 条，本次读取 \(fetchEntries.count) 个，有效映射 \(added) 条，忽略无效 \(skipped) 条")
                }
            } catch {
                let cancelled = Task.isCancelled || ((error as? PeachError)?.isCancellation ?? false)
                let authExpired: Bool = {
                    if case .auth = (error as? PeachError) { return true }
                    return false
                }()
                let rateLimitStatus: Int? = {
                    if case .network(let status, _) = (error as? PeachError), status == 403 || status == 405 || status == 429 { return status }
                    return nil
                }()
                let rateLimited = rateLimitStatus != nil
                persist(includeCurrent: dir)
                if cancelled {
                    PeachLog("115 扫描暂停：当前目录已放回队列，断点已保存，已扫描目录=\(directoriesProcessed) 保留记录=\(records.count) 待处理=\(pending.count - queueIndex + 1)")
                }
                if cancelled || authExpired || rateLimited || dir.depth == 0 {
                    if rateLimited, let status = rateLimitStatus {
                        let message = "115 列目录触发风控（HTTP \(status)），已停止扫描并保存进度，冷却 120 秒后可继续"
                        PeachLog("115 扫描暂停：\(message)")
                        emit(PeachScanUpdate(found: records.count, directoriesProcessed: directoriesProcessed, directoriesQueued: pending.count - queueIndex, pages: totalPages, current: message, directoriesDiscovered: knownFolderKeys.count))
                    } else if authExpired {
                        let message = "115 登录失效或返回人机验证页，已停止扫描并保存进度，请重新登录 115 后继续"
                        PeachLog("115 扫描暂停：\(message)")
                        emit(PeachScanUpdate(found: records.count, directoriesProcessed: directoriesProcessed, directoriesQueued: pending.count - queueIndex, pages: totalPages, current: message, directoriesDiscovered: knownFolderKeys.count))
                    }
                    throw error
                }
                let transient: Bool = {
                    if let peach = error as? PeachError { return Self.isTransient(peach) }
                    return false
                }()
                if transient {
                    consecutiveTransientFailures += 1
                    if consecutiveTransientFailures >= maxConsecutiveTransientFailures {
                        let message = "115 连续 \(consecutiveTransientFailures) 个目录读取超时，可能触发软风控；已保存扫描进度，请稍后继续"
                        PeachLog("115 扫描暂停：\(message)")
                        emit(PeachScanUpdate(found: records.count, directoriesProcessed: directoriesProcessed, directoriesQueued: pending.count - queueIndex, pages: totalPages, current: message, directoriesDiscovered: knownFolderKeys.count))
                        throw PeachError.message(message)
                    }
                    if dir.retryCount < 1 {
                        // 单个目录超时不再原地卡 30~60 秒：立即延后到队尾重试一次，先继续扫其它目录。
                        PeachLog("115 扫描目录超时，延后重试 \(directoryLabel) cid=\(dir.cid) error=\(error.localizedDescription)")
                        pending.append(CloudDir(
                            accountID: dir.accountID,
                            cid: dir.cid,
                            relative: dir.relative,
                            mountName: dir.mountName,
                            depth: dir.depth,
                            retryCount: dir.retryCount + 1,
                            deferredFailure: dir.deferredFailure
                        ))
                        emit(PeachScanUpdate(found: records.count, directoriesProcessed: directoriesProcessed, directoriesQueued: pending.count - queueIndex, pages: totalPages, current: "延后重试 \(directoryLabel)", directoriesDiscovered: knownFolderKeys.count))
                        await Task.yield()
                        continue
                    }
                } else {
                    consecutiveTransientFailures = 0
                }
                if dir.deferredFailure != true {
                    failedDirectories += 1
                }
                var deferred = dir
                deferred.retryCount = 0
                deferred.deferredFailure = true
                deferredFailedDirs.append(deferred)
                directoriesProcessed += 1
                PeachLog("115 扫描目录失败已延后到下次续扫 \(directoryLabel) cid=\(dir.cid) error=\(error.localizedDescription)，累计失败=\(failedDirectories)")
                emit(PeachScanUpdate(found: records.count, directoriesProcessed: directoriesProcessed, directoriesQueued: pending.count - queueIndex, pages: totalPages, current: "跳过失败目录 \(directoryLabel)", directoriesDiscovered: knownFolderKeys.count))
                await Task.yield()
                continue
            }
            namesByDirectory[namesKey] = fileNames
            foldersByDirectory[namesKey] = childFolders
            for folder in childFolders {
                if dir.depth + 1 > maxDepth { continue }
                let childKey = "\(dir.accountID)|\(folder.id)"
                let isSTRMChild = dir.depth == 0 && folder.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == strmFolderName
                if isSTRMChild { strmDirectoryKeys.insert(childKey) }
                if incrementalMode && dir.depth == 0 && completedKeys.contains(childKey) && !isSTRMChild {
                    // 增量扫描：根目录下旧文件夹直接复用目录快照，不占队列、不计入本次待扫总数；/MOM_STRM 例外，始终重读。
                    incrementalSkippedCount += 1
                    continue
                }
                if !visited.contains(childKey), knownFolderKeys.insert(childKey).inserted {
                    parentKeyByKey[childKey] = visitKey
                    pending.append(CloudDir(
                        accountID: dir.accountID,
                        cid: folder.id,
                        relative: dir.relative + [folder.name],
                        mountName: dir.mountName,
                        depth: dir.depth + 1
                    ))
                }
            }
            consecutiveTransientFailures = 0
            directoriesProcessed += 1
            if dir.depth > 0 { completedKeys.insert(visitKey) }
            if dir.deferredFailure == true {
                failedDirectories = max(0, failedDirectories - 1)
            }

            // 关键：目录一列完就按“本目录 + 同番号子目录已落盘产物”计算 scanArtifactsComplete，
            // 再把带真实齐全标记的记录交给 onBatch，未刮削才能随扫描实时增长。
            let finalizedDirectory = finalizeRecordList(directoryRecords, namesByDirectory: namesByDirectory, foldersByDirectory: foldersByDirectory, config: config.artifactConfig)
            _ = applyFinalized(finalizedDirectory)
            if !finalizedDirectory.isEmpty { onBatch?(finalizedDirectory) }

            // 父目录先于同番号子目录完成时，子目录落盘后重新判定父目录记录并补发更新，避免完整产物被误算未刮削。
            if let parentKey = parentKeyByKey[visitKey] {
                let parentRecords = (recordIDsByDirectory[parentKey] ?? []).compactMap { id -> PeachMediaRecord? in
                    guard let index = recordIndexByID[id] else { return nil }
                    return records[index]
                }
                let refinalized = finalizeRecordList(parentRecords, namesByDirectory: namesByDirectory, foldersByDirectory: foldersByDirectory, config: config.artifactConfig)
                let changedParents = applyFinalized(refinalized)
                if !changedParents.isEmpty { onBatch?(changedParents) }
            }

            if dir.depth > 0 && (completedKeys.count - lastCheckpointCount >= 10 || Date().timeIntervalSince(lastCheckpointAt) >= 5) {
                lastCheckpointCount = completedKeys.count
                lastCheckpointAt = Date()
                persist()
            }
            PeachLog("115 扫描目录 \(directoryLabel) cid=\(dir.cid) 子目录=\(childFolders.count) 本目录发现 \(directoryRecords.count) 条 累计 \(records.count) 条 排队=\(pending.count - queueIndex)")
            emit(PeachScanUpdate(
                found: records.count,
                directoriesProcessed: directoriesProcessed,
                directoriesQueued: pending.count - queueIndex,
                pages: totalPages,
                current: "\(directoryLabel) · 已发现目录 \(knownFolderKeys.count) 个",
                directoriesDiscovered: knownFolderKeys.count
            ))
            await Task.yield()
        }

        // 扫描收敛：按 5.1 口径重算每条记录的产物齐全判定，并按路径排序 + ID 去重。
        let finalizedAll = finalizeRecordList(records, namesByDirectory: namesByDirectory, foldersByDirectory: foldersByDirectory, config: config.artifactConfig)
            .sorted(by: { $0.path < $1.path })
        var finalized: [PeachMediaRecord] = []
        var seenFinal = Set<String>()
        for record in finalizedAll where seenFinal.insert(record.id).inserted {
            finalized.append(record)
        }
        if failedDirectories == 0 && !Task.isCancelled {
            let lastFull = (incrementalMode && catalogValid ? (savedCatalog?.lastFullScanAt ?? Date()) : Date())
            saveCloudCatalog(
                signature: baseSignature,
                completedKeys: completedKeys,
                records: finalized,
                namesByDirectory: namesByDirectory,
                foldersByDirectory: foldersByDirectory,
                entriesByDirectory: entriesByDirectory,
                lastFullScanAt: lastFull,
                lastIncrementalAt: Date()
            )
            try? FileManager.default.removeItem(at: cloudCheckpointURL)
        } else {
            persist()
        }
        let junkRoots = mounts.map { Peach115Mount(accountID: $0.accountID, directoryID: $0.directoryID, name: $0.name) }
        let junkResult = Self.identifyJunkFiles(
            entriesByDirectory: entriesByDirectory,
            roots: junkRoots,
            failedDirectoryCount: failedDirectories,
            startedAt: junkScanStartedAt
        )
        await onJunkResults?(junkResult)
        PeachLog("115 常规扫描垃圾识别：目录=\(junkResult.directoryCount) 文件=\(junkResult.fileCount) 候选=\(junkResult.candidates.count) 部分结果=\(junkResult.isPartial)")
        let failedSuffix = failedDirectories > 0 ? " · 失败目录 \(failedDirectories) 个" : ""
        let modeText = incrementalMode ? "增量模式 · 跳过旧目录 \(incrementalSkippedCount) 个" : "全量模式"
        let summaryText = incrementalMode
            ? "扫描完成（增量）· 跳过旧目录 \(incrementalSkippedCount) 个 · 新增目录 \(max(0, knownFolderKeys.count - initialPending.count)) 个 · 视频 \(finalized.count) 条 · 垃圾候选 \(junkResult.candidates.count) 个\(failedSuffix)"
            : "扫描完成 · 已发现目录 \(knownFolderKeys.count) 个 · 视频 \(finalized.count) 条 · 垃圾候选 \(junkResult.candidates.count) 个\(failedSuffix)"
        PeachLog("115 扫描完成[\(modeText)]：本次处理目录 \(directoriesProcessed) 个（跳过断点 \(directoriesSkipped)，失败跳过 \(failedDirectories)），页 \(totalPages) 页，快照/结果 \(finalized.count) 条，产物齐全 \(finalized.filter(\.scanArtifactsComplete).count) 条")
        emit(PeachScanUpdate(
            found: finalized.count,
            directoriesProcessed: directoriesProcessed,
            directoriesQueued: 0,
            pages: totalPages,
            current: summaryText,
            directoriesDiscovered: max(knownFolderKeys.count, 1),
            junkCandidateCount: junkResult.candidates.count,
            junkScanCompleted: true
        ))
        return finalized
    }

    private func finalizeRecordList(
        _ list: [PeachMediaRecord],
        namesByDirectory: [String: Set<String>],
        foldersByDirectory: [String: [CloudFolder]],
        config: PeachArtifactConfig
    ) -> [PeachMediaRecord] {
        // 同一目录通常有上千个视频共享同一份文件名集合：先把文件清单预处理成索引并缓存，
        // 避免每条记录都重新遍历整目录（3000 条同目录时由 O(N²) 降为 O(N)）。
        var baseIndexCache: [String: ArtifactNameIndex] = [:]
        var folderMatchCache: [String: [CloudFolder]] = [:]
        return list.map { record in
            var updated = record
            if updated.isSTRMIndexOnly { return updated }
            let key = "\(updated.accountID)|\(updated.directoryIdentifier)"
            guard let baseNames = namesByDirectory[key] else {
                updated.scanArtifactsComplete = false
                return updated
            }
            let code = PeachFilenameCodeRules.code(fromFileName: updated.name)
            guard !code.isEmpty else {
                updated.scanArtifactsComplete = false
                return updated
            }
            let codeLower = code.lowercased()
            // 与 5.1 artifactNamesForRecord 同口径：同番号子目录里的 NFO/封面/剧照也算本片产物。
            let folders: [CloudFolder]
            if let cached = folderMatchCache[key] {
                folders = cached
            } else {
                let loaded = foldersByDirectory[key] ?? []
                folderMatchCache[key] = loaded
                folders = loaded
            }
            var hasMatchingFolder = false
            var mergedNames = baseNames
            if !folders.isEmpty {
                for folder in folders where folder.name.lowercased().contains(codeLower) {
                    hasMatchingFolder = true
                    mergedNames.formUnion(namesByDirectory["\(updated.accountID)|\(folder.id)"] ?? [])
                }
            }
            if hasMatchingFolder {
                updated.scanArtifactsComplete = ArtifactNameIndex(names: mergedNames).complete(
                    code: code,
                    videoFileName: updated.name,
                    config: config
                )
            } else {
                let index: ArtifactNameIndex
                if let cached = baseIndexCache[key] {
                    index = cached
                } else {
                    let built = ArtifactNameIndex(names: baseNames)
                    baseIndexCache[key] = built
                    index = built
                }
                updated.scanArtifactsComplete = index.complete(
                    code: code,
                    videoFileName: updated.name,
                    config: config
                )
            }
            return updated
        }
    }

    /// 目录级产物名索引：nfo / 图片干名 / 剧照番号集合都只解析一次。
    private struct ArtifactNameIndex {
        let nfoStems: Set<String>
        let nfoCompactStems: [String]
        let plainImageStems: Set<String>     // jpg/jpeg，可能因当前番号被判成剧照而不算封面
        let nonStillImageStems: Set<String>  // png/webp，永远不参与剧照正则
        let stillCodes: Set<String>

        init(names: Set<String>) {
            var nfoStems = Set<String>()
            var nfoCompactStems: [String] = []
            var plainImageStems = Set<String>()
            var nonStillImageStems = Set<String>()
            var stillCodes = Set<String>()
            for name in names {
                let lower = name.lowercased()
                let ext = (lower as NSString).pathExtension
                let stem = (lower as NSString).deletingPathExtension
                if ext == "nfo" {
                    nfoStems.insert(stem)
                    nfoCompactStems.append(stem.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: ""))
                } else if ext == "jpg" || ext == "jpeg" || ext == "png" || ext == "webp" {
                    if ext == "png" || ext == "webp" {
                        nonStillImageStems.insert(stem)
                    } else {
                        plainImageStems.insert(stem)
                        if let dash = stem.lastIndex(of: "-") {
                            let tail = stem[stem.index(after: dash)...]
                            if !tail.isEmpty && tail.allSatisfy({ $0.isASCII && $0.isNumber }) {
                                stillCodes.insert(String(stem[..<dash]))
                            }
                        }
                    }
                }
            }
            self.nfoStems = nfoStems
            self.nfoCompactStems = nfoCompactStems
            self.plainImageStems = plainImageStems
            self.nonStillImageStems = nonStillImageStems
            self.stillCodes = stillCodes
        }

        func complete(code: String, videoFileName: String, config: PeachArtifactConfig) -> Bool {
            let codeLower = code.lowercased()
            let compactCode = PeachFilenameCodeRules.compactForMatching(code).lowercased()
            let videoStem = ((videoFileName as NSString).deletingPathExtension).lowercased()
            var hasNFO = nfoStems.contains(codeLower) || nfoStems.contains(videoStem) || nfoStems.contains("movie")
            if !hasNFO && !compactCode.isEmpty {
                hasNFO = nfoCompactStems.contains { $0.contains(compactCode) }
            }
            if !hasNFO { return false }
            let hasStill = stillCodes.contains(codeLower)
            if config.scrapeStill && !hasStill { return false }
            var hasPoster = false
            let candidates = [codeLower, videoStem, "poster", "folder", "cover"]
            let codeStillPrefix = codeLower + "-"
            for candidate in candidates {
                guard plainImageStems.contains(candidate) || nonStillImageStems.contains(candidate) else { continue }
                // 与旧逻辑一致：jpg/jpeg 若先被当前番号的剧照规则命中，会 continue，不再当封面。
                if plainImageStems.contains(candidate), candidate.hasPrefix(codeStillPrefix) {
                    let tail = String(candidate.dropFirst(codeStillPrefix.count))
                    if !tail.isEmpty && tail.allSatisfy({ $0.isASCII && $0.isNumber }) { continue }
                }
                hasPoster = true
                break
            }
            if config.scrapePoster && !hasPoster { return false }
            return true
        }
    }

    private nonisolated func setCloudProgressFailure(_ progress: @escaping @Sendable (PeachScanUpdate) -> Void, found: Int, directoriesProcessed: Int, directoriesQueued: Int, pages: Int, current: String) {
        progress(PeachScanUpdate(
            found: found,
            directoriesProcessed: directoriesProcessed,
            directoriesQueued: max(directoriesQueued, directoriesProcessed),
            pages: pages,
            current: current
        ))
    }

    private struct CloudDir: Codable, Sendable {
        let accountID: String
        let cid: String
        let relative: [String]
        let mountName: String
        let depth: Int
        var retryCount: Int = 0
        /// 上一轮失败、标记载入续扫队列的目录；重试成功后把 failedDirectories 计数减回去。
        var deferredFailure: Bool? = nil
    }

    /// 在独立子任务中一次拉完某目录的全部分页；返回结果交给扫描 actor 串行应用，
/// 从而允许最多 2 个目录同时在途（真正的并发上限由 Peach115RateGate 限速状态机控制）。
    private func fetchAllDirectoryEntries(cid: String, limit: Int, accountID: String, allowTransientRetry: Bool) async -> CloudDirectoryFetchOutcome {
        var offset = 0
        var pageCount = 0
        var totalCount = 0
        var entries: [Peach115Entry] = []
        do {
            while true {
                try Task.checkCancellation()
                let page = try await fetchPageWithRetry(
                    cid: cid,
                    offset: offset,
                    limit: limit,
                    accountID: accountID,
                    directoryLabel: cid,
                    allowTransientRetry: allowTransientRetry
                )
                pageCount += 1
                totalCount = page.totalCount
                entries.append(contentsOf: page.entries)
                let received = max(0, page.receivedCount)
                offset += received
                if received <= 0 || offset >= page.totalCount { break }
                await Task.yield()
            }
            return CloudDirectoryFetchOutcome(entries: entries, pageCount: pageCount, totalCount: totalCount, error: nil)
        } catch let error as PeachError {
            if error.isCancellation || Task.isCancelled {
                return CloudDirectoryFetchOutcome(entries: [], pageCount: pageCount, totalCount: totalCount, error: .cancelled)
            }
            return CloudDirectoryFetchOutcome(entries: [], pageCount: pageCount, totalCount: totalCount, error: error)
        } catch is CancellationError {
            return CloudDirectoryFetchOutcome(entries: [], pageCount: pageCount, totalCount: totalCount, error: .cancelled)
        } catch {
            return CloudDirectoryFetchOutcome(entries: [], pageCount: pageCount, totalCount: totalCount, error: .message(error.localizedDescription))
        }
    }

    private func fetchPageWithRetry(cid: String, offset: Int, limit: Int, accountID: String, directoryLabel: String, allowTransientRetry: Bool = true) async throws -> Peach115BrowsePage {
        var transientAttempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await client.browseDirectory(cid: cid, offset: offset, limit: limit, accountID: accountID)
            } catch let error as PeachError {
                if error.isCancellation { throw error }
                if case .auth = error { throw error }
                // 403/405/429 立即停止扫描并保存断点，由外层统一冷却；绝不在原地长时间自动重试。
                if case .network(let status, _) = error, status == 403 || status == 405 || status == 429 { throw error }
                if Self.isTransient(error), transientAttempt < 2 {
                    let delay = min(20.0, 5.0 * pow(2.0, Double(transientAttempt)))
                    transientAttempt += 1
                    if !allowTransientRetry {
                        // 子目录单次超时直接交给外层：延后到队尾重试，避免 8+5+8+10+8 秒把整个扫描拖死在同一个目录。
                        throw error
                    }
                    PeachLog("115 扫描瞬时错误重试 \(directoryLabel) cid=\(cid) offset=\(offset) 第\(transientAttempt)次 等待\(Int(delay))s error=\(error.localizedDescription)")
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw error
            }
        }
    }

    private nonisolated static func isTransient(_ error: PeachError) -> Bool {
        let text = error.localizedDescription
        if text.contains("已断开") || text.contains("未连接") || text.lowercased().contains("offline") { return false }
        return text.contains("超时") || text.contains("网络请求失败") || text.contains("连接")
    }

    // MARK: - 产物齐全判定（NFO 刮削侧恒为必需；字幕不参与齐全判定）

    public static func artifactsComplete(names: Set<String>, code: String, videoFileName: String, config: PeachArtifactConfig) -> Bool {
        ArtifactNameIndex(names: names).complete(code: code, videoFileName: videoFileName, config: config)
    }

    public static func classification(for name: String, code: String, videoFileName: String) -> PeachArtifactKind? {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        let stem = (lower as NSString).deletingPathExtension
        let codeLower = code.lowercased()
        let videoStem = ((videoFileName as NSString).deletingPathExtension).lowercased()
        if ext == "nfo" {
            let compactStem = stem.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
            let compactCode = PeachFilenameCodeRules.compactForMatching(code).lowercased()
            if stem == codeLower || stem == videoStem || compactStem.contains(compactCode) || stem == "movie" { return .nfo }
            return nil
        }
        if ["srt", "ass", "ssa", "vtt"].contains(ext) {
            if stem == codeLower || stem == videoStem || stem.hasPrefix(codeLower + ".") || stem.hasPrefix(codeLower + "-") { return .subtitle }
            return nil
        }
        if ["jpg", "jpeg", "png", "webp"].contains(ext) {
            if stem == codeLower || stem == videoStem || stem == "poster" || stem == "folder" || stem == "cover" { return .poster }
            if stem.hasPrefix(codeLower + "-") {
                let tail = String(stem.dropFirst(codeLower.count + 1))
                if !tail.isEmpty && tail.allSatisfy({ $0.isNumber }) { return .still }
            }
        }
        return nil
    }
}
