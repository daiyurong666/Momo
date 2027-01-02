import Foundation
import Glibc
import Dispatch

func peakRSSKB() -> Int {
    guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return -1 }
    for line in status.split(separator: "\n") where line.hasPrefix("VmHWM:") {
        return Int(line.filter { $0.isNumber }) ?? -1
    }
    return -1
}

final class SimFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func inc() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

final class SimStats: @unchecked Sendable {
    static let shared = SimStats()
    private let lock = NSLock()
    private var calls = 0
    private var active = 0
    private var maxActive = 0
    private var cancelled = 0
    private var completions = 0
    private var perSource: [String: Int] = [:]

    func begin(_ source: String) {
        lock.lock()
        calls += 1
        active += 1
        maxActive = max(maxActive, active)
        perSource[source, default: 0] += 1
        lock.unlock()
    }
    func end(cancelled flag: Bool) {
        lock.lock()
        active -= 1
        if flag { cancelled += 1 } else { completions += 1 }
        lock.unlock()
    }
    var snapshot: (calls: Int, maxActive: Int, cancelled: Int, completions: Int) {
        lock.lock(); defer { lock.unlock() }
        return (calls, maxActive, cancelled, completions)
    }
}

func sleepMillis(_ ms: UInt64) async throws {
    try await Task.sleep(nanoseconds: ms * 1_000_000)
}

func fullMetadata(code: String, source: PeachScraperSourceKind) -> PeachMediaMetadata {
    PeachMediaMetadata(
        normalizedTitle: "测试作品 \(code)",
        normalizedNumber: code,
        title: "测试作品 \(code)",
        year: "2026",
        releaseDate: "2026-12-18",
        posterURLString: "https://img.example/\(code).jpg",
        artworkURLStrings: (1...5).map { "https://img.example/\(code)-\($0).jpg" },
        actorNames: ["测试演员"],
        sourceName: source.rawValue,
        adultVerified: true,
        ageKnown: true,
        minimumPerformerAge: 18,
        confidence: 0.9
    )
}

@main
struct ScrapeSimMain {
    static func main() async {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if condition { print("  [PASS] \(message)") }
            else { print("  [FAIL] \(message)"); failures.append(message) }
        }

        Task.detached {
            try? await Task.sleep(nanoseconds: 180_000_000_000)
            let msg = "WATCHDOG TIMEOUT: 刮削模拟超过 180 秒未完成\n"
            FileHandle.standardError.write(Data(msg.utf8))
            exit(124)
        }

        print("== MOM 刮削 3000 条 Linux 代码级模拟 ==")
        print("Swift: 真实项目源码 PeachMetadataScraper.swift / PeachModels.swift（Linux 编译，-D SCRAPE_SIM 注入传输）")
        print("网络层：模拟 18 源并发/延迟/取消；非真机、非真实站点；UI/产物落盘/115 同步不在此模拟范围")
        let orderedCensored = PeachScraperSourceChain.orderedSources(for: .censored)
        check(orderedCensored.first == .javbus, "常规链首源为 JavBus 快速通道（实际 \(orderedCensored.first?.rawValue ?? "nil")）")
        check(PeachMetadataScraper.sourceConcurrency == 4, "单条刮削滑动窗口 4 源并发（实际 \(PeachMetadataScraper.sourceConcurrency)）")
        print("PeakRSS(start): \(peakRSSKB()) KB")

        PeachSettingsStore.shared.config = PeachPipelineConfig()
        PeachScrapeCacheStore.shared.clear()
        PeachScraperCooldownCenter.shared.resetAll()

        PeachScraperEngine.simHandler = { code, source, isSearch in
            let index = Int(code.split(separator: "-").last ?? "0") ?? 0
            SimStats.shared.begin(source.rawValue)
            defer { SimStats.shared.end(cancelled: Task.isCancelled) }
            let chain = PeachScraperSourceChain.orderedSources(for: .censored)
            let sourceIndex = chain.firstIndex(of: source) ?? 0

            // 非阻塞早停回归：首位源命中后，其余源故意忽略取消等待 800ms；旧版 TaskGroup 作用域会等满 800ms。
            if code == "SSIS-9001" {
                if sourceIndex == 0 {
                    try await sleepMillis(25)
                    return fullMetadata(code: code, source: source)
                }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { continuation.resume() }
                }
                throw PeachScrapeFailure.miss("模拟不可取消慢源")
            }

            // 每 25 条第 25 条：全源未命中
            if index > 0 && index % 25 == 0 {
                try await sleepMillis(20)
                if Task.isCancelled { throw PeachScrapeFailure.cancelled }
                throw PeachScrapeFailure.miss("模拟未命中")
            }
            // 每 10 条第 8 条：首个 6 源全部 miss，第 7 源（dmm）命中，验证滑动窗口补位
            if index % 10 == 8 {
                if sourceIndex < 6 {
                    try await sleepMillis(15)
                    if Task.isCancelled { throw PeachScrapeFailure.cancelled }
                    throw PeachScrapeFailure.miss("模拟首窗未命中")
                }
                if sourceIndex == 6 {
                    try await sleepMillis(70)
                    if Task.isCancelled { throw PeachScrapeFailure.cancelled }
                    return fullMetadata(code: code, source: source)
                }
                try await sleepMillis(650)
                if Task.isCancelled { throw PeachScrapeFailure.cancelled }
                throw PeachScrapeFailure.miss("模拟慢源")
            }
            // 常规：首源命中，其余慢源应被提前取消
            if sourceIndex == 0 {
                try await sleepMillis(35)
                if Task.isCancelled { throw PeachScrapeFailure.cancelled }
                return fullMetadata(code: code, source: source)
            }
            try await sleepMillis(700)
            if Task.isCancelled { throw PeachScrapeFailure.cancelled }
            throw PeachScrapeFailure.miss("模拟慢源未命中")
        }

        let total = 3000
        enum Outcome: Sendable { case success(String, Int, Bool, Int); case miss(String); case failed(String) }
        let started = Date()
        var outcomes: [Outcome] = []
        await withTaskGroup(of: Outcome.self) { group in
            var next = 0
            var active = 0
            let concurrency = 12
            func add(_ index: Int) {
                let code = String(format: "JAV-%04d", index)
                group.addTask {
                    let t0 = Date()
                    do {
                        let result = try await PeachMetadataScraper.shared.scrape(code: code, forceFresh: true)
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        let valid = !result.metadata.title.isEmpty && !result.metadata.actorNames.isEmpty && !result.metadata.posterURLString.isEmpty
                        return .success(code, result.attempts.count, result.complete && valid, ms)
                    } catch let failure as PeachScrapeFailure {
                        if case .miss = failure { return .miss(code) }
                        return .failed("\(code): \(failure.localizedDescription)")
                    } catch {
                        return .failed("\(code): \(error.localizedDescription)")
                    }
                }
            }
            while next < min(concurrency, total) { add(next); next += 1; active += 1 }
            while active > 0, let outcome = await group.next() {
                active -= 1
                outcomes.append(outcome)
                if next < total { add(next); next += 1; active += 1 }
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        let successes = outcomes.compactMap { outcome -> (String, Int, Bool, Int)? in
            if case .success(let code, let attempts, let complete, let ms) = outcome { return (code, attempts, complete, ms) }
            return nil
        }
        let misses = outcomes.filter { if case .miss = $0 { return true }; return false }.count
        let fails = outcomes.filter { if case .failed = $0 { return true }; return false }.count
        let stats = SimStats.shared.snapshot
        let maxMs = successes.map(\.3).max() ?? 0
        let avgMs = successes.isEmpty ? 0 : successes.map(\.3).reduce(0, +) / successes.count
        let normalSuccesses = successes.filter { code in
            let i = Int(code.0.split(separator: "-").last ?? "0") ?? 0
            return !(i > 0 && i % 25 == 0) && i % 10 != 8
        }
        let lateSuccesses = successes.filter { code in
            let i = Int(code.0.split(separator: "-").last ?? "0") ?? 0
            return i % 10 == 8
        }

        print(String(format: "  总耗时 %.2fs，完成=%d，成功=%d，预期未命中=%d，失败=%d，成功平均=%dms，最大=%dms", elapsed, outcomes.count, successes.count, misses, fails, avgMs, maxMs))
        print("  模拟传输：calls=\(stats.calls)，concurrentMax=\(stats.maxActive)，cancelled=\(stats.cancelled)，completions=\(stats.completions)")
        check(outcomes.count == 3000, "完成 3000 条刮削任务（实际 \(outcomes.count)）")
        check(successes.count == 2881, "成功条数 == 2881（实际 \(successes.count)）")
        check(misses == 119, "全源未命中按 miss 收敛 == 119（实际 \(misses)）")
        check(fails == 0, "无崩溃/取消泄漏/异常失败（实际 \(fails)）")
        check(successes.allSatisfy(\.2), "2881 条成功结果核心字段完整（title/演员/封面/年份/日期）")
        check(Set(successes.map(\.0)).count == 2881, "成功结果番号无重复/丢失")
        check(normalSuccesses.count == 2581, "常规命中条数 == 2581（实际 \(normalSuccesses.count)）")
        check(normalSuccesses.allSatisfy { $0.1 <= 2 }, "常规命中条目提前收尾，仅处理 <=2 个源结果（最大 \(normalSuccesses.map(\.1).max() ?? 0)）")
        check(lateSuccesses.count == 300 && lateSuccesses.allSatisfy { $0.1 >= 6 }, "晚命中 300 条均验证滑动窗口补位（尝试结果数 >=6）")
        check(stats.maxActive <= 60, "并发峰值受控 <= 60（12 任务 × 4 源 + 早停取消瞬时重叠，实际 \(stats.maxActive)）")
        check(elapsed < 70.0, "3000 条（12 并发）总耗时 < 70s（实际 \(String(format: "%.2f", elapsed))s）")

        // 缓存路径验证（额外 5 条，不改变 3000 条统计）
        print("  缓存复用验证：")
        let cacheStart = Date()
        var cacheOK = 0
        for i in 0..<5 {
            let code = String(format: "JAV-%04d", i)
            if let result = try? await PeachMetadataScraper.shared.scrape(code: code, forceFresh: false), result.attempts.contains(where: { $0.outcome == "缓存命中" }) {
                cacheOK += 1
            }
        }
        let cacheMs = Int(Date().timeIntervalSince(cacheStart) * 1000)
        check(cacheOK == 5, "缓存命中 5/5（实际 \(cacheOK)/5，耗时 \(cacheMs)ms）")
        check(cacheMs < 500, "缓存命中不触发网络，5 条 < 500ms（实际 \(cacheMs)ms）")

        // 取消传播验证：调用方取消后共享 flight 必须立刻取消内部任务，而不是等慢源跑完/返回成功。
        print("  取消传播验证：")
        let cancelTask = Task {
            try await PeachMetadataScraper.shared.scrape(code: "JAV-0008", forceFresh: true)
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
        let cancelStart = Date()
        cancelTask.cancel()
        var cancelledProperly = false
        do {
            _ = try await cancelTask.value
        } catch let failure as PeachScrapeFailure {
            if case .cancelled = failure { cancelledProperly = true }
        } catch is CancellationError {
            cancelledProperly = true
        } catch {
            cancelledProperly = false
        }
        let cancelMs = Int(Date().timeIntervalSince(cancelStart) * 1000)
        check(cancelledProperly, "取消后 scrape 抛出 cancelled（不返回成功、不伪装其它错误）")
        check(cancelMs < 500, "取消在 500ms 内返回（实际 \(cancelMs)ms，未等待慢源/提前收尾完成）")

        // 非阻塞早停验证：命中齐全后立即返回，不等待被取消但忽略取消信号的 800ms 慢源。
        print("  非阻塞早停验证：")
        let slowStart = Date()
        do {
            let slow = try await PeachMetadataScraper.shared.scrape(code: "SSIS-9001", forceFresh: true)
            let slowMs = Int(Date().timeIntervalSince(slowStart) * 1000)
            check(slow.attempts.count <= 2, "早停命中只处理 <=2 个源结果（实际 \(slow.attempts.count)）")
            check(slowMs < 300, "命中齐全后不等不可取消慢源，<300ms 返回（实际 \(slowMs)ms）")
        } catch {
            check(false, "非阻塞早停回归失败：\(error.localizedDescription)")
        }

        // 产物完整性验证：低清派生图不计入早停候选，必须凑齐至少 5 张可用剧照后再提前收尾。
        print("  产物完整性：低清剧照不触发早停验证：")
        PeachScraperEngine.simHandler = { code, source, _ in
            guard code == "SSIS-9002" else { throw PeachScrapeFailure.miss("非目标") }
            SimStats.shared.begin(source.rawValue)
            defer { SimStats.shared.end(cancelled: Task.isCancelled) }
            let chain = PeachScraperSourceChain.orderedSources(for: .censored)
            let sourceIndex = chain.firstIndex(of: source) ?? 0
            if sourceIndex == 0 {
                try await sleepMillis(10)
                var metadata = fullMetadata(code: code, source: source)
                metadata.artworkURLStrings = [
                    "https://img.example/\(code)-1.jpg",
                    "https://img.example/\(code)-2.jpg",
                    "https://img.example/\(code)-ps.jpg"
                ]
                return metadata
            }
            if sourceIndex == 1 {
                try await sleepMillis(20)
                var metadata = fullMetadata(code: code, source: source)
                metadata.artworkURLStrings = (3...7).map { "https://img.example/\(code)-\($0).jpg" }
                return metadata
            }
            try await sleepMillis(400)
            if Task.isCancelled { throw PeachScrapeFailure.cancelled }
            throw PeachScrapeFailure.miss("慢源未命中")
        }
        PeachScrapeCacheStore.shared.clear()
        do {
            let lowStart = Date()
            let low = try await PeachMetadataScraper.shared.scrape(code: "SSIS-9002", forceFresh: true)
            let lowMs = Int(Date().timeIntervalSince(lowStart) * 1000)
            let usable = low.metadata.artworkURLStrings.filter { !$0.hasSuffix("-ps.jpg") }.count
            check(low.attempts.count >= 2, "低清/不足 5 张剧照不提前收尾（实际尝试 \(low.attempts.count) 个源）")
            check(usable >= 5, "等待后续来源补齐后可用剧照 >= 5（实际 \(usable) 张）")
            check(low.earlyStopped, "补齐 5 张可用剧照后才提前收尾")
            check(lowMs < 300, "低清补齐路径不等待 400ms 慢源（实际 \(lowMs)ms）")
        } catch {
            check(false, "低清剧照早停回归失败：\(error.localizedDescription)")
        }

        // 旧版缓存失效验证：旧缓存只有一张 -ps.jpg 时不复用，回源拿到完整剧照。
        print("  产物完整性：旧版低清缓存自动失效验证：")
        let staleCalls = SimFlag()
        PeachScrapeCacheStore.shared.clear()
        var staleSeed = fullMetadata(code: "SSIS-9003", source: .makers)
        staleSeed.artworkURLStrings = ["https://img.example/SSIS-9003-ps.jpg"]
        PeachScrapeCacheStore.shared.putHit(source: .makers, code: "SSIS-9003", metadata: staleSeed)
        PeachScraperEngine.simHandler = { code, source, _ in
            guard code == "SSIS-9003" else { throw PeachScrapeFailure.miss("非目标") }
            let chain = PeachScraperSourceChain.orderedSources(for: .censored)
            let sourceIndex = chain.firstIndex(of: source) ?? 0
            if sourceIndex == 0 {
                try await sleepMillis(5)
                throw PeachScrapeFailure.miss("首源未命中")
            }
            if source == .makers {
                staleCalls.inc()
                try await sleepMillis(10)
                return fullMetadata(code: code, source: source)
            }
            throw PeachScrapeFailure.miss("其它源未命中")
        }
        do {
            let stale = try await PeachMetadataScraper.shared.scrape(code: "SSIS-9003", forceFresh: false)
            let usable = stale.metadata.artworkURLStrings.filter { !$0.hasSuffix("-ps.jpg") }.count
            check(staleCalls.count == 1, "旧版低清缓存被忽略并回源请求 makers（实际 \(staleCalls.count) 次）")
            check(!stale.attempts.contains { $0.source == "makers" && $0.outcome == "缓存命中" }, "makers 旧低清缓存不再命中")
            check(usable >= 5, "回源后补齐 >= 5 张可用剧照（实际 \(usable) 张）")
        } catch {
            check(false, "旧版低清缓存失效回归失败：\(error.localizedDescription)")
        }

        // 可靠剧照来源验证：JavBus 低清样本图不能单独触发早停，必须等 JavRanking 的可靠剧照补齐。
        print("  产物完整性：JavBus 低清样本图不单独触发早停验证：")
        PeachScraperEngine.simHandler = { code, source, _ in
            guard code == "SSIS-9004" else { throw PeachScrapeFailure.miss("非目标") }
            let chain = PeachScraperSourceChain.orderedSources(for: .censored)
            let sourceIndex = chain.firstIndex(of: source) ?? 0
            if sourceIndex == 0 {
                try await sleepMillis(10)
                var metadata = fullMetadata(code: code, source: source)
                metadata.artworkURLStrings = (1...8).map { "https://www.javbus.com/pics/sample/\(code)-\($0).jpg" }
                return metadata
            }
            if sourceIndex == 1 {
                try await sleepMillis(20)
                var metadata = fullMetadata(code: code, source: source)
                metadata.artworkURLStrings = (1...5).map { "https://c0.jdbstatic.com/samples/\(code)-\($0).jpg" }
                return metadata
            }
            try await sleepMillis(400)
            if Task.isCancelled { throw PeachScrapeFailure.cancelled }
            throw PeachScrapeFailure.miss("慢源未命中")
        }
        PeachScrapeCacheStore.shared.clear()
        do {
            let reliableStart = Date()
            let reliable = try await PeachMetadataScraper.shared.scrape(code: "SSIS-9004", forceFresh: true)
            let reliableMs = Int(Date().timeIntervalSince(reliableStart) * 1000)
            check(reliable.attempts.contains { $0.source == "javranking" && $0.outcome == "命中" }, "等待 JavRanking 可靠剧照补齐后才收尾")
            check(reliable.metadata.artworkURLStrings.contains { $0.contains("jdbstatic.com") }, "最终结果包含 JavRanking 高清剧照")
            check(reliable.earlyStopped && reliableMs < 300, "可靠剧照补齐后不等待 400ms 慢源（实际 \(reliableMs)ms）")
        } catch {
            check(false, "JavBus 低清样本图早停回归失败：\(error.localizedDescription)")
        }

        // 时间预算验证：已有完整核心元数据但剧照缺失时，到硬预算必须非阻塞返回，不等不可取消慢源。
        print("  时间预算：慢源不拖住整条验证：")
        PeachMetadataScraper.simSoftBudgetOverride = 0.12
        PeachMetadataScraper.simHardBudgetOverride = 0.20
        PeachScraperEngine.simHandler = { code, source, _ in
            guard code == "SSIS-9005" else { throw PeachScrapeFailure.miss("非目标") }
            let chain = PeachScraperSourceChain.orderedSources(for: .censored)
            let sourceIndex = chain.firstIndex(of: source) ?? 0
            if sourceIndex == 0 {
                try await sleepMillis(5)
                var metadata = fullMetadata(code: code, source: source)
                metadata.artworkURLStrings = []
                return metadata
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { continuation.resume() }
            }
            throw PeachScrapeFailure.miss("模拟不可取消慢源")
        }
        PeachScrapeCacheStore.shared.clear()
        do {
            let budgetStart = Date()
            let budget = try await PeachMetadataScraper.shared.scrape(code: "SSIS-9005", forceFresh: true)
            let budgetMs = Int(Date().timeIntervalSince(budgetStart) * 1000)
            check(budget.complete && budget.earlyStopped, "达到时间预算后返回已有完整元数据")
            check(budgetMs < 500, "时间预算不等 1.2s 慢源（实际 \(budgetMs)ms）")
            check(budget.attempts.count < 18, "时间预算未尝试完全部 18 个来源（实际 \(budget.attempts.count) 个）")
        } catch {
            check(false, "时间预算回归失败：\(error.localizedDescription)")
        }
        PeachMetadataScraper.simSoftBudgetOverride = nil
        PeachMetadataScraper.simHardBudgetOverride = nil

        // 活跃时钟验证：切后台停留 50 秒不计入刮削预算，回前台后只累计真实前台时间。
        print("  时间预算：切后台挂起不计入活跃时间验证：")
        let activeClock = PeachScrapeActiveClock.shared
        activeClock.simReset()
        let clockBaseline = activeClock.now()
        activeClock.simAdvance(seconds: 2)
        check(abs(activeClock.activeSeconds(since: clockBaseline) - 2) < 0.001, "前台 2 秒正常累计")
        activeClock.simPause()
        activeClock.simAdvance(seconds: 50)
        check(abs(activeClock.activeSeconds(since: clockBaseline) - 2) < 0.001, "切后台模拟 50 秒不计入活跃预算")
        activeClock.simResume()
        activeClock.simAdvance(seconds: 3)
        check(abs(activeClock.activeSeconds(since: clockBaseline) - 5) < 0.001, "回前台后只继续累计真实活跃 3 秒")
        activeClock.simClear()

        // 集成验证：预算 0.2s，切后台 0.35s（模拟挂起）期间不得触发预算；回前台消耗剩余活跃预算后才返回。
        print("  时间预算：切后台期间不触发硬预算验证：")
        PeachMetadataScraper.simSoftBudgetOverride = 0.12
        PeachMetadataScraper.simHardBudgetOverride = 0.20
        PeachScraperEngine.simHandler = { code, source, _ in
            guard code == "SSIS-9006" else { throw PeachScrapeFailure.miss("非目标") }
            let chain = PeachScraperSourceChain.orderedSources(for: .censored)
            let sourceIndex = chain.firstIndex(of: source) ?? 0
            if sourceIndex == 0 {
                try await sleepMillis(5)
                var metadata = fullMetadata(code: code, source: source)
                metadata.artworkURLStrings = []
                return metadata
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { continuation.resume() }
            }
            throw PeachScrapeFailure.miss("模拟不可取消慢源")
        }
        PeachScrapeCacheStore.shared.clear()
        activeClock.simReset()
        let pausedBudgetFlag = SimFlag()
        let pausedScrapeTask = Task { () -> PeachScrapeResult in
            let result = try await PeachMetadataScraper.shared.scrape(code: "SSIS-9006", forceFresh: true)
            pausedBudgetFlag.inc()
            return result
        }
        do {
            try await sleepMillis(40)
            activeClock.simPause()
            try await sleepMillis(350)
            activeClock.simAdvance(seconds: 50)
            check(pausedBudgetFlag.count == 0, "切后台挂起期间不触发硬预算")
            activeClock.simResume()
            activeClock.simAdvance(seconds: 0.25)
            let pausedResult = try await pausedScrapeTask.value
            check(pausedResult.complete && pausedResult.earlyStopped, "回前台后才按剩余活跃预算收尾")
        } catch {
            check(false, "切后台硬预算暂停回归失败：\(error.localizedDescription)")
        }
        PeachMetadataScraper.simSoftBudgetOverride = nil
        PeachMetadataScraper.simHardBudgetOverride = nil
        activeClock.simClear()

        print("PeakRSS(end): \(peakRSSKB()) KB")
        if failures.isEmpty {
            print("RESULT: PASS（3000 条代码级刮削模拟全部通过）")
            exit(0)
        } else {
            print("RESULT: FAIL（\(failures.count) 项）")
            for f in failures { print("  - \(f)") }
            exit(1)
        }
    }
}
