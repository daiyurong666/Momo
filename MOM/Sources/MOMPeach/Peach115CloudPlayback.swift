import Foundation

// MARK: - eD2k 链接解析（对齐 5.1 PeachED2KLink）

public struct Peach115ED2KLink: Equatable, Sendable {
    public let url: String
    public let md4: String
    public let displayName: String
    public let bytes: Int64
}

public enum PeachED2KLink {
    private static let hexCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF")

    /// 32 位纯十六进制视为 eD2k MD4 文件哈希，不能再按 BTIH Base32 解码。
    public static func isHash(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.count == 32
            && value.rangeOfCharacter(from: hexCharacters.inverted) == nil
    }

    /// 校验并归一 `ed2k://|file|<名称>|<字节数>|<32 位 MD4>|/`，可选 `h=` / `sources` 段保留。
    public static func parse(_ input: String) -> Peach115ED2KLink? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              text.lowercased().hasPrefix("ed2k://"),
              text.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n\u{0}")) == nil else {
            return nil
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        let parts = text.components(separatedBy: "|")
        guard parts.count >= 6, parts[1].lowercased() == "file" else { return nil }
        let rawHash = parts[4].trimmingCharacters(in: .whitespacesAndNewlines)
        guard isHash(rawHash) else { return nil }
        var normalized = text
        if !normalized.hasSuffix("|/") {
            normalized += normalized.hasSuffix("|") ? "/" : "|/"
        }
        let rawName = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = rawName.removingPercentEncoding ?? rawName
        let sizeText = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = max(0, Int64(sizeText) ?? 0)
        return Peach115ED2KLink(
            url: normalized,
            md4: rawHash.lowercased(),
            displayName: displayName,
            bytes: bytes
        )
    }

    public static func isED2KLink(_ input: String) -> Bool {
        parse(input) != nil
    }

    public static func normalizedLink(_ input: String) -> String? {
        parse(input)?.url
    }

    public static func hash(from link: String) -> String? {
        parse(link)?.md4
    }

    public static func displayName(from link: String) -> String {
        parse(link)?.displayName ?? ""
    }
}

// MARK: - 磁力 / eD2k 归一与优选

public enum Peach115CloudMagnet {
    private static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    private static let hexCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF")

    private static func isHex32(_ value: String) -> Bool {
        value.count == 32 && value.rangeOfCharacter(from: hexCharacters.inverted) == nil
    }

    public static func normalize(_ input: String) -> (magnet: String, infoHash: String)? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        guard text.lowercased().hasPrefix("magnet:"),
              text.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n\u{0}")) == nil,
              let mark = text.firstIndex(of: "?") else { return nil }
        let query = text[text.index(after: mark)...]
        var hash = ""
        for part in query.split(separator: "&", omittingEmptySubsequences: true) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let rawKey = String(part[..<eq])
            let key = rawKey.removingPercentEncoding ?? rawKey
            guard key.lowercased() == "xt" else { continue }
            let rawValue = String(part[part.index(after: eq)...])
            let value = rawValue.removingPercentEncoding ?? rawValue
            let lower = value.lowercased()
            guard lower.hasPrefix("urn:btih:") else { continue }
            let token = String(value.dropFirst("urn:btih:".count))
            if let normalized = normalizedBTIH(token), !normalized.isEmpty {
                hash = normalized
                break
            }
        }
        guard !hash.isEmpty else { return nil }
        return (text, hash)
    }

    /// 仅处理 BTIH：40 位十六进制或 32 位 Base32；不会把 32 位十六进制当 Base32。
    public static func normalizedBTIH(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count == 40, value.rangeOfCharacter(from: hexCharacters.inverted) == nil {
            return value.lowercased()
        }
        if value.count == 32 {
            let upper = value.uppercased()
            var buffer: UInt64 = 0
            var bits = 0
            var bytes: [UInt8] = []
            for char in upper {
                guard let index = base32Alphabet.firstIndex(of: char) else { return nil }
                buffer = (buffer << 5) | UInt64(index)
                bits += 5
                if bits >= 8 {
                    bits -= 8
                    bytes.append(UInt8((buffer >> bits) & 0xFF))
                }
            }
            guard bytes.count == 20 else { return nil }
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return nil
    }

    /// 任务列表 / 提交回执的哈希归一：
    /// - 32 位纯十六进制：eD2k MD4，原样保留小写；
    /// - 40 位十六进制：BTIH，原样小写；
    /// - 32 位 Base32：按 BTIH 解码为 40 位十六进制。
    public static func normalizedInfoHash(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isHex32(value) {
            return value.lowercased()
        }
        return normalizedBTIH(value)
    }

    public static func score(_ magnet: String) -> Int {
        let lower = magnet.lowercased()
        var name = lower
        if let range = lower.range(of: "dn=") {
            name = String(lower[range.upperBound...])
        }
        var score = 0
        if ["-c", "-uc", "中文", "字幕", "chs", "cht"].contains(where: { name.contains($0) }) {
            score += 40
        }
        if ["2160p", "4k", "1080p", "fhd"].contains(where: { name.contains($0) }) {
            score += 20
        } else if ["720p", "hd"].contains(where: { name.contains($0) }) {
            score += 8
        }
        return score
    }

    /// 解析链接标题：
    /// - 磁力取 `dn=` 参数并做 URL 解码（`+` 还原为空格）；
    /// - eD2k 取 `|file|<文件名>|` 段。
    public static func title(from link: String) -> String {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        if text.lowercased().hasPrefix("ed2k://") {
            return PeachED2KLink.parse(text)?.displayName ?? ""
        }
        if text.lowercased().hasPrefix("magnet:"), let mark = text.firstIndex(of: "?") {
            let query = text[text.index(after: mark)...]
            for part in query.split(separator: "&", omittingEmptySubsequences: true) {
                guard let eq = part.firstIndex(of: "=") else { continue }
                let rawKey = String(part[..<eq])
                let key = rawKey.removingPercentEncoding ?? rawKey
                guard key.lowercased() == "dn" else { continue }
                let rawValue = String(part[part.index(after: eq)...]).replacingOccurrences(of: "+", with: " ")
                return rawValue.removingPercentEncoding ?? rawValue
            }
        }
        return ""
    }

    /// JAV 115 云播选链标题优先级：
    /// 3 = 标题含 LTX（忽略大小写）；
    /// 2 = 标题含「无码」或「无码破解」（兼容繁体「無碼」）；
    /// 1 = 其它链接。
    /// LTX 永远优先于无码/无码破解，即使无码链接带字幕或更高分辨率。
    public static func titlePriority(_ title: String) -> Int {
        let lower = title.lowercased()
        if lower.contains("ltx") { return 3 }
        if lower.contains("无码") || lower.contains("無碼") || lower.contains("无码破解") || lower.contains("無碼破解") {
            return 2
        }
        return 1
    }

    public static func linkPriority(_ link: String) -> Int {
        titlePriority(title(from: link))
    }

    /// JavRanking 磁力资源区标签优先级：含 LTX 标签为 3；含无码/無碼/无码破解/無碼破解为 2；其余为 1。
    public static func tagPriority(_ tags: [String]) -> Int {
        let joined = tags.joined(separator: " ").lowercased()
        if joined.contains("ltx") { return 3 }
        if joined.contains("无码") || joined.contains("無碼") || joined.contains("破解") { return 2 }
        return 1
    }

    public static func combinedPriority(link: String, tags: [String]) -> Int {
        max(linkPriority(link), tagPriority(tags))
    }

    /// 选链规则（仅比较通过校验的磁力 / eD2k 链接）：
    /// 1. 标题优先级：LTX > 无码 / 无码破解 > 其它，忽略大小写；
    /// 2. 同优先级内沿用原有偏好：磁力优先于 eD2k；
    /// 3. 磁力之间沿用 `score(_:)`（字幕、清晰度），eD2k 之间取体积最大。
    /// 返回值里 `magnet` 字段可能是磁力或 ed2k URL，`infoHash` 对应 40 位 BTIH 或 32 位 MD4。
    public static func preferred(from magnets: [String], tagsByLink: [String: [String]] = [:]) -> (magnet: String, infoHash: String)? {
        struct Candidate {
            let magnet: String
            let infoHash: String
            let priority: Int
            let isMagnet: Bool
            let score: Int
            let bytes: Int64
        }
        var best: Candidate?
        for raw in magnets {
            let candidate: Candidate
            if let normalized = normalize(raw) {
                candidate = Candidate(
                    magnet: normalized.magnet,
                    infoHash: normalized.infoHash,
                    priority: combinedPriority(link: normalized.magnet, tags: tagsByLink[raw] ?? tagsByLink[normalized.magnet] ?? []),
                    isMagnet: true,
                    score: score(normalized.magnet),
                    bytes: 0
                )
            } else if let ed2k = PeachED2KLink.parse(raw) {
                candidate = Candidate(
                    magnet: ed2k.url,
                    infoHash: ed2k.md4,
                    priority: combinedPriority(link: ed2k.url, tags: tagsByLink[raw] ?? tagsByLink[ed2k.url] ?? []),
                    isMagnet: false,
                    score: 0,
                    bytes: ed2k.bytes
                )
            } else {
                continue
            }
            guard let current = best else {
                best = candidate
                continue
            }
            if candidate.priority != current.priority {
                if candidate.priority > current.priority { best = candidate }
                continue
            }
            if candidate.isMagnet != current.isMagnet {
                if candidate.isMagnet { best = candidate }
                continue
            }
            if candidate.isMagnet {
                if candidate.score > current.score { best = candidate }
            } else if candidate.bytes > current.bytes {
                best = candidate
            }
        }
        guard let best else { return nil }
        return (best.magnet, best.infoHash)
    }
}

// MARK: - 115 云播解析器

/// 115 云播：磁力 / eD2k 优选 → 查重/提交 115 云下载 → 自适应快速轮询（支持边下边播探测）→ 转码 HLS 秒开 + 直链后台预热兜底。
/// 提速链路：
/// - 任务列表分页并发查找（每批 4 页），等待阶段轮询 1.2s → 2.0s → 3.0s 自适应，最长 30 分钟；
/// - 单文件任务自带 pick_code 且 file_id 未指向子目录时免列目录直接取链，省去 4 页 × 2s 列目录限速；
/// - 状态 1 边下边播探测：单文件任务 6 秒、文件夹任务 12 秒，最多 30 次，优先 HLS；
/// - 完成态逐页流式定位，命中 pick_code / file_id 立即返回，不再先拉满 4 页；禁止扫共享根目录最大视频。
/// - 提交回执“任务已存在”（errcode 10008）不报错：全量任务列表按哈希接管，列表未命中再按任务名接管已下载文件。
/// 115 云下载同时接受 `magnet:` 与 `ed2k://`，两者统一走 add_task_urls，缓存与任务匹配分别使用
/// 40 位 BTIH 与 32 位 MD4 身份哈希。
public final class Peach115CloudPlayback: @unchecked Sendable {
    public static let shared = Peach115CloudPlayback()

    private let pollTimeout: TimeInterval = 1800
    private let pollMaxPages = 1
    private let pollFastAttempts = 16
    private let pollMidAttempts = 30
    private let pollFastInterval: TimeInterval = 0.8
    private let pollMidInterval: TimeInterval = 2.0
    private let pollSlowInterval: TimeInterval = 3.0
    private let earlyProbeFastInterval: TimeInterval = 6
    private let earlyProbeSlowInterval: TimeInterval = 12
    private let earlyProbeZeroInterval: TimeInterval = 1.5
    private let earlyProbeMaxAttempts: Int = 30
    private let cacheTTL: TimeInterval = 600

    private let cacheLock = PeachLock()
    private var cache: [String: (expires: Date, sources: [Peach115PlaybackSource])] = [:]

    private init() {}

    public func hasReadyCache(for infoHash: String) -> Bool {
        cachedSources(for: infoHash) != nil
    }

    public func cachedSources(for infoHash: String) -> [Peach115PlaybackSource]? {
        let key = infoHash.lowercased()
        return cacheLock.withLock {
            guard let entry = cache[key] else { return nil }
            if entry.expires <= Date() {
                cache.removeValue(forKey: key)
                return nil
            }
            return entry.sources
        }
    }

    public func clearCache() {
        cacheLock.withLock { cache.removeAll() }
    }

    /// 解析一组磁力 / eD2k 链接并返回 115 可播放直链。progress 回调在解析线程触发，调用方自行切主线程。
    public func resolve(
        links: [String],
        displayName: String,
        accountID: String = "",
        tagsByLink: [String: [String]] = [:],
        progress: ((String, Double) -> Void)? = nil
    ) async throws -> [Peach115PlaybackSource] {
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        let cookie = Peach115AccountStore.shared.cookie(for: target)
        guard !cookie.isEmpty else {
            throw PeachError.auth("请先登录 115 网盘，再用 115 云播")
        }
        guard let chosen = Peach115CloudMagnet.preferred(from: links, tagsByLink: tagsByLink) else {
            throw PeachError.message("当前详情未解析到有效的磁力或 ed2k 链接，无法使用 115 云播")
        }
        let isED2K = chosen.magnet.lowercased().hasPrefix("ed2k://")
        let kindLabel = isED2K ? "ed2k" : "磁力"
        let chosenTitle = Peach115CloudMagnet.title(from: chosen.magnet)
        let chosenPriority = Peach115CloudMagnet.combinedPriority(link: chosen.magnet, tags: tagsByLink[chosen.magnet] ?? [])
        PeachLog("[115云播] 选中\(kindLabel)资源 hash=\(chosen.infoHash) 标题优先级=\(chosenPriority) 标题=\(chosenTitle.prefix(48))")
        // 仅缓存含直链兜底的完整候选；HLS 单源不写云播缓存，保证再次点播时能带上已预热的直链兜底。
        if let cached = cachedSources(for: chosen.infoHash), !Self.isHLSOnly(cached) {
            progress?("命中 115 云播缓存，正在起播…", 100)
            return cached
        }

        let fallbackName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ed2kName = isED2K ? (PeachED2KLink.parse(chosen.magnet)?.displayName ?? "") : ""
        let taskName = fallbackName.isEmpty
            ? (ed2kName.isEmpty ? chosen.infoHash : ed2kName)
            : fallbackName
        let directoryID = Peach115OfflineDirectoryStore.directoryID.trimmingCharacters(in: .whitespacesAndNewlines)

        var task: Peach115OfflineTask
        // 只查第一页（放大到 200 条，约 0.6s）快速接管近期已有任务；
        // 旧版逐页扫 8 页会额外花 2~3 秒，错过近期页后反正仍要提交，收益远低于等待成本。
        if let existing = await findTask(infoHash: chosen.infoHash, maxPages: 1, pageSize: 200) {
            progress?("接管已有 115 云下载任务…", existing.percent)
            task = existing
        } else {
            progress?(isED2K ? "正在提交 ed2k 到 115 云下载…" : "正在提交磁力到 115 云下载…", 0)
            do {
                task = try await Peach115Client.shared.submitOfflineMagnet(
                    magnet: chosen.magnet,
                    infoHash: chosen.infoHash,
                    displayName: taskName,
                    directoryID: directoryID,
                    accountID: target
                )
                progress?("115 已接受任务，等待云端生成文件…", task.percent)
            } catch let duplicate as Peach115OfflineTaskExistsError {
                // 115 对已存在任务返回 state=false / errcode=10008「任务已存在，请勿输入重复的链接地址」。
                // 这不是失败：全量任务列表按哈希接管，列表未命中再按任务名定位保存目录里的已下载文件，直接起播。
                PeachLog("[115云播] 115 提示任务已存在，转入接管 hash=\(chosen.infoHash) msg=\(duplicate.message)")
                progress?("115 提示任务已存在，正在接管已有任务…", 0)
                if let existing = await findTask(infoHash: chosen.infoHash, maxPages: Int.max, pageSize: 500) {
                    PeachLog("[115云播] 重复任务接管命中 name=\(existing.name.prefix(48)) status=\(existing.status) pickcode=\(existing.pickCode.prefix(10))")
                    progress?("接管已有 115 云下载任务…", existing.percent)
                    task = existing
                } else if let existingSources = await resolveByNameOnly(
                    infoHash: chosen.infoHash,
                    displayName: taskName,
                    savedDirectoryID: directoryID,
                    progress: progress
                ) {
                    PeachLog("[115云播] 重复任务列表未命中，按任务名接管已下载文件 count=\(existingSources.count)")
                    progress?("已接管 115 云下载文件，正在起播…", 100)
                    if !Self.isHLSOnly(existingSources) {
                        storeCache(existingSources, for: chosen.infoHash)
                    }
                    return existingSources
                } else {
                    throw PeachError.message("115 提示任务已存在，但未在任务列表或保存目录找到对应文件；请在 115 任务中心查看后再试")
                }
            }
        }

        let outcome = try await waitForPlayback(
            initial: task,
            infoHash: chosen.infoHash,
            displayName: taskName,
            progress: progress
        )
        let sources: [Peach115PlaybackSource]
        switch outcome {
        case .sources(let ready):
            sources = ready
        case .ready(let readyTask):
            guard let readySources = try await resolveReadySources(
                task: readyTask,
                preferredName: taskName,
                allowBrowseFallback: true,
                progress: progress
            ), !readySources.isEmpty else {
                throw PeachError.message("115 已完成但未找到可播放的视频文件，请到 115 云下载页确认落点")
            }
            sources = readySources
        }
        guard !sources.isEmpty else {
            throw PeachError.message("115 未返回可播放地址，请检查账号下载权限或资源是否已失效")
        }
        if !Self.isHLSOnly(sources) {
            storeCache(sources, for: chosen.infoHash)
        }
        return sources
    }

    // MARK: 轮询

    private enum WaitOutcome {
        case ready(Peach115OfflineTask)
        case sources([Peach115PlaybackSource])
    }

    private func waitForPlayback(
        initial: Peach115OfflineTask,
        infoHash: String,
        displayName: String,
        progress: ((String, Double) -> Void)?
    ) async throws -> WaitOutcome {
        var task = initial
        let started = Date()
        var pollAttempt = 0
        var probeAttempts = 0
        var lastProbeAt: Date?

        while true {
            try Task.checkCancellation()
            if task.hasStatus {
                switch task.status {
                case -1:
                    let reason = task.failureReason.isEmpty ? "115 未提供失败原因" : task.failureReason
                    throw PeachError.message("115 云下载失败：\(reason)")
                case 2:
                    progress?("云端已完成，正在取播放地址…", 100)
                    return .ready(task)
                case 1:
                    let now = Date()
                    let fastEligible = fastSingleFileEntry(task: task, preferredName: displayName) != nil
                    let interval = fastEligible ? earlyProbeFastInterval : earlyProbeSlowInterval
                    let due = lastProbeAt == nil || now.timeIntervalSince(lastProbeAt!) >= interval
                    if probeAttempts < earlyProbeMaxAttempts, due {
                        probeAttempts += 1
                        lastProbeAt = now
                        progress?("115 云端下载中 \(String(format: "%.1f", task.percent))%，探测边下边播…", task.percent)
                        if let sources = try? await resolveReadySources(
                            task: task,
                            preferredName: displayName,
                            allowBrowseFallback: false,
                            progress: progress
                        ), !sources.isEmpty {
                            progress?("115 已出现可播文件，正在起播…", 100)
                            return .sources(sources)
                        }
                    } else {
                        progress?("115 云端下载中 \(String(format: "%.1f", task.percent))%", task.percent)
                    }
                default:
                    let now = Date()
                    let hasLocator = !task.pickCode.isEmpty || (!task.fileIdentifier.isEmpty && task.fileIdentifier != task.directoryIdentifier)
                    let due = lastProbeAt == nil || now.timeIntervalSince(lastProbeAt!) >= earlyProbeZeroInterval
                    if hasLocator, probeAttempts < earlyProbeMaxAttempts, due {
                        probeAttempts += 1
                        lastProbeAt = now
                        progress?("115 云端匹配中，立即探测可播文件…", task.percent)
                        if let sources = try? await resolveReadySources(
                            task: task,
                            preferredName: displayName,
                            allowBrowseFallback: false,
                            progress: progress
                        ), !sources.isEmpty {
                            progress?("115 已出现可播文件，正在起播…", 100)
                            return .sources(sources)
                        }
                    } else {
                        progress?("115 已接受，等待云端进度…", task.percent)
                    }
                }
            } else {
                let now = Date()
                let hasLocator = !task.pickCode.isEmpty || (!task.fileIdentifier.isEmpty && task.fileIdentifier != task.directoryIdentifier)
                let due = lastProbeAt == nil || now.timeIntervalSince(lastProbeAt!) >= earlyProbeZeroInterval
                if hasLocator, probeAttempts < earlyProbeMaxAttempts, due {
                    probeAttempts += 1
                    lastProbeAt = now
                    progress?("115 云端匹配中，立即探测可播文件…", task.percent)
                    if let sources = try? await resolveReadySources(
                        task: task,
                        preferredName: displayName,
                        allowBrowseFallback: false,
                        progress: progress
                    ), !sources.isEmpty {
                        progress?("115 已出现可播文件，正在起播…", 100)
                        return .sources(sources)
                    }
                } else {
                    progress?("115 已接受，等待云端进度…", task.percent)
                }
            }

            if Date().timeIntervalSince(started) > pollTimeout {
                throw PeachError.message("等待 115 云下载超过 30 分钟仍未完成；任务仍在远端，可稍后在 115 云下载页继续查看")
            }
            pollAttempt += 1
            let delay = pollDelay(for: pollAttempt)
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            try Task.checkCancellation()

            if let fresh = await findTask(infoHash: infoHash, maxPages: pollMaxPages, pageSize: 60) {
                task = fresh
            }
        }
    }

    private func pollDelay(for attempt: Int) -> TimeInterval {
        // 新提交任务的云端秒传/匹配通常在 0.3~1.2s 内完成，先用亚秒级阶梯轮询尽快接管。
        let ladder: [TimeInterval] = [0.25, 0.35, 0.5, 0.7]
        if attempt <= ladder.count { return ladder[attempt - 1] }
        if attempt <= pollFastAttempts { return pollFastInterval }
        if attempt <= pollMidAttempts { return pollMidInterval }
        return pollSlowInterval
    }

    private func findTask(infoHash: String, maxPages: Int, pageSize: Int = 0) async -> Peach115OfflineTask? {
        let target = Peach115CloudMagnet.normalizedInfoHash(infoHash) ?? infoHash.lowercased()
        let first: Peach115OfflinePage
        do {
            first = try await Peach115Client.shared.fetchOfflineTasks(page: 1, pageSize: pageSize)
        } catch {
            PeachLog("[Jav115] 任务列表读取失败 page=1 error=\(error.localizedDescription)")
            return nil
        }
        if let hit = first.tasks.first(where: { Self.taskHash($0) == target }) {
            return hit
        }
        let lastPage = min(max(1, maxPages), max(1, first.pageCount))
        guard lastPage >= 2 else { return nil }
        var nextPage = 2
        while nextPage <= lastPage {
            let endPage = min(lastPage, nextPage + 3)
            let batch = Array(nextPage...endPage)
            let found: Peach115OfflineTask? = await withTaskGroup(of: (Int, Peach115OfflineTask?).self) { group in
                for page in batch {
                    group.addTask {
                        do {
                            let result = try await Peach115Client.shared.fetchOfflineTasks(page: page, pageSize: pageSize)
                            let hit = result.tasks.first(where: { Self.taskHash($0) == target })
                            return (page, hit)
                        } catch {
                            PeachLog("[Jav115] 任务列表读取失败 page=\(page) error=\(error.localizedDescription)")
                            return (page, nil)
                        }
                    }
                }
                var best: (Int, Peach115OfflineTask)?
                for await (page, hit) in group {
                    if let hit, best == nil || page < best!.0 {
                        best = (page, hit)
                    }
                }
                return best?.1
            }
            if let found { return found }
            nextPage = endPage + 1
        }
        return nil
    }

    private static func taskHash(_ task: Peach115OfflineTask) -> String {
        let raw = task.infoHash.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalized = Peach115CloudMagnet.normalizedInfoHash(raw), !normalized.isEmpty {
            return normalized
        }
        return raw.lowercased()
    }

    /// 重复任务在任务列表里找不到时（例如完成任务已归档/被清理），按任务名精确匹配保存目录里的已下载文件。
    /// 只在共享保存根目录按精确名称匹配，绝不回退到“根目录最大视频”，避免播错文件。
    private func resolveByNameOnly(
        infoHash: String,
        displayName: String,
        savedDirectoryID: String,
        progress: ((String, Double) -> Void)?
    ) async -> [Peach115PlaybackSource]? {
        let stored = Peach115OfflineDirectoryStore.directoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        let directoryID = savedDirectoryID.isEmpty ? stored : savedDirectoryID
        guard !directoryID.isEmpty else { return nil }
        let synthetic = Peach115OfflineTask(
            id: infoHash,
            infoHash: infoHash,
            name: displayName,
            bytes: 0,
            status: 2,
            hasStatus: true,
            percent: 100,
            hasPercent: false,
            failureReason: "",
            fileIdentifier: "",
            pickCode: "",
            directoryIdentifier: directoryID,
            sourceURL: ""
        )
        guard let entry = try? await locateEntry(task: synthetic, preferredName: displayName) else { return nil }
        guard let sources = try? await resolveSources(for: entry, displayName: displayName, progress: progress),
              !sources.isEmpty else { return nil }
        return sources
    }

    // MARK: 文件定位

    /// 单文件云下载任务：file_id 为空或回显保存目录时，task.pick_code 就是文件本身，免列目录直接取链。
    /// 文件夹任务的 file_id 指向任务子文件夹，不满足此条件，仍走目录定位展开。
    private func fastSingleFileEntry(task: Peach115OfflineTask, preferredName: String) -> Peach115Entry? {
        let savedDir = Peach115OfflineDirectoryStore.directoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        let taskDir = task.directoryIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let directoryID = taskDir.isEmpty ? savedDir : taskDir
        let fileID = task.fileIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let pickCode = task.pickCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pickCode.isEmpty else { return nil }
        let fileIDEchoesDirectory = !fileID.isEmpty && fileID == directoryID
        let videoNamed = Self.isVideoFile(task.name) || Self.isVideoFile(preferredName)
        guard fileIDEchoesDirectory || (fileID.isEmpty && videoNamed) else { return nil }
        let rawTaskName = task.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPreferred = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawTaskName.isEmpty ? (rawPreferred.isEmpty ? "115-video.mp4" : rawPreferred) : rawTaskName
        return Peach115Entry(
            id: fileID.isEmpty ? pickCode : fileID,
            name: name,
            isDirectory: false,
            pickCode: pickCode,
            parentID: directoryID,
            fileID: fileID,
            bytes: UInt64(max(0, task.bytes))
        )
    }

    /// 完成态 / 边下边播共用取链：优先免列目录快速定位；快速路径失败且允许回退时再走完整目录定位。
    private func resolveReadySources(
        task: Peach115OfflineTask,
        preferredName: String,
        allowBrowseFallback: Bool,
        progress: ((String, Double) -> Void)?
    ) async throws -> [Peach115PlaybackSource]? {
        if let fast = fastSingleFileEntry(task: task, preferredName: preferredName) {
            if let sources = try? await resolveSources(for: fast, displayName: preferredName, progress: progress), !sources.isEmpty {
                PeachLog("[115云播] 定位命中 reason=task-pickcode-fast name=\(fast.name.prefix(48)) pickcode=\(fast.pickCode.prefix(10)) bytes=\(fast.bytes)")
                return sources
            }
            if !allowBrowseFallback { return nil }
        }
        guard let entry = try await locateEntry(task: task, preferredName: preferredName) else { return nil }
        let sources = try await resolveSources(for: entry, displayName: preferredName, progress: progress)
        return sources.isEmpty ? nil : sources
    }

    private func locateEntry(task: Peach115OfflineTask, preferredName: String) async throws -> Peach115Entry? {
        let savedDir = Peach115OfflineDirectoryStore.directoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        let taskDir = task.directoryIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let directoryID = taskDir.isEmpty ? savedDir : taskDir
        let fileID = task.fileIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let pickCode = task.pickCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = Self.nameCandidates(taskName: task.name, preferredName: preferredName)
        // 单文件云下载任务的 file_id 会等于保存根目录本身（HMN-273 实测即如此）；
        // 这种形态下 file_id 不是子目录，绝不能拿根目录最大视频当任务产物。
        let fileIDEchoesDirectory = !fileID.isEmpty && fileID == directoryID
        let sharedRoot = fileIDEchoesDirectory || (!directoryID.isEmpty && directoryID == savedDir)

        // 文件夹任务：file_id 本身就是任务子目录 cid（日志实测 EBWH / STARS / JUQ 均如此）。
        // 直接扫该子目录，不再先列 500~1178 条保存根、再等 2s 列目录间隔去列子目录。
        if !fileID.isEmpty, !fileIDEchoesDirectory {
            if let hit = try? await scanLargestVideo(directoryID: fileID, depth: 0) {
                PeachLog("[115云播] 定位命中 reason=task-dir-direct name=\(hit.name.prefix(48)) pickcode=\(hit.pickCode.prefix(10))")
                return hit
            }
        }

        if !directoryID.isEmpty {
            var entries: [Peach115Entry] = []
            var offset = 0
            let client = Peach115Client.shared
            // 逐页列目录：每页先检查 pick_code / file_id 命中并立即返回，避免先拉满 4 页 × 2s 限速。
            for _ in 0..<4 {
                guard let page = try? await client.browseDirectory(cid: directoryID, offset: offset, limit: 1000, order: "user_ptime", ascending: false) else { break }
                let pageEntries = page.entries
                if !pageEntries.isEmpty {
                    // 1. 优先用任务列表自带的 pick_code 精确命中文件（单文件任务最可靠）。
                    if !pickCode.isEmpty,
                       let hit = pageEntries.first(where: { !$0.isDirectory && $0.pickCode == pickCode }) {
                        return try await located(hit, directoryID: directoryID, reason: "task-pickcode")
                    }
                    // 2. file_id 精确命中文件；文件夹任务由下一步按子目录处理。
                    if !fileID.isEmpty, !fileIDEchoesDirectory,
                       let hit = pageEntries.first(where: { !$0.isDirectory && Self.entryIdentifier($0) == fileID }) {
                        return try await located(hit, directoryID: directoryID, reason: "task-fileid")
                    }
                    // 3. file_id 对应保存目录里的子文件夹（如 LULU-249-C）：只在该任务文件夹内选视频。
                    if !fileID.isEmpty, !fileIDEchoesDirectory,
                       let folder = pageEntries.first(where: { $0.isDirectory && Self.entryIdentifier($0) == fileID }) {
                        let folderID = Self.entryIdentifier(folder)
                        if let hit = try? await scanLargestVideo(directoryID: folderID, depth: 0) {
                            PeachLog("[115云播] 定位命中 reason=task-folder name=\(hit.name.prefix(48)) pickcode=\(hit.pickCode.prefix(10))")
                            return hit
                        }
                    }
                }
                entries.append(contentsOf: pageEntries)
                let received = max(0, page.receivedCount)
                offset += received
                if received <= 0 || page.reachedEnd || offset >= page.totalCount { break }
            }
            if !entries.isEmpty, !candidates.isEmpty {
                // 4. 按任务名 / UI 标题做精确匹配（大小写不敏感、允许差一个扩展名），不做 contains 模糊匹配。
                let namedFiles = entries.filter { !$0.isDirectory && Self.nameMatches($0.name, candidates: candidates) }
                if let hit = namedFiles.max(by: { $0.bytes < $1.bytes }) {
                    return try await located(hit, directoryID: directoryID, reason: "task-name")
                }
                let namedFolders = entries.filter { $0.isDirectory && Self.nameMatches($0.name, candidates: candidates) }
                for folder in namedFolders.prefix(3) {
                    let folderID = Self.entryIdentifier(folder)
                    if let hit = try? await scanLargestVideo(directoryID: folderID, depth: 0) {
                        PeachLog("[115云播] 定位命中 reason=name-folder name=\(hit.name.prefix(48)) pickcode=\(hit.pickCode.prefix(10))")
                        return hit
                    }
                }
            }
        }

        // 6. 仅当保存目录是任务专属目录（非共享根目录）时，才回退到目录内最大视频。
        if !directoryID.isEmpty, !sharedRoot {
            if let hit = try? await scanLargestVideo(directoryID: directoryID, depth: 0) {
                PeachLog("[115云播] 定位命中 reason=dedicated-dir name=\(hit.name.prefix(48)) pickcode=\(hit.pickCode.prefix(10))")
                return hit
            }
        }
        PeachLog("[115云播] 未定位到任务文件 taskName=\(task.name.prefix(48)) fileID=\(fileID.prefix(12)) dir=\(directoryID.prefix(12)) 共享根=\(sharedRoot ? 1 : 0)")
        return nil
    }

    private func located(_ entry: Peach115Entry, directoryID: String, reason: String) async throws -> Peach115Entry {
        let ensured = try await ensuredPickCode(entry, directoryID: directoryID)
        PeachLog("[115云播] 定位命中 reason=\(reason) name=\(ensured.name.prefix(48)) pickcode=\(ensured.pickCode.prefix(10)) bytes=\(ensured.bytes)")
        return ensured
    }

    private static func entryIdentifier(_ entry: Peach115Entry) -> String {
        if !entry.fileID.isEmpty { return entry.fileID }
        if !entry.entryID.isEmpty { return entry.entryID }
        return entry.id
    }

    private static func nameCandidates(taskName: String, preferredName: String) -> [String] {
        var result: [String] = []
        for raw in [taskName, preferredName] {
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lower.isEmpty else { continue }
            let stem = (lower as NSString).deletingPathExtension
            for value in [lower, stem] where !value.isEmpty && !result.contains(value) {
                result.append(value)
            }
        }
        return result
    }

    private static func nameMatches(_ raw: String, candidates: [String]) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let stem = (lower as NSString).deletingPathExtension
        return candidates.contains(where: { $0 == lower || $0 == stem })
    }

    private func scanLargestVideo(directoryID: String, depth: Int) async throws -> Peach115Entry? {
        guard depth <= 2, !directoryID.isEmpty else { return nil }
        let client = Peach115Client.shared
        var files: [Peach115Entry] = []
        var folders: [Peach115Entry] = []
        var offset = 0
        for _ in 0..<4 {
            let page = try await client.browseDirectory(cid: directoryID, offset: offset, limit: 1000, order: "user_ptime", ascending: false)
            for entry in page.entries {
                if entry.isDirectory {
                    folders.append(entry)
                } else {
                    files.append(entry)
                }
            }
            let received = max(0, page.receivedCount)
            offset += received
            if received <= 0 || page.reachedEnd || offset >= page.totalCount { break }
        }
        let videos = files.filter { Self.isVideoFile($0.name) }
        let pool = videos.isEmpty ? files : videos
        if let withPick = pool.filter({ !$0.pickCode.isEmpty }).max(by: { $0.bytes < $1.bytes }) {
            return withPick
        }
        if let largest = pool.max(by: { $0.bytes < $1.bytes }) {
            if let ensured = try? await ensuredPickCode(largest, directoryID: directoryID) {
                return ensured
            }
        }
        for folder in folders.prefix(3) {
            let folderID = folder.fileID.isEmpty ? (folder.entryID.isEmpty ? folder.id : folder.entryID) : folder.fileID
            if let hit = try? await scanLargestVideo(directoryID: folderID, depth: depth + 1) {
                return hit
            }
        }
        return nil
    }

    private func ensuredPickCode(_ entry: Peach115Entry, directoryID: String) async throws -> Peach115Entry {
        if !entry.pickCode.isEmpty { return entry }
        let fileID = entry.fileID.isEmpty ? entry.id : entry.fileID
        var parent = entry.parentID.isEmpty ? directoryID : entry.parentID
        if parent.isEmpty {
            parent = Peach115OfflineDirectoryStore.directoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pick = try await Peach115Client.shared.resolvePickCode(
            fileID: fileID,
            directoryID: parent,
            fileName: entry.name
        )
        guard !pick.isEmpty else {
            throw PeachError.message("115 未返回该视频的 pickcode，无法取播放地址")
        }
        var resolved = entry
        resolved.pickCode = pick
        return resolved
    }

    private static func isVideoFile(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "mkv", "mov", "m4v", "avi", "wmv", "flv", "ts", "m2ts", "webm", "rmvb", "mpg", "mpeg"].contains(ext)
    }

    // MARK: 取链

    private func resolveSources(
        for entry: Peach115Entry,
        displayName: String,
        progress: ((String, Double) -> Void)? = nil
    ) async throws -> [Peach115PlaybackSource] {
        let parentID = entry.parentID.isEmpty ? Peach115OfflineDirectoryStore.directoryID : entry.parentID
        let resolved = try await ensuredPickCode(entry, directoryID: parentID)
        progress?("正在向 115 获取播放地址…", 100)
        // 转码 HLS 秒开优先（回环路径保留 .m3u8）；原文件直链后台预热缓存，HLS 不可用时同步兜底。
        var sources = try await Peach115Client.shared.resolvePlaybackCandidates(pickCode: resolved.pickCode)
        guard !sources.isEmpty else { return [] }
        for index in sources.indices where sources[index].qualityLabel.isEmpty {
            let height = sources[index].height
            if height >= 2160 { sources[index].qualityLabel = "2160P" }
            else if height >= 1080 { sources[index].qualityLabel = "1080P" }
            else if height >= 720 { sources[index].qualityLabel = "720P" }
            else if height > 0 { sources[index].qualityLabel = "\(height)P" }
            else { sources[index].qualityLabel = "未知" }
        }
        return sources
    }

    // MARK: 缓存

    private static func isHLSOnly(_ sources: [Peach115PlaybackSource]) -> Bool {
        sources.count == 1 && sources[0].urlString.contains("/api/video/m3u8/")
    }

    private func storeCache(_ sources: [Peach115PlaybackSource], for infoHash: String) {
        let key = infoHash.lowercased()
        cacheLock.withLock {
            cache[key] = (Date().addingTimeInterval(cacheTTL), sources)
        }
    }
}