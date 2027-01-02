#!/usr/bin/env python3
"""在线刮削提速门禁夹具：
1) 刮削队列 12 路工作并发 + 单条 4 源滑动窗口；
2) 首源快速通道（常规/素人/未判型 JavBus 首位），减少慢源与挑战源启动；
3) 自动批量刮削关闭 MOMGate 浏览器回退，手动搜索保留回退；
4) 源任务改非结构化任务 + AsyncStream，命中齐全后立即返回，不等被取消慢源；
5) 全局断网冷却期间等待恢复，不把整批条目直接判失败；
6) 夹具自检：旧版 4 路并发、6 源窗口、withTaskGroup 结构化等待、逐源浏览器回退、
   20s/4 主机/90s 全局断网判失败必须被拦截。
"""
import pathlib
import sys


def extract_function(text: str, marker: str) -> str:
    start = text.index(marker)
    brace = text.index("{", start)
    depth = 0
    in_string = False
    escape = False
    i = brace
    while i < len(text):
        ch = text[i]
        if in_string:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_string = False
        else:
            if ch == '"':
                in_string = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return text[start:i + 1]
        i += 1
    raise ValueError(f"未找到函数结尾: {marker}")


def validate(scraper: str, support: str, http: str, memory: str, pipeline: str,
             models: str, views: str, aligned: str, sim: str,
             extra: str = "", artifacts: str = "", extractor: str = "",
             index_parser: str = "", upload: str = "") -> list:
    errors = []

    # 1) 刮削器：4 源窗口、非阻塞早停、自动不启用浏览器回退、冷却等待
    if "public static let sourceConcurrency = 4" not in scraper:
        errors.append("单条源窗口不是 4（疑似仍为旧的 6 源并发）")
    if "public static let sourceBatchSize = 4" not in scraper:
        errors.append("sourceBatchSize 未同步为 4")
    if "PeachHTTPClient.$allowBrowserFallback.withValue(isSearch)" not in scraper:
        errors.append("自动批量刮削未通过任务局部开关关闭浏览器回退")
    try:
        run_all = extract_function(scraper, "private func runAllSources(")
    except ValueError as exc:
        errors.append(str(exc))
        run_all = ""
    if run_all:
        if "withTaskGroup" in run_all:
            errors.append("早停仍用 withTaskGroup 结构化等待，会被不可取消慢源拖住")
        if "AsyncStream<OutcomeEnvelope>.makeStream(bufferingPolicy: .unbounded)" not in run_all:
            errors.append("源结果未改为无界 AsyncStream")
        if "for task in sourceTasks { task.cancel() }" not in run_all:
            errors.append("早停/停止后未取消未完成源任务")
        if "task.cancel()" in run_all and "await" in run_all.split("for task in sourceTasks")[-1][:80]:
            errors.append("取消源任务后仍在等待其返回")
        if "try await cooldown.waitUntilOnlineIfNeeded()" not in run_all:
            errors.append("全局断网冷却未等待恢复，仍会直接判失败")
        if "非阻塞返回" not in run_all:
            errors.append("早停日志未标记非阻塞返回")
        if "全部 \\(chain.count) 个来源均在冷却中或已跳过" not in run_all:
            errors.append("全源冷却未与全源未命中区分")
    if "async let" in run_all and "withThrowingTaskGroup" in run_all:
        errors.append("runAllSources 仍存在 TaskGroup 等待")

    # 2) 源链顺序与冷却阈值
    if "return [.javbus, .javranking, .makers, .fanza" not in support:
        errors.append("常规链首源不是 JavBus 快速通道")
    if "return [.javbus, .mgstage" not in support:
        errors.append("素人链首源不是 JavBus 快速通道")
    if "return [.javbus, .javdb, .javranking]" not in support:
        errors.append("未判型链首源不是 JavBus 快速通道")
    if "hosts.count >= 4" in support or "timeIntervalSince($0.date) > 20" in support or "addingTimeInterval(90)" in support:
        errors.append("全局断网阈值仍是旧的 4 主机/20s/90s")
    if "hosts.count >= 8" not in support or "now.timeIntervalSince($0.date) > 30" not in support:
        errors.append("全局断网判定未调整为 30s 内 8 个不同主机")
    if "public func waitUntilOnlineIfNeeded() async throws" not in support:
        errors.append("冷却中心缺少可取消的全局冷却等待方法")
    if "队列等待恢复，不把条目判失败" not in support:
        errors.append("全局断网日志未说明等待恢复而非判失败")

    # 3) HTTP 客户端任务局部开关
    if "@TaskLocal public static var allowBrowserFallback: Bool = true" not in http:
        errors.append("PeachHTTPClient 缺少 allowBrowserFallback TaskLocal")
    if "let browserFallbackAllowed = allowBrowserFallback && PeachHTTPClient.allowBrowserFallback" not in http:
        errors.append("挑战页分支未按任务局部开关决定是否回退浏览器")
    if "自动批量跳过 MOMGate 浏览器回退" not in http:
        errors.append("自动批量跳过浏览器回退缺少日志")
    if "PeachScrapeRuntime" in http:
        errors.append("HTTP 客户端仍引用跨文件 PeachScrapeRuntime，独立模拟器会缺符号")

    # 4) 内存并发画像
    if "private var scrapeCeiling = 12" not in memory:
        errors.append("内存画像默认天花板不是 12")
    if "let hardCeiling = max(1, min(12, configured))" not in memory:
        errors.append("内存画像仍把刮削硬上限压到 4")
    if "let reserve = 256" not in memory or "let perScrape = 32" not in memory:
        errors.append("内存画像未按 256MB 安全垫 / 32MB 每路计算并发")
    if "configured: 3" in memory:
        errors.append("内存画像初始化仍使用旧的 3 路")

    # 5) 流水线与模型
    if "private nonisolated static let scrapeWorkerCeiling = 12" not in pipeline:
        errors.append("流水线刮削工作并发天花板不是 12")
    if "min(Self.scrapeWorkerCeiling, config.maxConcurrent)" not in pipeline:
        errors.append("流水线未按配置与 12 路天花板取并发")
    if "min(4, memoryLimit)" in pipeline or "config.maxConcurrent <= 1 ? 1 : 4" in pipeline:
        errors.append("流水线仍保留旧的 4 路硬上限")
    if "AsyncStream<ProcessOutcome>.makeStream(bufferingPolicy: .bufferingNewest(16))" in pipeline:
        errors.append("流水线结果流仍用 bufferingNewest(16)，12 路并发会丢结果")
    if "AsyncStream<ProcessOutcome>.makeStream(bufferingPolicy: .unbounded)" not in pipeline:
        errors.append("流水线结果流未改为无界缓冲")
    if "刮削队列启动：待处理" not in pipeline:
        errors.append("流水线缺少刮削并发启动日志")
    if "刮削条目失败 name=" not in pipeline:
        errors.append("流水线缺少失败条目原因日志")
    if "public var maxConcurrent: Int = 12" not in models:
        errors.append("配置默认刮削并发不是 12")
    if "public var concurrencyPolicyVersion: Int = 2" not in models:
        errors.append("配置缺少并发策略版本迁移字段")
    if "storedConcurrencyPolicy < 2 && rawConcurrent > 1 && rawConcurrent <= 4" not in models:
        errors.append("旧配置 2–4 路未一次性迁移到 12 路（1 路串行需保留）")
    if "min(16, max(1, rawConcurrent))" not in models:
        errors.append("配置解码未放宽到 16 路上限")
    # 6) 设置页
    if "min(16, max(1, value))" not in views or "in: 1...16)" not in views:
        errors.append("PeachViews 刮削并发步进器未放开到 1...16")
    if "min(16, max(1, value))" not in aligned or "in: 1...16)" not in aligned:
        errors.append("PeachAlignedViews 刮削并发步进器未放开到 1...16")

    # 7) 模拟器回归
    if "let concurrency = 12" not in sim:
        errors.append("刮削模拟器未切到 12 并发")
    if "SSIS-9001" not in sim or "withCheckedContinuation" not in sim:
        errors.append("刮削模拟器缺少不可取消慢源的非阻塞早停回归")
    if "常规链首源为 JavBus 快速通道" not in sim:
        errors.append("刮削模拟器缺少首源顺序断言")
    if "命中齐全后不等不可取消慢源" not in sim:
        errors.append("刮削模拟器缺少非阻塞早停耗时断言")
    if "并发峰值受控 <= 60" not in sim:
        errors.append("刮削模拟器并发峰值断言未适配 12 任务 × 4 源")

    # 8) 刮削产物完整性：完整提取 makers 图库 + 5 张可用剧照才早停 + 旧坏缓存失效 + 全源补齐
    if "PeachMakerArtworkExtractor.sliderImageURLs(in: page, base: detail.url)" not in extra:
        errors.append("makers 未改用完整图库提取器 PeachMakerArtworkExtractor")
    if "dropLast(from.count)" in extra or "\"-ps.jpg\"" in extra:
        errors.append("makers 仍保留每个 p-slider 只取第一张 + 派生低清图")
    if "PeachText.allMatches(\"<div[^>]*class=\\\"[^\\\"]*p-slider" in extra:
        errors.append("makers 仍保留只匹配容器首图的旧正则")
    if "sliderImageURLs" not in extractor or "swiper-lazy" not in extractor or "data-original" not in extractor:
        errors.append("makers 图库提取器未覆盖 swiper-lazy/data-src/data-original")
    if "desiredStillCount = 5" not in scraper:
        errors.append("早停剧照候选门槛不是 5 张")
    if "usableStillCandidates(metadata).count < Self.desiredStillCount" not in scraper:
        errors.append("metadataReadyForEarlyStop 仍只判断 artworkURLStrings 非空，未校验 5 张可用剧照")
    if "allowEarlyStop: Bool = true" not in scraper or "if allowEarlyStop, let current = accumulated" not in scraper:
        errors.append("刮削器缺少可关闭早停的 allowEarlyStop 参数")
    if "allowEarlyStop ? \"early\" : \"full\"" not in scraper:
        errors.append("刮削 flightKey 未区分早停/全源模式")
    if "javRankingProvidedArtwork" in scraper:
        errors.append("JavRanking 提供剧照后仍丢弃后续来源剧照")
    if scraper.count("accumulated = merge(accumulated, metadata, includeArtwork: true)") < 2:
        errors.append("命中/缓存命中分支未始终合并所有来源剧照")
    if "cachedHitArtifactsUsable(metadata)" not in scraper or "忽略旧版不完整缓存" not in scraper:
        errors.append("旧版低清/不完整缓存命中未自动回源刷新")
    if "isUsableStillCandidate" not in scraper or "-ps.jpg" not in scraper:
        errors.append("剧照候选过滤未排除低清 -ps.jpg 派生图")
    if "earlyStopped: earlyStopped" not in scraper:
        errors.append("PeachScrapeResult 未回传 earlyStopped 供流水线补齐")
    if "allowEarlyStop: false" not in pipeline or "result.earlyStopped" not in pipeline:
        errors.append("流水线缺少早停产物不齐时关闭早停全源补齐")
    if "回退全源补齐" not in pipeline or "missing = fullMissing" not in pipeline:
        errors.append("流水线全源补齐全流程/回填缺失项不完整")
    if "maxStills = 5" not in artifacts:
        errors.append("产物落盘 maxStills 与 5 张剧照门槛不一致")
    if "SSIS-9002" not in sim or "低清剧照不触发早停验证" not in sim:
        errors.append("刮削模拟器缺少低清剧照不早停回归")
    if "SSIS-9003" not in sim or "旧版低清缓存自动失效验证" not in sim:
        errors.append("刮削模拟器缺少旧版低清缓存失效回归")
    if "artworkURLStrings: (1...5)" not in sim:
        errors.append("刮削模拟器 fullMetadata 夹具未提供 5 张剧照")

    # 9) JavRanking v3 列式索引 + 可靠剧照早停 + 自动批量时间预算 + 低清兜底 + 上传路径迁移
    if "PeachJavRankingIndexParser.compact(rawData: rawData)" not in support:
        errors.append("JavRanking 索引存储未接入独立 v3 解析器")
    if "columnVideos" not in index_parser or '"cols"' not in index_parser or "actorLinks" not in index_parser:
        errors.append("JavRanking v3 解析器缺少 cols 列式行/actorLinks 还原")
    if "schemaVersion 3" not in index_parser:
        errors.append("JavRanking v3 解析器缺少 schemaVersion 3 说明与兼容分支")
    if "earlyStopStillCandidates" not in scraper or "javbus.com" not in scraper:
        errors.append("早停未排除 JavBus 低清样本图，剧照可能候选够 5 张但落盘 0 张")
    if "softBudgetSeconds" not in scraper or "hardBudgetSeconds" not in scraper:
        errors.append("刮削编排缺少软/硬时间预算，慢源仍可能把单条拖到 60s 以上")
    if "budgetExpired = true" not in scraper or "刮削达到硬时间预算" not in scraper or "刮削达到软时间预算" not in scraper:
        errors.append("刮削时间预算未实际触发非阻塞返回")
    if "@TaskLocal public static var fastBatchMode: Bool = false" not in http:
        errors.append("HTTP 客户端缺少自动批量快速模式 TaskLocal")
    if "let effectiveTimeout = (fastBatch && timeout <= 20) ? min(timeout, 8) : timeout" not in http:
        errors.append("自动批量常规请求超时未压到 8 秒")
    if "PeachHTTPClient.$fastBatchMode.withValue(!isSearch)" not in scraper:
        errors.append("自动批量未启用单源单次请求快速模式")
    if "maxCandidateAttempts" not in artifacts or "stillFallbackAcceptable" not in artifacts or "低清兜底" not in artifacts:
        errors.append("剧照落盘缺少候选上限/低清兜底，可能 24 张候选长时间下载后仍 0 张")
    if "fetchTimeout: TimeInterval = 7" not in artifacts:
        errors.append("剧照单张下载超时未压到 7 秒")
    if "resolvedArtifactPath" not in upload or 'lastIndex(of: "Artifacts")' not in upload:
        errors.append("115 上传 journal 缺少容器迁移后的产物路径重建")
    if "return [.javbus, .javranking, .makers, .fanza" not in sim:
        errors.append("刮削模拟器源链顺序未同步为 JavBus→JavRanking")
    if "JavBus 低清样本图不单独触发早停验证" not in sim:
        errors.append("刮削模拟器缺少 JavBus 低清样本图不早停回归")
    if "时间预算：慢源不拖住整条验证" not in sim:
        errors.append("刮削模拟器缺少时间预算等待上限回归")
    if "simHardBudgetOverride" not in scraper:
        errors.append("刮削模拟器缺少可注入的硬时间预算覆盖")
    return errors


def self_check() -> list:
    failures = []
    old_scraper = """
    public static let sourceBatchSize = 6
    public static let sourceConcurrency = 6
    private func runAllSources(...) async throws -> PeachScrapeResult {
        await withTaskGroup(of: OutcomeEnvelope.self) { group in
            group.cancelAll()
        }
    }
    """
    old_support = """
    return [.javranking, .prestige, .faleno, .dahlia, .makers, .r18dev, .dmm, .fanza, .javbus]
    if hosts.count >= 4 { globalOfflineUntil = now.addingTimeInterval(90) }
    hosts.removeAll { now.timeIntervalSince($0.date) > 20 }
    """
    old_http = "if allowBrowserFallback { // 回退 MOMGate 浏览器通道 }"
    old_memory = "private var scrapeCeiling = 3\nlet hardCeiling = max(1, min(4, configured))\nlet reserve = 192\nlet perScrape = 96"
    old_pipeline = "let workerLimit = config.maxConcurrent <= 1 ? 1 : max(1, min(4, memoryLimit))\nAsyncStream<ProcessOutcome>.makeStream(bufferingPolicy: .bufferingNewest(16))"
    old_models = "public var maxConcurrent: Int = 3\nmaxConcurrent = min(4, max(1, raw))"
    old_views = "set: { value in settings.update { $0.maxConcurrent = min(4, max(1, value)) } }), in: 1...8)"
    old_aligned = old_views.replace("1...8", "1...2")
    old_sim = "let concurrency = 8\nif source == .javranking {"
    old_extra = """
        var slides: [String] = []
        for raw in PeachText.allMatches("<div class=\"p-slider\">[\\s\\S]*?<img class=\"swiper-lazy\" data-src=\"([^\"]+)\"", in: page) { slides.append(raw) }
        for (from, to) in [("-pl.jpg", "-ps.jpg")] where first.hasSuffix(from) {
            metadata.artworkURLStrings.insert(String(first.dropLast(from.count)) + to, at: 0)
        }
    """.replace("\\\"", "\"")

    errors = validate(old_scraper, old_support, old_http, old_memory, old_pipeline,
                      old_models, old_views, old_aligned, old_sim, old_extra)
    joined = "；".join(errors)
    expected = [
        "单条源窗口不是 4",
        "早停仍用 withTaskGroup 结构化等待",
        "常规链首源不是 JavBus 快速通道",
        "全局断网阈值仍是旧的 4 主机/20s/90s",
        "挑战页分支未按任务局部开关决定是否回退浏览器",
        "内存画像仍把刮削硬上限压到 4",
        "流水线仍保留旧的 4 路硬上限",
        "流水线结果流仍用 bufferingNewest(16)",
        "配置默认刮削并发不是 12",
        "PeachViews 刮削并发步进器未放开到 1...16",
        "PeachAlignedViews 刮削并发步进器未放开到 1...16",
        "刮削模拟器未切到 12 并发",
        "makers 仍保留每个 p-slider 只取第一张 + 派生低清图",
        "早停剧照候选门槛不是 5 张",
    ]
    for item in expected:
        if item not in joined:
            failures.append(f"夹具自检未拦截旧版实现：{item}")
    return failures


def main() -> int:
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    peach = root / "Sources/MOMPeach"
    scraper = (peach / "PeachMetadataScraper.swift").read_text(encoding="utf-8")
    support = (peach / "PeachScraperSupport.swift").read_text(encoding="utf-8")
    http = (peach / "PeachHTTPClient.swift").read_text(encoding="utf-8")
    memory = (peach / "PeachMemoryGovernor.swift").read_text(encoding="utf-8")
    pipeline = (peach / "PeachPipelineService.swift").read_text(encoding="utf-8")
    models = (peach / "PeachModels.swift").read_text(encoding="utf-8")
    views = (peach / "PeachViews.swift").read_text(encoding="utf-8")
    aligned = (peach / "PeachAlignedViews.swift").read_text(encoding="utf-8")
    sim = (root / "tools/scrape_sim/main.swift").read_text(encoding="utf-8")
    sim += (root / "tools/scrape_sim/ScrapeSimShims.swift").read_text(encoding="utf-8")
    extra = (peach / "PeachScraperEngineExtra.swift").read_text(encoding="utf-8")
    artifacts = (peach / "PeachScrapeArtifacts.swift").read_text(encoding="utf-8")
    extractor = (peach / "PeachMakerArtworkExtractor.swift").read_text(encoding="utf-8")
    index_parser = (peach / "PeachJavRankingIndexParser.swift").read_text(encoding="utf-8")
    upload = (peach / "Peach115UploadCoordinator.swift").read_text(encoding="utf-8")

    errors = validate(scraper, support, http, memory, pipeline, models, views, aligned, sim,
                      extra, artifacts, extractor, index_parser, upload)
    self_failures = self_check()
    if errors or self_failures:
        print("RESULT: FAIL")
        for item in errors + self_failures:
            print("  - " + item)
        return 1
    print("RESULT: PASS — 刮削提速门禁通过")
    print("  · 队列 12 路并发（内存画像 32MB/路、压力模式 1 路）；单条 4 源滑动窗口")
    print("  · 常规/素人/未判型首源 JavBus 快速通道；自动批量关闭浏览器回退，手动搜索保留")
    print("  · 源任务非结构化 + 无界 AsyncStream，命中齐全立即返回；全局冷却等待恢复不判失败")
    print("  · 产物完整性：makers 全图库提取、低清 -ps.jpg 过滤、可靠剧照 5 张才早停、旧坏缓存回源")
    print("  · v3 索引：JavRanking search-index schemaVersion 3 列式 videos 行数组解析 + JavRanking 快速通道第二顺位")
    print("  · 时长上限：自动批量单源单次请求/8s 超时 + 软/硬时间预算 + 剧照候选上限/低清兜底 + 上传容器路径重建")
    print("  · 夹具自检：旧版 4 路/6 源/TaskGroup/逐源回退/20s 全局断网/首图派生低清图写法均已被拦截")
    return 0


if __name__ == "__main__":
    sys.exit(main())