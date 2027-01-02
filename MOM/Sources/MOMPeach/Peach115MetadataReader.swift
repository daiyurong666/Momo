import Foundation

/// 115 远端已有产物读取器（对齐 5.1 Peach115MetadataReader）：
/// 列目录缓存、同番号子目录合并、NFO/封面/剧照齐全判定、批量取链下载、本地已完成产物直读。
/// 在线读取路径 onlineMetadataFrom115 只把 NFO 下载到内存解析元数据，封面/剧照登记为 mom115:// 在线地址，
/// 由 Peach115OnlineArtifactLoader 按需取链预览，不落盘；旧 metadataFrom115 仅保留兼容。
/// 取消、登录失效、115 限流/冷却一律向上抛，不伪装成“没找到产物”去回退在线刮削。
public final class Peach115MetadataReader: @unchecked Sendable {
    public static let shared = Peach115MetadataReader()
    private let lock = PeachLock()
    private var filesByDirectory: [String: [Peach115Entry]] = [:]
    private var foldersByDirectory: [String: [Peach115Entry]] = [:]

    private init() {}

    public func code(for record: PeachMediaRecord) -> String {
        let safe = PeachScrapeArtifacts.shared.safeCode(PeachFilenameCodeRules.code(fromFileName: record.name))
        return safe
    }

    public func clearCache() {
        lock.lock()
        filesByDirectory.removeAll()
        foldersByDirectory.removeAll()
        lock.unlock()
    }

    /// 注入最近一次扫描持久化的目录条目快照（key = "accountID|directoryID"）。
    /// 扫描判定产物齐全的条目在 candidateFiles() 中直接命中本缓存，按快照 pickcode 下载 NFO/封面/剧照，
    /// 不再对 115 发起列目录请求；快照缺该目录时仍走原 fetchDirectory 网络回退。
    /// 每次刮削启动都以最新扫描快照覆盖同 key 缓存，避免同一会话内重新扫描后仍用旧条目。
    @discardableResult
    public func seedDirectorySnapshots(_ entriesByDirectory: [String: [Peach115Entry]]) -> Int {
        guard !entriesByDirectory.isEmpty else { return 0 }
        var seeded = 0
        lock.lock()
        for (key, entries) in entriesByDirectory {
            filesByDirectory[key] = entries.filter { !$0.isDirectory }
            foldersByDirectory[key] = entries.filter { $0.isDirectory }
            seeded += 1
        }
        lock.unlock()
        return seeded
    }

    private func cacheKey(accountID: String, directoryID: String) -> String { "\(accountID)|\(directoryID)" }

    private static func shouldPropagate(_ error: Error) -> Bool {
        if Task.isCancelled { return true }
        if Peach115RateGate.shared.downurlCooldownRemaining > 0 { return true }
        guard let peach = error as? PeachError else { return false }
        if peach.isCancellation || peach.isAuth { return true }
        if case .network(let status, _) = peach, status == 405 || status == 429 { return true }
        let text = peach.localizedDescription
        return text.contains("冷却") || text.contains("风控") || text.contains("频率限制") || text.contains("频繁") || text.contains("登录")
    }

    /// 分页拉全一个目录的文件与子文件夹（对齐 5.1 cachedFilesForDirectory：最多 40 页，按 receivedCount 推进 offset）。
    /// 普通网络错误返回 nil；取消/认证/限流错误向上抛。
    private func fetchDirectory(accountID: String, directoryID: String, useCache: Bool) async throws -> (files: [Peach115Entry], folders: [Peach115Entry])? {
        guard !accountID.isEmpty, !directoryID.isEmpty else { return nil }
        let key = cacheKey(accountID: accountID, directoryID: directoryID)
        if useCache {
            lock.lock()
            if let cached = filesByDirectory[key] {
                let folders = foldersByDirectory[key] ?? []
                lock.unlock()
                return (cached, folders)
            }
            lock.unlock()
        }
        var all: [Peach115Entry] = []
        var folders: [Peach115Entry] = []
        var offset = 0
        var total = Int.max
        let limit = 1000
        do {
            for pageIndex in 0..<40 {
                try Task.checkCancellation()
                let page = try await Peach115Client.shared.browseDirectory(cid: directoryID, offset: offset, limit: limit, accountID: accountID)
                try Task.checkCancellation()
                if page.totalCount > 0 { total = page.totalCount }
                for entry in page.entries {
                    if entry.isDirectory { folders.append(entry) } else { all.append(entry) }
                }
                let received = max(0, page.receivedCount)
                if received <= 0 { break }
                offset += received
                if offset >= total { break }
                if pageIndex == 39 { PeachLog("115 目录列举达到 40 页上限 cid=\(directoryID) offset=\(offset) total=\(total)") }
            }
        } catch {
            if Self.shouldPropagate(error) {
                throw (error as? PeachError) ?? PeachError.cancelled
            }
            PeachLog("115 读取目录失败 account=\(accountID) cid=\(directoryID) error=\(error.localizedDescription)")
            return nil
        }
        lock.lock()
        filesByDirectory[key] = all
        foldersByDirectory[key] = folders
        lock.unlock()
        PeachLog("115 目录缓存完成 cid=\(directoryID) 文件=\(all.count) 文件夹=\(folders.count) 总数=\(total)")
        return (all, folders)
    }

    public func listDirectory(accountID: String, directoryID: String, useCache: Bool = true) async throws -> [Peach115Entry]? {
        try await fetchDirectory(accountID: accountID, directoryID: directoryID, useCache: useCache)?.files
    }

    /// 该 record 可见的远端文件：所在目录（分页拉全） + 名字含番号的一层子文件夹（对齐 5.1，不截断候选数量）。
    public func candidateFiles(for record: PeachMediaRecord, code: String, useCache: Bool = true) async throws -> [Peach115Entry]? {
        try Task.checkCancellation()
        guard let parent = try await fetchDirectory(accountID: record.accountID, directoryID: record.directoryIdentifier, useCache: useCache) else { return nil }
        var candidates = parent.files
        let codeLower = code.lowercased()
        let dirs = parent.folders.filter { $0.name.lowercased().contains(codeLower) }
        for folder in dirs {
            try Task.checkCancellation()
            do {
                if let child = try await fetchDirectory(accountID: record.accountID, directoryID: folder.entryID, useCache: useCache) {
                    candidates.append(contentsOf: child.files)
                } else {
                    PeachLog("115 候选子目录列举失败 code=\(code) folder=\(folder.name) cid=\(folder.entryID)")
                }
            } catch {
                if Self.shouldPropagate(error) { throw error }
                PeachLog("115 候选子目录列举失败 code=\(code) folder=\(folder.name) cid=\(folder.entryID)")
            }
        }
        return candidates
    }

    public struct RemoteArtifactState: Sendable {
        public var known: Bool
        public var complete: Bool
        public var missing: [String]
        public var code: String
        public var files: [Peach115Entry]
    }

    public func artifactState(for record: PeachMediaRecord, config: PeachArtifactConfig, useCache: Bool = true) async throws -> RemoteArtifactState {
        guard record.source == .cloud115, !record.directoryIdentifier.isEmpty else {
            return RemoteArtifactState(known: false, complete: false, missing: ["非 115 挂载目录，无法判定三件套"], code: "", files: [])
        }
        let code = self.code(for: record)
        guard !code.isEmpty else {
            return RemoteArtifactState(known: false, complete: false, missing: ["未能确定番号，无法判定三件套"], code: "", files: [])
        }
        guard let candidates = try await candidateFiles(for: record, code: code, useCache: useCache) else {
            return RemoteArtifactState(known: false, complete: false, missing: ["\(code)：目录列举失败，无法判定三件套"], code: code, files: [])
        }
        var hasNFO = false, hasPoster = false, hasStill = false
        for file in candidates {
            switch PeachMediaScanner.classification(for: file.name, code: code, videoFileName: record.name) {
            case .nfo: hasNFO = true
            case .poster: hasPoster = true
            case .still: hasStill = true
            default: break
            }
        }
        var missing: [String] = []
        if config.uploadNFO && !hasNFO { missing.append("\(code)：NFO") }
        if config.uploadPoster && !hasPoster { missing.append("\(code)：封面") }
        if config.uploadStill && !hasStill { missing.append("\(code)：剧照") }
        return RemoteArtifactState(known: true, complete: missing.isEmpty, missing: missing, code: code, files: candidates)
    }

    /// 对齐 5.1 remoteScrapeArtifactsCompleteForRecord：按「刮削配置」判定远端是否齐全（NFO 恒必需）。
    public func remoteArtifactsComplete(for record: PeachMediaRecord, config: PeachArtifactConfig) async throws -> Bool {
        guard record.source == .cloud115, !record.directoryIdentifier.isEmpty else { return false }
        let code = self.code(for: record)
        guard !code.isEmpty else { return false }
        guard let candidates = try await candidateFiles(for: record, code: code, useCache: true) else { return false }
        let names = Set(candidates.map(\.name))
        return PeachMediaScanner.artifactsComplete(names: names, code: code, videoFileName: record.name, config: config)
    }

    /// 单条入库/刮削在线读取结果：由 hydrateOnlineRecords 按批返回并保留输入顺序。
    public struct OnlineHydrationOutcome: Sendable {
        public var record: PeachMediaRecord
        public var metadata: PeachMediaMetadata?
        public var errorMessage: String

        public init(record: PeachMediaRecord, metadata: PeachMediaMetadata?, errorMessage: String) {
            self.record = record
            self.metadata = metadata
            self.errorMessage = errorMessage
        }
    }

    private struct OnlineArtifactPlan {
        let record: PeachMediaRecord
        let code: String
        let selection: Peach115RemoteArtifactSelection
    }

    /// 批量取链后并发下载（入库批量 NFO 24 路、单条读取按需 1 路）；
    /// 批量响应缺项时默认仅对缺失文件回退单文件取链；批量入库读取传 singleFallback=false，
    /// 避免批量取链失败时又对 40 条逐个 downurl，把 115 限速门重新打满。
    /// 取消/认证/限流向上抛。
    private func downloadEntries(_ entries: [Peach115Entry], accountID: String, singleFallback: Bool = true) async throws -> [String: Data] {
        guard !entries.isEmpty else { return [:] }
        let client = Peach115Client.shared
        let pickCodes = entries.map { $0.pickCode.isEmpty ? $0.entryID : $0.pickCode }
        let fileIDs = entries.map { $0.fileID.isEmpty ? $0.entryID : $0.fileID }
        var sourceMap: [String: [Peach115PlaybackSource]] = [:]
        do {
            sourceMap = try await client.resolvePlaybackSources(pickCodes: pickCodes, fileIDs: fileIDs, accountID: accountID)
        } catch {
            if Self.shouldPropagate(error) { throw (error as? PeachError) ?? PeachError.cancelled }
            let fallbackNote = singleFallback ? "逐个回退" : "保留待读不逐条重试"
            PeachLog("115 批量 downurl 失败（\(fallbackNote)）count=\(entries.count) error=\(error.localizedDescription)")
        }
        return try await withThrowingTaskGroup(of: (String, Data?).self, returning: [String: Data].self) { group in
            let concurrency = Peach115DownurlBatchPlanner.importNFODownloadConcurrency
            var nextIndex = 0
            var active = 0
            func addTask(_ entry: Peach115Entry) {
                group.addTask { [self] in
                    try await self.downloadEntry(
                        entry,
                        sourceMap: sourceMap,
                        accountID: accountID,
                        client: client,
                        singleFallback: singleFallback
                    )
                }
            }
            let initial = min(concurrency, entries.count)
            while nextIndex < initial {
                let entry = entries[nextIndex]
                nextIndex += 1
                active += 1
                addTask(entry)
            }
            var downloaded: [String: Data] = [:]
            while active > 0 {
                // 不在 onCancel 里跨栈帧操作 TaskGroup（会触发 Swift 并发运行时崩溃）；父取消自动传播。
                guard let (entryID, data) = try await group.next() else { break }
                active -= 1
                try Task.checkCancellation()
                if let data, !data.isEmpty { downloaded[entryID] = data }
                if nextIndex < entries.count {
                    let entry = entries[nextIndex]
                    nextIndex += 1
                    active += 1
                    addTask(entry)
                }
            }
            return downloaded
        }
    }

    private func downloadEntry(_ entry: Peach115Entry, sourceMap: [String: [Peach115PlaybackSource]], accountID: String, client: Peach115Client, singleFallback: Bool) async throws -> (String, Data?) {
        try Task.checkCancellation()
        let pick = entry.pickCode.isEmpty ? entry.entryID : entry.pickCode
        let key = entry.fileID.isEmpty ? pick : entry.fileID
        if let source = sourceMap[key]?.first ?? sourceMap[pick]?.first {
            do {
                let data = try await client.downloadData(urlString: source.urlString, headers: source.headers, timeout: 30, maxBytes: 20 * 1024 * 1024)
                try Task.checkCancellation()
                if !data.isEmpty { return (entry.id, data) }
            } catch {
                if Self.shouldPropagate(error) { throw (error as? PeachError) ?? PeachError.cancelled }
                if Task.isCancelled { throw PeachError.cancelled }
            }
        }
        // 批量入库读取关闭逐文件回退，避免批量取链失败或个别 pickcode 失效时又对 40 条逐个 downurl，
        // 把 0.7/s 的 115 限速槽重新打满；缺失项保留待读，下次重试。
        guard singleFallback else { return (entry.id, nil) }
        let fallback = try await downloadFile(entry, accountID: accountID)
        return (entry.id, fallback)
    }

    public func downloadFile(_ entry: Peach115Entry, accountID: String) async throws -> Data? {
        try Task.checkCancellation()
        let pick = entry.pickCode.isEmpty ? entry.entryID : entry.pickCode
        guard !pick.isEmpty else { return nil }
        for attempt in 0..<3 {
            try Task.checkCancellation()
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
            do {
                let sources = try await Peach115Client.shared.resolvePlaybackSources(pickCode: pick, accountID: accountID, fallbackCookie: "")
                try Task.checkCancellation()
                guard let source = sources.first else { continue }
                let data = try await Peach115Client.shared.downloadData(urlString: source.urlString, headers: source.headers, timeout: 30, maxBytes: 20 * 1024 * 1024)
                try Task.checkCancellation()
                if !data.isEmpty { return data }
            } catch {
                if Self.shouldPropagate(error) { throw (error as? PeachError) ?? PeachError.cancelled }
                if Task.isCancelled { throw PeachError.cancelled }
                continue
            }
        }
        return nil
    }

    // MARK: - 本地已有产物

    public func localBundle(for record: PeachMediaRecord, config: PeachArtifactConfig) -> PeachArtifactBundle? {
        let code = self.code(for: record)
        guard !code.isEmpty else { return nil }
        let directory = PeachScrapeArtifacts.shared.artifactsDirectory(forCode: code)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path), !names.isEmpty else { return nil }
        let set = Set(names)
        guard PeachMediaScanner.artifactsComplete(names: set, code: code, videoFileName: record.name, config: config) else { return nil }
        var files: [PeachArtifactFile] = []
        for name in names.sorted() {
            guard let kind = PeachMediaScanner.classification(for: name, code: code, videoFileName: record.name) else { continue }
            if kind == .subtitle { continue }
            files.append(PeachArtifactFile(name: name, path: directory.appendingPathComponent(name).path, kind: kind))
        }
        guard !files.isEmpty else { return nil }
        return PeachArtifactBundle(code: code, directoryPath: directory.path, files: files)
    }

    /// 对齐 5.1 metadataFromLocalArtifactsForRecord：先按刮削配置判定本地齐全（缺 NFO 或所需封面/剧照不命中），再读 NFO。
    public func metadataFromLocalArtifacts(for record: PeachMediaRecord, config: PeachArtifactConfig = PeachArtifactConfig()) -> PeachMediaMetadata? {
        let code = self.code(for: record)
        guard !code.isEmpty else { return nil }
        let directory = PeachScrapeArtifacts.shared.artifactsDirectory(forCode: code)
        guard let localNames = try? FileManager.default.contentsOfDirectory(atPath: directory.path), !localNames.isEmpty else { return nil }
        guard PeachMediaScanner.artifactsComplete(names: Set(localNames), code: code, videoFileName: record.name, config: config) else { return nil }
        let nfoURL = directory.appendingPathComponent("\(code).nfo")
        guard let data = try? Data(contentsOf: nfoURL), !data.isEmpty else { return nil }
        guard let parsed = try? PeachNFOParser.parse(data: data, fallbackCode: code), !parsed.title.isEmpty else { return nil }
        var metadata = parsed
        let declared = parsed.normalizedNumber
        if !declared.isEmpty && !PeachCodeMatcher.same(declared, code) { return nil }
        metadata.normalizedNumber = code
        metadata.sourceName = "本地已有刮削产物"
        metadata.confidence = 1.0
        var stillIndex = 0
        if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in names.sorted() {
                guard let kind = PeachMediaScanner.classification(for: name, code: code, videoFileName: record.name) else { continue }
                let url = directory.appendingPathComponent(name)
                if kind == .poster, metadata.localPosterURLString.isEmpty {
                    metadata.localPosterURLString = url.absoluteString
                } else if kind == .still {
                    stillIndex += 1
                    if !metadata.artworkURLStrings.contains(url.absoluteString) { metadata.artworkURLStrings.append(url.absoluteString) }
                }
            }
        }
        PeachLog("读取本地已刮削产物 code=\(code) stills=\(stillIndex)")
        return metadata
    }

    // MARK: - 远端 NFO / 封面 / 剧照读取

    /// 对齐 5.1 metadataFrom115ForRecord：
    /// 先按「刮削配置」判定远端 NFO/封面/剧照齐全；不齐返回 nil 交由在线刮削补齐；
    /// 齐全后下载 NFO + 封面（按配置）+ 最多 5 张剧照，校验 NFO 自报番号后落盘并返回元数据。
    /// 取消、认证失效、115 限流/冷却向上抛，交给流水线停止或报错，不再假装修复。
    public func metadataFrom115(for record: PeachMediaRecord, config: PeachArtifactConfig) async throws -> PeachMediaMetadata? {
        try Task.checkCancellation()
        guard record.source == .cloud115, !record.directoryIdentifier.isEmpty else { return nil }
        let code = self.code(for: record)
        guard !code.isEmpty else { return nil }
        guard let files = try await candidateFiles(for: record, code: code, useCache: true) else {
            PeachLog("115 已有产物读取：目录列举失败 code=\(code)，回退在线刮削")
            return nil
        }
        let names = Set(files.map(\.name))
        guard PeachMediaScanner.artifactsComplete(names: names, code: code, videoFileName: record.name, config: config) else {
            PeachLog("115 刮削产物不齐全 code=\(code)，交由在线刮削补齐")
            return nil
        }
        let nfo = files.first { PeachMediaScanner.classification(for: $0.name, code: code, videoFileName: record.name) == .nfo }
        guard let nfo else { return nil }
        let poster = files.first { PeachMediaScanner.classification(for: $0.name, code: code, videoFileName: record.name) == .poster }
        if config.scrapePoster && poster == nil { return nil }
        let stillFiles = files
            .filter { PeachMediaScanner.classification(for: $0.name, code: code, videoFileName: record.name) == .still }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var needed: [Peach115Entry] = [nfo]
        if let poster { needed.append(poster) }
        if config.scrapeStill { needed.append(contentsOf: stillFiles.prefix(5)) }
        let downloaded = try await downloadEntries(needed, accountID: record.accountID)
        try Task.checkCancellation()
        guard let nfoData = downloaded[nfo.id], let parsed = try? PeachNFOParser.parse(data: nfoData, fallbackCode: code), !parsed.title.isEmpty else {
            PeachLog("115 已有产物读取：NFO 下载或解析失败 code=\(code)")
            return nil
        }
        let declared = parsed.normalizedNumber
        if !declared.isEmpty && !PeachCodeMatcher.same(declared, code) {
            PeachLog("115 已有产物读取：NFO 自报番号 \(declared) 与文件名 \(code) 不一致，不采用")
            return nil
        }
        let posterData: Data? = poster.flatMap { downloaded[$0.id] }
        if config.scrapePoster && (posterData?.isEmpty ?? true) {
            PeachLog("115 已有产物读取：封面下载不完整 code=\(code)，不入库不落盘")
            return nil
        }
        let stillData: [Data] = config.scrapeStill ? stillFiles.prefix(5).compactMap { downloaded[$0.id] }.filter { !$0.isEmpty } : []
        var metadata = parsed
        metadata.normalizedNumber = code
        metadata.sourceName = "115 已有刮削产物"
        metadata.confidence = 1.0
        let bundle: PeachArtifactBundle
        do {
            bundle = try PeachScrapeArtifacts.shared.writeRemoteArtifacts(code: code, nfoData: nfoData, posterData: posterData, stillData: stillData, config: config)
        } catch {
            PeachLog("115 已有产物读取：远端产物落盘失败 code=\(code) error=\(error.localizedDescription)")
            return nil
        }
        let missing = PeachScrapeArtifacts.shared.missingRequiredArtifactLabels(bundle: bundle, config: config)
        guard missing.isEmpty else {
            PeachLog("115 已有产物读取：落盘后仍缺 \(missing.joined(separator: "/")) code=\(code)，不入库")
            return nil
        }
        for file in bundle.files {
            if file.kind == .poster { metadata.localPosterURLString = URL(fileURLWithPath: file.path).absoluteString }
            if file.kind == .still {
                let urlString = URL(fileURLWithPath: file.path).absoluteString
                if !metadata.artworkURLStrings.contains(urlString) { metadata.artworkURLStrings.append(urlString) }
            }
        }
        PeachLog("115 已有刮削产物读取成功 code=\(code) poster=\(config.scrapePoster ? "true" : "off") stills=\(stillData.count)")
        return metadata
    }


    /// 115 已有产物的在线入库读取：
    /// 只下载体积很小的 NFO 到内存解析出元数据（标题/番号/演员等落本地媒体库 JSON），
    /// 封面与最多 5 张剧照不下载、不写 artifacts 目录，只登记 mom115://file?pick=... 在线地址；
    /// 列表/详情/封面裁剪复用 Peach115OnlineArtifactLoader 在线取链与内存缓存，行为对齐 JAV 在线封面/剧照。
    /// 返回 nil 表示产物不齐或 NFO 无效，由调用方回退在线刮削或保留待读取。
    public func onlineMetadataFrom115(for record: PeachMediaRecord, config: PeachArtifactConfig) async throws -> PeachMediaMetadata? {
        try Task.checkCancellation()
        guard record.source == .cloud115, !record.directoryIdentifier.isEmpty else { return nil }
        let code = self.code(for: record)
        guard !code.isEmpty else { return nil }
        guard let files = try await candidateFiles(for: record, code: code, useCache: true) else {
            PeachLog("115 已有产物在线读取：目录列举失败 code=\(code)，回退在线刮削")
            return nil
        }
        guard let selected = Peach115OnlineArtifactSelection.select(
            candidates: files,
            code: code,
            videoFileName: record.name,
            config: config
        ) else {
            PeachLog("115 已有产物在线读取：产物不齐全 code=\(code)，回退在线刮削")
            return nil
        }
        let downloaded = try await downloadEntries([selected.nfo], accountID: record.accountID)
        try Task.checkCancellation()
        guard let nfoData = downloaded[selected.nfo.id], !nfoData.isEmpty else {
            PeachLog("115 已有产物在线读取：NFO 下载或解析失败 code=\(code)")
            return nil
        }
        return onlineMetadata(from: nfoData, code: code, selected: selected, accountID: record.accountID, config: config)
    }

    /// 单条 NFO 内存解析为在线元数据（不落盘）；批次读取与单条读取共用同一番号校验与在线地址登记口径。
    private func onlineMetadata(from nfoData: Data, code: String, selected: Peach115RemoteArtifactSelection, accountID: String, config: PeachArtifactConfig) -> PeachMediaMetadata? {
        guard !nfoData.isEmpty,
              let parsed = try? PeachNFOParser.parse(data: nfoData, fallbackCode: code), !parsed.title.isEmpty else {
            PeachLog("115 已有产物在线读取：NFO 下载或解析失败 code=\(code)")
            return nil
        }
        let declared = parsed.normalizedNumber
        if !declared.isEmpty && !PeachCodeMatcher.same(declared, code) {
            PeachLog("115 已有产物在线读取：NFO 自报番号 \(declared) 与文件名 \(code) 不一致，不采用")
            return nil
        }
        var metadata = parsed
        metadata.normalizedNumber = code
        metadata.sourceName = "115 已有刮削产物（在线）"
        metadata.confidence = 1.0
        metadata.localPosterURLString = ""
        metadata.posterURLString = selected.onlinePosterURLString(accountID: accountID) ?? ""
        metadata.artworkURLStrings = config.scrapeStill ? selected.onlineStillURLStrings(accountID: accountID, limit: 5) : []
        PeachLog("115 已有刮削产物在线读取成功 code=\(code) nfo=内存解析 poster=\(metadata.posterURLString.isEmpty ? "off" : "在线") stills=\(metadata.artworkURLStrings.count)张在线（不下载到本地）")
        return metadata
    }

    /// 批量在线入库读取：一批至多 40 条记录合并成 1 次批量 downurl，NFO 16 路并发下载到内存解析；
    /// 封面/剧照仍只登记 mom115:// 在线地址，不下载、不落盘。取消/认证/限流/冷却错误向上抛，
    /// 普通单条失败以 outcome.errorMessage 返回，由流水线标记待读保留重试。
    public func hydrateOnlineRecords(_ records: [PeachMediaRecord], config: PeachArtifactConfig) async throws -> [OnlineHydrationOutcome] {
        try Task.checkCancellation()
        guard !records.isEmpty else { return [] }
        var outcomeByID: [String: OnlineHydrationOutcome] = [:]
        var plans: [OnlineArtifactPlan] = []
        for record in records {
            try Task.checkCancellation()
            guard record.source == .cloud115, !record.directoryIdentifier.isEmpty else {
                outcomeByID[record.id] = OnlineHydrationOutcome(record: record, metadata: nil, errorMessage: "当前条目不是 115 云端目录")
                continue
            }
            let code = self.code(for: record)
            guard !code.isEmpty else {
                outcomeByID[record.id] = OnlineHydrationOutcome(record: record, metadata: nil, errorMessage: "未能确定番号")
                continue
            }
            do {
                guard let files = try await candidateFiles(for: record, code: code, useCache: true) else {
                    outcomeByID[record.id] = OnlineHydrationOutcome(record: record, metadata: nil, errorMessage: "115 产物目录列举失败")
                    continue
                }
                guard let selected = Peach115OnlineArtifactSelection.select(
                    candidates: files,
                    code: code,
                    videoFileName: record.name,
                    config: config
                ) else {
                    outcomeByID[record.id] = OnlineHydrationOutcome(record: record, metadata: nil, errorMessage: "115 产物不齐全")
                    continue
                }
                plans.append(OnlineArtifactPlan(record: record, code: code, selection: selected))
            } catch {
                if Self.shouldPropagate(error) { throw (error as? PeachError) ?? PeachError.cancelled }
                outcomeByID[record.id] = OnlineHydrationOutcome(record: record, metadata: nil, errorMessage: error.localizedDescription)
            }
        }
        try Task.checkCancellation()
        var plansByAccount: [String: [OnlineArtifactPlan]] = [:]
        var accountOrder: [String] = []
        for plan in plans {
            if plansByAccount[plan.record.accountID] == nil { accountOrder.append(plan.record.accountID) }
            plansByAccount[plan.record.accountID, default: []].append(plan)
        }
        for accountID in accountOrder {
            let accountPlans = plansByAccount[accountID] ?? []
            for batch in Peach115DownurlBatchPlanner.chunk(accountPlans, maxCount: Peach115DownurlBatchPlanner.importNFOBatchSize) {
                try Task.checkCancellation()
                let nfoEntries = batch.map(\.selection.nfo)
                let downloaded: [String: Data]
                do {
                    downloaded = try await downloadEntries(nfoEntries, accountID: accountID, singleFallback: false)
                } catch {
                    if Self.shouldPropagate(error) { throw (error as? PeachError) ?? PeachError.cancelled }
                    PeachLog("115 批量 NFO 下载失败 batch=\(batch.count) error=\(error.localizedDescription)，本批保留待读")
                    for plan in batch {
                        outcomeByID[plan.record.id] = OnlineHydrationOutcome(record: plan.record, metadata: nil, errorMessage: error.localizedDescription)
                    }
                    continue
                }
                let resolvedCount = batch.filter { !(downloaded[$0.selection.nfo.id] ?? Data()).isEmpty }.count
                PeachLog("115 批量 NFO 下载完成 resolved=\(resolvedCount)/\(batch.count)（本批 1 次批量 downurl，NFO \(Peach115DownurlBatchPlanner.importNFODownloadConcurrency) 路并发内存解析）")
                for plan in batch {
                    guard let nfoData = downloaded[plan.selection.nfo.id], !nfoData.isEmpty else {
                        outcomeByID[plan.record.id] = OnlineHydrationOutcome(record: plan.record, metadata: nil, errorMessage: "115 NFO 未返回或为空")
                        continue
                    }
                    if let metadata = onlineMetadata(from: nfoData, code: plan.code, selected: plan.selection, accountID: accountID, config: config) {
                        outcomeByID[plan.record.id] = OnlineHydrationOutcome(record: plan.record, metadata: metadata, errorMessage: "")
                    } else {
                        outcomeByID[plan.record.id] = OnlineHydrationOutcome(record: plan.record, metadata: nil, errorMessage: "115 NFO 无法解析或番号不一致")
                    }
                }
            }
        }
        return records.map { record in
            outcomeByID[record.id] ?? OnlineHydrationOutcome(record: record, metadata: nil, errorMessage: "115 产物在线读取未完成")
        }
    }
}
