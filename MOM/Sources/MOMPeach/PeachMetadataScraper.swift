import Foundation
#if !SCRAPE_SIM
import MOMDesign
#endif

public struct PeachScrapeAttempt: Codable, Identifiable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var source: String
    public var outcome: String
    public var message: String
    public var elapsedMilliseconds: Int
    public var at: Date = Date()
}

public struct PeachScrapeResult: Codable, Sendable {
    public var code: String
    public var codeType: String
    public var metadata: PeachMediaMetadata
    public var attempts: [PeachScrapeAttempt]
    public var complete: Bool
    public var allMissed: Bool
    public var earlyStopped: Bool = false
}

// 自动批量刮削通过 PeachHTTPClient.$allowBrowserFallback 任务局部开关关闭 MOMGate 浏览器回退：
// 挑战页按 403 直接进入源冷却，避免单个验证码源把整条刮削队列拖到 15–60 秒；手动搜索仍允许回退过门。

/// 5.1 刮削编排器（对齐 PeachMetadataScraper.m 0.177）：
/// - 全源滑动窗口并发（4 路），非结构化源任务 + AsyncStream：命中齐全即返回，不等待被取消的慢源；
/// - 自动刮削在标题/演员/发行日/年份 + 封面(+剧照)齐备后立即收尾，显著缩短尾延迟；
/// - 标量只补空，演员净化合并，sourceName 逗号累加；所有来源剧照统一合并去重，不再由单一来源截断；
/// - 成功的单源走缓存（默认）或 fresh 强制刷新（一键重新刮削/手动搜索）；
/// - 手动搜索同样滑动窗口并发、全部聚合去重返回，错误汇总最多展示 3 条。
public final class PeachMetadataScraper {
    public static let shared = PeachMetadataScraper()
    public static let sourceBatchSize = 4
    public static let sourceConcurrency = 4
#if SCRAPE_SIM
    public static var simSoftBudgetOverride: TimeInterval?
    public static var simHardBudgetOverride: TimeInterval?
#endif
    private struct FlightHandle {
        var id: UUID
        var task: Task<PeachScrapeResult, Error>
    }

    private let flightLock = PeachLock()
    private var flights: [String: FlightHandle] = [:]

    private init() {}

    private enum SourceOutcome: Sendable {
        case hit(PeachMediaMetadata, Int)
        case cachedHit(PeachMediaMetadata)
        case cachedMiss(String)
        case skipped(String)
        case cooldown
        case miss(String, Int)
        case verification(String, Int)
        case failure(String, Int)
        case cancelled
        case budgetExpired
    }

    private struct OutcomeEnvelope: Sendable {
        var index: Int
        var source: PeachScraperSourceKind
        var outcome: SourceOutcome
    }

    public func scrape(code: String, evidence: String = "", progress: ((String) -> Void)? = nil) async throws -> PeachScrapeResult {
        try await scrape(code: code, evidence: evidence, forceFresh: false, progress: progress)
    }

    /// forceFresh=true 对应 5.1 freshMetadataForRecord：绕过成功/miss 缓存，不复用上次失败数据。
    /// creator/studio/releaseDate/entityKinds/region 用于对齐上游 scrapes_as_jav 创作者伪造番号闸门；
    /// 当前记录模型没有 creator 字段，调用方不传时保持上游“无 creator 放行”的语义。
    public func scrape(
        code: String,
        evidence: String = "",
        forceFresh: Bool,
        progress: ((String) -> Void)? = nil,
        creator: String = "",
        studio: String = "",
        releaseDate: String = "",
        entityKinds: [String] = [],
        region: String = "",
        allowEarlyStop: Bool = true
    ) async throws -> PeachScrapeResult {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PeachScrapeFailure.miss("番号为空，无法刮削") }
        let normalized = PeachCodeRules.normaliseCodeKey(trimmed)
        guard !normalized.isEmpty else { throw PeachScrapeFailure.miss("番号为空，无法刮削") }
        guard let safeCode = PeachCodeRules.validateProviderCode(normalized) else {
            throw PeachScrapeFailure.miss("番号「\(trimmed)」形态不符合刮削规则，已跳过在线来源")
        }
        guard PeachCodeRules.scrapesAsJav(code: safeCode, studio: studio, creator: creator, releaseDate: releaseDate, entityKinds: entityKinds, region: region) else {
            throw PeachScrapeFailure.miss("该番号被判定为创作者作品名，不按 JAV 番号来源刮削")
        }
        let type = PeachScraperSourceChain.codeType(forCode: safeCode, evidence: evidence)
        let chain = PeachScraperSourceChain.orderedSources(for: type)
        guard !chain.isEmpty else {
            throw PeachScrapeFailure.miss("\(safeCode) 归类为\(type.localizedName)，该类型不参与日本番号链刮削")
        }
        let flightKey = "\(PeachCodeMatcher.key(safeCode))|\(type.rawValue)|\(forceFresh ? "fresh" : "cache")|\(allowEarlyStop ? "early" : "full")"
        try Task.checkCancellation()
        let flight: FlightHandle = {
            flightLock.lock()
            defer { flightLock.unlock() }
            if let existing = flights[flightKey] { return existing }
            let created = Task<PeachScrapeResult, Error> { [weak self] in
                guard let self else { throw PeachScrapeFailure.cancelled }
                return try await self.runAllSources(code: safeCode, evidence: evidence, type: type, chain: chain, fresh: forceFresh, allowEarlyStop: allowEarlyStop, progress: progress)
            }
            let handle = FlightHandle(id: UUID(), task: created)
            flights[flightKey] = handle
            return handle
        }()
        defer {
            flightLock.lock()
            if flights[flightKey]?.id == flight.id { flights.removeValue(forKey: flightKey) }
            flightLock.unlock()
        }
        do {
            // 调用方（流水线/手动搜索）取消时，立即取消共享 flight 的内部任务；
            // 原实现 Task{} 独立运行 + await task.value 不响应取消，是“停止中”卡死的根因。
            return try await withTaskCancellationHandler {
                try await flight.task.value
            } onCancel: {
                flight.task.cancel()
            }
        } catch let failure as PeachScrapeFailure {
            if flight.task.isCancelled || Task.isCancelled { throw PeachScrapeFailure.cancelled }
            throw failure
        } catch is CancellationError {
            flight.task.cancel()
            throw PeachScrapeFailure.cancelled
        } catch {
            if flight.task.isCancelled || Task.isCancelled { throw PeachScrapeFailure.cancelled }
            throw PeachScrapeFailure.transient(error.localizedDescription)
        }
    }

    public func metadata(forCode code: String, evidence: String = "") async throws -> PeachMediaMetadata {
        try await scrape(code: code, evidence: evidence).metadata
    }

    // MARK: - 自动刮削：非阻塞滑动窗口（命中齐全立即返回，不等慢源）

    private func runAllSources(
        code: String,
        evidence: String,
        type: PeachScraperCodeType,
        chain: [PeachScraperSourceKind],
        fresh: Bool,
        allowEarlyStop: Bool,
        progress: ((String) -> Void)?
    ) async throws -> PeachScrapeResult {
        let cooldown = PeachScraperCooldownCenter.shared
        let activeClock = PeachScrapeActiveClock.shared
        try await cooldown.waitUntilOnlineIfNeeded()
        try Task.checkCancellation()
        let startedAt = activeClock.now()
        // 单条刮削时间预算：常规模式软预算 15s（已有完整核心元数据即收尾）/硬预算 30s；
        // 全源补齐模式软预算 8s /硬预算 12s。避免 Jable 429、超时重试等慢源把单条拖到 60–300s。
#if SCRAPE_SIM
        let softBudgetSeconds: TimeInterval = Self.simSoftBudgetOverride ?? (allowEarlyStop ? 15 : 8)
        let hardBudgetSeconds: TimeInterval = Self.simHardBudgetOverride ?? (allowEarlyStop ? 30 : 12)
#else
        let softBudgetSeconds: TimeInterval = allowEarlyStop ? 15 : 8
        let hardBudgetSeconds: TimeInterval = allowEarlyStop ? 30 : 12
#endif
        var accumulated: PeachMediaMetadata?
        var attempts: [PeachScrapeAttempt] = []
        var successfulSources = 0
        var definitiveOutcomes = 0
        var failures: [String] = []
        var completed = 0
        var earlyStopped = false
        var budgetExpired = false

        progress?("正在并发刮削 \(chain.count) 个来源（并发 \(min(Self.sourceConcurrency, chain.count))，命中齐全即提前收尾）")

        // 非结构化源任务 + AsyncStream：早停时取消未完成任务后立即返回，不再让 TaskGroup 作用域等待
        // 正在走的 MOMGate 浏览器回退/慢网络自然结束（旧实现早停日志后仍被拖 15 秒以上）。
        let (outcomeStream, outcomeContinuation) = AsyncStream<OutcomeEnvelope>.makeStream(bufferingPolicy: .unbounded)
        var sourceTasks: [Task<Void, Never>] = []
        sourceTasks.reserveCapacity(chain.count)
        var nextIndex = 0
        var active = 0

        func launchSource(_ index: Int) {
            let source = chain[index]
            active += 1
            let task = Task { [weak self] in
                guard let self else {
                    outcomeContinuation.yield(OutcomeEnvelope(index: index, source: source, outcome: .cancelled))
                    return
                }
                let envelope = await self.evaluateSource(index: index, source: source, code: code, fresh: fresh, isSearch: false)
                outcomeContinuation.yield(envelope)
            }
            sourceTasks.append(task)
        }

        let initial = min(Self.sourceConcurrency, chain.count)
        while nextIndex < initial {
            launchSource(nextIndex)
            nextIndex += 1
        }
        let firstSource = chain[0]
        let hardBudgetTask = Task {
            while !Task.isCancelled {
                let remaining = hardBudgetSeconds - activeClock.activeSeconds(since: startedAt)
                if remaining <= 0 { break }
                // 轮询而不是一次长 sleep：iOS 切后台会冻结计时器，单次 30s sleep 回前台瞬间到期，
                // 会把后台停留时间误算成刮削耗时并让整批任务同时 budgetExpired。
                let slice = min(max(remaining, 0.05), 0.25)
                do { try await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000)) } catch { return }
            }
            if !Task.isCancelled {
                outcomeContinuation.yield(OutcomeEnvelope(index: -1, source: firstSource, outcome: .budgetExpired))
            }
        }

        await withTaskCancellationHandler(operation: {
            for await envelope in outcomeStream {
                if Task.isCancelled { break }
                if envelope.index < 0 {
                    budgetExpired = true
                    earlyStopped = allowEarlyStop
                    PeachLog("刮削达到硬时间预算 code=\(code) 预算=\(Int(hardBudgetSeconds))s 已完成 \(completed)/\(chain.count) 个来源 elapsed=\(Int(activeClock.activeSeconds(since: startedAt) * 1000))ms 非阻塞返回")
                    break
                }
                active -= 1
                let source = envelope.source
                completed += 1
                switch envelope.outcome {
                case .hit(let metadata, let elapsed):
                    definitiveOutcomes += 1
                    successfulSources += 1
                    cooldown.recordSuccess(source: source)
                    if self.cachedHitArtifactsUsable(metadata) {
                        PeachScrapeCacheStore.shared.putHit(source: source, code: code, metadata: metadata)
                    }
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "命中", message: metadata.effectiveTitle, elapsedMilliseconds: elapsed))
                    PeachLog("刮削命中 code=\(code) source=\(source.rawValue) elapsed=\(elapsed)ms title=\(metadata.effectiveTitle)")
                    accumulated = merge(accumulated, metadata, includeArtwork: true)
                case .cachedHit(let metadata):
                    successfulSources += 1
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "缓存命中", message: metadata.effectiveTitle, elapsedMilliseconds: 0))
                    accumulated = merge(accumulated, metadata, includeArtwork: true)
                case .cachedMiss(let message):
                    definitiveOutcomes += 1
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "缓存未命中", message: message, elapsedMilliseconds: 0))
                case .skipped(let message):
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "跳过", message: message, elapsedMilliseconds: 0))
                case .cooldown:
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "冷却", message: "失败冷却中，跳过", elapsedMilliseconds: 0))
                case .miss(let message, let elapsed):
                    definitiveOutcomes += 1
                    PeachScrapeCacheStore.shared.putMiss(source: source, code: code)
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "未命中", message: message, elapsedMilliseconds: elapsed))
                    failures.append("\(source.title): \(message)")
                    PeachLog("刮削未命中 code=\(code) source=\(source.rawValue) reason=\(message)")
                case .verification(let message, let elapsed):
                    definitiveOutcomes += 1
                    cooldown.recordFailure(source: source, failure: .verification(message))
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "需验证", message: message, elapsedMilliseconds: elapsed))
                    failures.append("\(source.title): \(message)")
                    PeachLog("刮削需验证 code=\(code) source=\(source.rawValue) reason=\(message)")
                case .failure(let message, let elapsed):
                    definitiveOutcomes += 1
                    cooldown.recordFailure(source: source, failure: .transient(message))
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "失败", message: message, elapsedMilliseconds: elapsed))
                    failures.append("\(source.title): \(message)")
                    PeachLog("刮削失败 code=\(code) source=\(source.rawValue) reason=\(message)")
                case .cancelled:
                    attempts.append(PeachScrapeAttempt(source: source.rawValue, outcome: "取消", message: "已提前收尾", elapsedMilliseconds: 0))
                case .budgetExpired:
                    break
                }

                // 关键提速：核心字段 + 封面（按配置含可靠剧照）已齐全时立即返回，不再等待其余慢源或不可取消的网络任务。
                if allowEarlyStop, let current = accumulated, self.metadataReadyForEarlyStop(current, type: type) {
                    earlyStopped = true
                    PeachLog("刮削提前收尾 code=\(code) 已完成 \(completed)/\(chain.count) 个来源 elapsed=\(Int(activeClock.activeSeconds(since: startedAt) * 1000))ms 非阻塞返回")
                    break
                }
                if Task.isCancelled { break }
                // 已有完整核心元数据但剧照/封面仍不齐时，不再无限等待后续慢源：达到软预算即返回，
                // 由产物落盘做低清兜底或由流水线用受限的全源补齐再试。
                if let current = accumulated, PeachScraperSourceChain.isComplete(current, type: type),
                   activeClock.activeSeconds(since: startedAt) >= softBudgetSeconds {
                    budgetExpired = true
                    earlyStopped = allowEarlyStop
                    PeachLog("刮削达到软时间预算 code=\(code) 预算=\(Int(softBudgetSeconds))s 已完成 \(completed)/\(chain.count) 个来源 elapsed=\(Int(activeClock.activeSeconds(since: startedAt) * 1000))ms 非阻塞返回")
                    break
                }
                if nextIndex < chain.count {
                    launchSource(nextIndex)
                    nextIndex += 1
                } else if active == 0 {
                    break
                }
            }
        }, onCancel: {
            // 仅结束 AsyncStream（线程安全、可跨栈帧）；不触碰任何 TaskGroup。
            outcomeContinuation.finish()
        })

        // 未完成任务主动取消但不等它们返回：停止/早停后立即释放队列槽位。
        hardBudgetTask.cancel()
        for task in sourceTasks { task.cancel() }
        outcomeContinuation.finish()
        try Task.checkCancellation()
        progress?("已完成 \(completed)/\(chain.count) 个来源")

        guard let result = accumulated else {
            if budgetExpired {
                throw PeachScrapeFailure.transient("刮削在 \(Int(hardBudgetSeconds)) 秒内未命中（已尝试 \(completed)/\(chain.count) 个来源）")
            }
            if definitiveOutcomes == 0 {
                throw PeachScrapeFailure.transient("全部 \(chain.count) 个来源均在冷却中或已跳过，本条未执行在线请求")
            }
            let shown = failures.prefix(3).joined(separator: "；")
            let detail = shown.isEmpty ? "没有已启用且适用于该番号的刮削源" : shown
            throw PeachScrapeFailure.miss("全部 \(chain.count) 个来源均未命中（\(detail)）")
        }
        guard validateMetadata(result) else {
            throw PeachScrapeFailure.verification("成人模式未开启或年龄校验不完整，拒绝入库")
        }
        let complete = PeachScraperSourceChain.isComplete(result, type: type)
        let summary = attempts.suffix(8).map { "\($0.source):\($0.outcome)" }.joined(separator: " / ")
        let totalMs = Int(activeClock.activeSeconds(since: startedAt) * 1000)
        PeachLog("刮削完成 code=\(code) type=\(type.rawValue) 命中源=\(successfulSources)/\(chain.count) complete=\(complete) earlyStop=\(earlyStopped) budgetExpired=\(budgetExpired) elapsed=\(totalMs)ms attempts=\(summary)")
        return PeachScrapeResult(code: code, codeType: type.rawValue, metadata: result, attempts: attempts, complete: complete, allMissed: false, earlyStopped: earlyStopped)
    }

    private static let desiredStillCount = 5

    /// 过滤明显无效/低清的剧照候选：低清 `-ps.jpg` 派生图、缩略图目录、URL 尺寸不足 640×360/23 万像素的图不计入早停候选。
    private static func isUsableStillCandidate(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return false }
        let lower = trimmed.lowercased()
        let filename = url.lastPathComponent.lowercased()
        if filename.hasSuffix("-ps.jpg") || filename.hasSuffix("_ps.jpg") || filename.hasSuffix("-ps.jpeg") || filename.hasSuffix("_ps.jpeg") { return false }
        if lower.contains("/thumbnail/") || lower.contains("thumbnail.") { return false }
        if let size = Self.dimensionHint(in: trimmed) {
            if size.width < 640 || size.height < 360 || size.width * size.height < 230_400 { return false }
        }
        return true
    }

    private static func dimensionHint(in url: String) -> (width: Int, height: Int)? {
        let pattern = "(?<![0-9])([0-9]{3,5})\\s*[xX_]\\s*([0-9]{3,5})(?![0-9])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = url as NSString
        guard let match = regex.firstMatch(in: url, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 2,
              let width = Int(ns.substring(with: match.range(at: 1))), let height = Int(ns.substring(with: match.range(at: 2))) else { return nil }
        return (width, height)
    }

    private static func usableStillCandidates(_ metadata: PeachMediaMetadata) -> [String] {
        metadata.artworkURLStrings.filter { Self.isUsableStillCandidate($0) }
    }

    /// JavBus 样本图常为 320×180 缩略图，下载后会被质量校验过滤成 0 张；它只能作为低清兜底，
    /// 不能作为“剧照齐全可提前收尾”的依据。可靠剧照交由 JavRanking / DMM / makers 等来源凑齐。
    private static func earlyStopStillCandidates(_ metadata: PeachMediaMetadata) -> [String] {
        usableStillCandidates(metadata).filter { value in
            guard let host = URL(string: value)?.host?.lowercased() else { return false }
            return !(host == "javbus.com" || host.hasSuffix(".javbus.com"))
        }
    }

    /// 旧版缓存命中可能只有低清 `-ps.jpg` 或没有封面/剧照；这类缓存不再复用，强制回源刷新。
    private func cachedHitArtifactsUsable(_ metadata: PeachMediaMetadata) -> Bool {
        let artifacts = PeachSettingsStore.shared.snapshot().artifactConfig
        if artifacts.scrapePoster && metadata.posterURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if artifacts.scrapeStill && Self.usableStillCandidates(metadata).isEmpty { return false }
        return true
    }

    /// 核心元数据齐全，且封面与至少 5 张可用剧照候选已就绪才提前收尾：
    /// 旧实现只要 artworkURLStrings 非空（哪怕只有一张低清派生图）就取消其余全部来源，导致产物不完整。
    private func metadataReadyForEarlyStop(_ metadata: PeachMediaMetadata, type: PeachScraperCodeType) -> Bool {
        guard PeachScraperSourceChain.isComplete(metadata, type: type) else { return false }
        let artifacts = PeachSettingsStore.shared.snapshot().artifactConfig
        if artifacts.scrapePoster && metadata.posterURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if artifacts.scrapeStill && Self.usableStillCandidates(metadata).count < Self.desiredStillCount { return false }
        if artifacts.scrapeStill && Self.earlyStopStillCandidates(metadata).count < Self.desiredStillCount { return false }
        return true
    }

    // MARK: - 手动搜索：全源并发聚合去重

    public static let manualSearchBudget: TimeInterval = 15.0

    public func search(query: String, record: PeachMediaRecord) async throws -> [PeachMediaMetadata] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PeachScrapeFailure.miss("请输入要搜索的番号或名称") }
        let type = PeachScraperSourceChain.codeType(forCode: keyword, evidence: "\(record.name) \(record.path)")
        let chain = PeachScraperSourceChain.orderedSources(for: type)
        guard !chain.isEmpty else { throw PeachScrapeFailure.miss("没有可用于该搜索内容的已启用刮削源") }
        if PeachScraperCooldownCenter.shared.isGlobalOffline() {
            throw PeachScrapeFailure.transient("刮削全局断网判定生效中：多个不同主机连续失败，请稍后再试")
        }
        let started = ProcessInfo.processInfo.systemUptime
        let batch = await runSearchBatch(sources: chain, code: keyword, budget: Self.manualSearchBudget)
        if Task.isCancelled { throw PeachScrapeFailure.cancelled }
        var results: [PeachMediaMetadata] = []
        var seen = Set<String>()
        var failures: [String] = []
        for envelope in batch.outcomes {
            try Task.checkCancellation()
            switch envelope.outcome {
            case .hit(let metadata, let elapsed):
                PeachScraperCooldownCenter.shared.recordSuccess(source: envelope.source)
                PeachLog("手动搜索命中 query=\(keyword) source=\(envelope.source.rawValue) elapsed=\(elapsed)ms title=\(metadata.effectiveTitle)")
                guard validateMetadata(metadata) else {
                    failures.append("\(envelope.source.title): 成人模式未开启或年龄校验不完整")
                    continue
                }
                let key = "\(metadata.sourceName)|\(metadata.normalizedNumber)|\(metadata.title)"
                if seen.contains(key) { continue }
                seen.insert(key)
                results.append(metadata)
            case .miss(let message, _), .verification(let message, _), .failure(let message, _):
                failures.append("\(envelope.source.title): \(message)")
            case .cachedMiss(let message), .skipped(let message):
                failures.append("\(envelope.source.title): \(message)")
            case .cooldown:
                failures.append("\(envelope.source.title): 失败冷却中")
            case .cachedHit, .cancelled, .budgetExpired:
                break
            }
        }
        let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        if results.isEmpty {
            if batch.timedOut {
                throw PeachScrapeFailure.transient("手动搜索超时（\(Int(Self.manualSearchBudget)) 秒），已完成 \(batch.outcomes.count)/\(chain.count) 个来源，请稍后重试或换一个番号")
            }
            let detail = failures.prefix(3).joined(separator: "；")
            throw PeachScrapeFailure.miss(detail.isEmpty ? "刮削源没有匹配结果" : detail)
        }
        PeachLog("手动搜索完成 query=\(keyword) 结果数=\(results.count) 查询源=\(chain.count) elapsed=\(elapsedMs)ms timedOut=\(batch.timedOut)")
        return results
    }

    // MARK: - 并发执行：滑动窗口，单源独立缓存/冷却检查

    private func evaluateSource(index: Int, source: PeachScraperSourceKind, code: String, fresh: Bool, isSearch: Bool) async -> OutcomeEnvelope {
        if Task.isCancelled { return OutcomeEnvelope(index: index, source: source, outcome: .cancelled) }
        if source.needsCredential {
            return OutcomeEnvelope(index: index, source: source, outcome: .skipped("该来源需要个人 API Key，未配置"))
        }
        if isSearch {
            let outcome = await fetchOne(source: source, code: code, isSearch: true)
            return OutcomeEnvelope(index: index, source: source, outcome: outcome)
        }
        let cooldown = PeachScraperCooldownCenter.shared
        let cache = PeachScrapeCacheStore.shared
        if cooldown.isCoolingDown(source) {
            return OutcomeEnvelope(index: index, source: source, outcome: .cooldown)
        }
        if !fresh, let cached = cache.get(source: source, code: code) {
            switch cached {
            case .hit(let metadata):
                if self.cachedHitArtifactsUsable(metadata) {
                    return OutcomeEnvelope(index: index, source: source, outcome: .cachedHit(metadata))
                }
                PeachLog("忽略旧版不完整缓存 code=\(code) source=\(source.rawValue)，回源重新获取")
            case .miss:
                return OutcomeEnvelope(index: index, source: source, outcome: .cachedMiss("7 天内已确认无此作品"))
            }
        }
        let outcome = await fetchOne(source: source, code: code, isSearch: false)
        return OutcomeEnvelope(index: index, source: source, outcome: outcome)
    }

    /// 手动搜索专用：滑动窗口并发 + 总预算。到点立即返回已收集结果并取消未完成源，
    /// 不再用 TaskGroup 隐式等待慢源/浏览器过门自然结束，避免“搜索中”无限转圈和返回卡死。
    private func runSearchBatch(sources: [PeachScraperSourceKind], code: String, budget: TimeInterval) async -> (outcomes: [OutcomeEnvelope], timedOut: Bool) {
        let (stream, continuation) = AsyncStream<OutcomeEnvelope>.makeStream(bufferingPolicy: .unbounded)
        var sourceTasks: [Task<Void, Never>] = []
        sourceTasks.reserveCapacity(sources.count)
        var nextIndex = 0
        var active = 0
        let sentinel = sources.first ?? .javbus

        func launchSource(_ index: Int) {
            let source = sources[index]
            active += 1
            let task = Task { [weak self] in
                guard let self else {
                    continuation.yield(OutcomeEnvelope(index: index, source: source, outcome: .cancelled))
                    return
                }
                let envelope = await self.evaluateSource(index: index, source: source, code: code, fresh: true, isSearch: true)
                continuation.yield(envelope)
            }
            sourceTasks.append(task)
        }

        let initial = min(Self.sourceConcurrency, sources.count)
        while nextIndex < initial {
            launchSource(nextIndex)
            nextIndex += 1
        }
        let timeoutTask = Task {
            do { try await Task.sleep(nanoseconds: UInt64(max(0.1, budget) * 1_000_000_000)) } catch { return }
            continuation.yield(OutcomeEnvelope(index: -1, source: sentinel, outcome: .budgetExpired))
        }
        var collected: [OutcomeEnvelope] = []
        var timedOut = false
        await withTaskCancellationHandler(operation: {
            for await envelope in stream {
                if envelope.index < 0 {
                    timedOut = true
                    break
                }
                active -= 1
                collected.append(envelope)
                if Task.isCancelled { break }
                if nextIndex < sources.count {
                    launchSource(nextIndex)
                    nextIndex += 1
                } else if active == 0 {
                    break
                }
            }
        }, onCancel: {
            continuation.finish()
        })
        timeoutTask.cancel()
        for task in sourceTasks { task.cancel() }
        continuation.finish()
        return (collected.sorted { $0.index < $1.index }, timedOut)
    }

    private func fetchOne(source: PeachScraperSourceKind, code: String, isSearch: Bool) async -> SourceOutcome {
        if Task.isCancelled { return .cancelled }
        let activeClock = PeachScrapeActiveClock.shared
        let started = activeClock.now()
        do {
            let metadata: PeachMediaMetadata
#if SCRAPE_SIM
            if let simHandler = PeachScraperEngine.simHandler {
                metadata = try await simHandler(code, source, isSearch)
            } else if isSearch {
                metadata = try await PeachScraperEngine.searchMetadata(for: code, source: source)
            } else {
                metadata = try await PeachScraperEngine.metadata(for: code, source: source)
            }
#else
            metadata = try await MOMBackgroundWorkGovernor.$allowsHeavyWorkBrowserSession.withValue(true) {
                try await PeachHTTPClient.$allowBrowserFallback.withValue(isSearch) {
                    try await PeachHTTPClient.$fastBatchMode.withValue(!isSearch) {
                        if isSearch {
                            return try await PeachScraperEngine.searchMetadata(for: code, source: source)
                        }
                        return try await PeachScraperEngine.metadata(for: code, source: source)
                    }
                }
            }
#endif
            let elapsed = Int(activeClock.activeSeconds(since: started) * 1000)
            return .hit(metadata, elapsed)
        } catch let failure as PeachScrapeFailure {
            if failure.isCancellation || Task.isCancelled { return .cancelled }
            let elapsed = Int(activeClock.activeSeconds(since: started) * 1000)
            switch failure {
            case .miss(let message): return .miss(message, elapsed)
            case .verification(let message): return .verification(message, elapsed)
            case .transient(let message): return .failure(message, elapsed)
            case .cancelled: return .cancelled
            }
        } catch let error as PeachError {
            if error.isCancellation || Task.isCancelled { return .cancelled }
            let elapsed = Int(activeClock.activeSeconds(since: started) * 1000)
            let mapped = PeachScraperEngine.mapError(error, source: source)
            switch mapped {
            case .miss(let message): return .miss(message, elapsed)
            case .verification(let message): return .verification(message, elapsed)
            case .transient(let message): return .failure(message, elapsed)
            case .cancelled: return .cancelled
            }
        } catch {
            if Task.isCancelled { return .cancelled }
            let elapsed = Int(activeClock.activeSeconds(since: started) * 1000)
            return .failure("\(source.title)：\(error.localizedDescription)", elapsed)
        }
    }

    private func validateMetadata(_ metadata: PeachMediaMetadata) -> Bool {
        let config = PeachSettingsStore.shared.snapshot()
        let adultCandidate = config.adultModeEnabled || metadata.contentRating.contains("18") || metadata.sourceName == "recognition"
        if !adultCandidate { return true }
        return config.adultModeEnabled && metadata.adultVerified && metadata.ageKnown && metadata.minimumPerformerAge >= 18
    }

    private func merge(_ base: PeachMediaMetadata?, _ online: PeachMediaMetadata, includeArtwork: Bool) -> PeachMediaMetadata {
        var sanitized = online
        sanitized.actorNames = PeachPerformerRules.sanitizedNames(online.actorNames)
        if sanitized.actorNames.isEmpty { sanitized.actorNames = online.actorNames }
        if let poster = URL(string: sanitized.posterURLString), PeachAdHostFilter.isAdURL(poster) {
            PeachLog("刮削封面命中广告域名已丢弃 code=\(sanitized.normalizedNumber) host=\(poster.host ?? "")")
            sanitized.posterURLString = ""
        }
        sanitized.artworkURLStrings = sanitized.artworkURLStrings.filter { value in
            guard let url = URL(string: value) else { return !value.isEmpty }
            return !PeachAdHostFilter.isAdURL(url)
        }
        sanitized.actorAvatarURLStrings = sanitized.actorAvatarURLStrings.filter { _, value in
            guard let url = URL(string: value) else { return false }
            return !PeachAdHostFilter.isAdURL(url)
        }
        guard let base else {
            sanitized.normalizedTitle = sanitized.title.isEmpty ? sanitized.normalizedNumber : sanitized.title
            if !includeArtwork { sanitized.artworkURLStrings = [] }
            return sanitized
        }
        var merged = PeachMediaMetadata.merged(base: base, online: sanitized, includeArtwork: includeArtwork)
        if merged.normalizedTitle.isEmpty || merged.normalizedTitle == base.normalizedNumber {
            merged.normalizedTitle = merged.title.isEmpty ? merged.normalizedNumber : merged.title
        }
        return merged
    }
}
