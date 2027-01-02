import Foundation

// 本项目真实源码 3000 条 STRM 读取 / 上传仿真：
// - 读取：PeachMediaScanner.scanCloud115 + PeachSTRMIndexReader + PeachLibraryStore.upsertScanResults
// - 上传：PeachSTRMIndexGenerator + PeachSTRMIndexPlanner + PeachSTRMIndexTransport.upload + PeachSTRMUploadPacer
// 网络与文件路径由 SimShims.swift 模拟；速率/批量/并发/内存与 App 内使用同一份项目实现。

func rssKB() -> Int {
    guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return 0 }
    for line in text.components(separatedBy: .newlines) {
        if line.hasPrefix("VmRSS:") {
            return Int(line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }[1]) ?? 0
        }
    }
    return 0
}

func peakRSSKB() -> Int {
    guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return 0 }
    for line in text.components(separatedBy: .newlines) {
        if line.hasPrefix("VmHWM:") {
            return Int(line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }[1]) ?? 0
        }
    }
    return 0
}

var failures: [String] = []
func check(_ condition: Bool, _ message: String) {
    if condition { print("  ✓ \(message)") } else { print("  ✗ \(message)"); failures.append(message) }
}

func makeLibrary(count: Int) -> (items: [PeachLibraryItem], tasks: [PeachUploadTask], writebacks: [String: PeachSTRMWriteback]) {
    var items: [PeachLibraryItem] = []
    var tasks: [PeachUploadTask] = []
    var writebacks: [String: PeachSTRMWriteback] = [:]
    items.reserveCapacity(count)
    let now = Date()
    for i in 0..<count {
        let code = String(format: "SIM-%04d", i + 1001)
        let originalDir = String(700_000_000 + i)
        let complete = i < count / 2
        let record = PeachMediaRecord(
            source: .cloud115,
            path: "/MOM_SOURCE/\(code).mp4",
            name: "\(code).mp4",
            fileExtension: "mp4",
            bytes: 2_000_000_000,
            directoryIdentifier: originalDir,
            remoteIdentifier: "vid-\(i)",
            remotePickCode: "pc-vid-\(i)",
            accountID: "acc-sim"
        )
        var meta = PeachMediaMetadata()
        meta.normalizedNumber = code
        meta.title = complete ? "Title \(code)" : ""
        let status: PeachMediaStatus = complete ? .scraped : .unscraped
        items.append(PeachLibraryItem(record: record, metadata: meta, status: status, updatedAt: now.addingTimeInterval(Double(-i)), needsMetadataHydration: false))
        if complete {
            let names = ["\(code).nfo", "\(code).jpg", "\(code)-01.jpg", "\(code)-02.jpg", "\(code)-03.jpg"]
            let files = names.map { "/tmp/artifacts/\($0)" }
            tasks.append(PeachUploadTask(recordID: record.id, accountID: "acc-sim", code: code, sourceFolderID: record.directoryIdentifier, targetFolderID: originalDir, videoRemoteID: record.remoteIdentifier, videoName: record.name, files: files, state: .completed, createdAt: now.addingTimeInterval(Double(-i)), updatedAt: now.addingTimeInterval(Double(-i))))
            writebacks[record.id] = PeachSTRMWriteback(recordID: record.id, accountID: "acc-sim", code: code, targetFolderID: originalDir, artifactFileNames: names)
        }
    }
    return (items, tasks, writebacks)
}

func runRead() async {
    print("== 读取阶段：3000 个 .strm 映射单（项目真实扫描器/读取器/入库逻辑） ==")
    let world = SimSTRMWorld.shared
    world.reset(.read)
    world.seedSTRM(count: 3000, completeCount: 1500)
    let beforeRSS = rssKB()
    var config = PeachPipelineConfig()
    // STRM 模拟世界在进程内会被重置两次；关闭增量快照以保证第二次重置后有确定的 10 条有效映射。
    config.incrementalScanEnabled = false
    let scanner = PeachMediaScanner.shared
    let start = Date()
    do {
        let records = try await scanner.scanCloud115(config: config, progress: { _ in }, onBatch: { _ in })
        let elapsed = Date().timeIntervalSince(start)
        let metrics = world.metrics()
        let afterRSS = rssKB()
        let peak = peakRSSKB()
        print(String(format: "  扫描耗时 %.2f s · RSS %d → %d KB · Peak %d KB", elapsed, beforeRSS, afterRSS, peak))
        print("  统计：browse=\(metrics.browseCalls) 批量取链=\(metrics.batchResolveCalls) 单文件取链=\(metrics.singleResolveCalls) 下载=\(metrics.downloadCalls)")
        check(records.count == 3000, "扫描解析有效映射 3000 条（实际 \(records.count)）")
        check(metrics.browseCalls == 3, "平铺目录 3000 文件按 1000/页仅列 3 次（实际 \(metrics.browseCalls)）")
        check(metrics.batchResolveCalls == 75, "3000 个 .strm 批量取链 75 次（40/批，实际 \(metrics.batchResolveCalls)）")
        check(metrics.singleResolveCalls == 0, "无单文件取链回退（实际 \(metrics.singleResolveCalls)）")
        check(metrics.downloadCalls == 3000, "仅通过 CDN 下载 3000 个文本映射单（实际 \(metrics.downloadCalls)）")
        check(records.filter { $0.isSTRMIndexOnly }.count == 3000, "3000 条全部标记 isSTRMIndexOnly")
        check(records.allSatisfy { $0.remotePickCode.isEmpty && $0.remoteIdentifier.isEmpty }, "全部不保留 .strm 文件 pickcode/fileID，不能误走播放")
        check(records.allSatisfy { $0.fileExtension == "strm" && !$0.directoryIdentifier.isEmpty }, "全部记录原视频 115 目录且扩展名=strm")
        check(records.filter { $0.scanArtifactsComplete }.count == 1500, "complete=1 且产物满足配置 → 1500 条已入库（实际 \(records.filter { $0.scanArtifactsComplete }.count)）")
        check(records.filter { !$0.scanArtifactsComplete }.count == 1500, "complete=0 → 1500 条待刮削")
        let sampleCode = "SIM-1500"
        let sampleDir = world.originalDirectory(code: sampleCode)
        let sample = records.first { $0.name == "\(sampleCode).strm" }
        check(sample?.directoryIdentifier == sampleDir && sample?.strmOriginalDirectoryID == sampleDir, "original_dir 正确映射为条目水化目录")

        await MainActor.run {
            let store = PeachLibraryStore.shared
            store.replaceAll([])
            let result = store.upsertScanResults(records: records)
            print("  入库分流：入库 \(result.imported)（直接可用 \(result.ready)）· 待刮削 \(result.pending)")
            check(result.ready == 1500 && result.pending == 1500, "入库分流 = 1500 已入库 / 1500 待刮削")
            check(store.scrapedItems.count == 1500 && store.unscrapedItems.count == 1500, "媒体库状态计数正确")
            check(store.hydrationItems.count == 1500, "1500 条已入库进入待水化")
        }
    } catch {
        check(false, "读取扫描异常：\(error.localizedDescription)")
    }

    // 无效 .strm 忽略测试
    world.reset(.read)
    world.seedSTRM(count: 10, completeCount: 5, invalidCount: 2)
    do {
        let small = try await PeachMediaScanner.shared.scanCloud115(config: config, progress: { _ in })
        check(small.count == 10, "无效/垃圾 .strm 被忽略，仅保留 10 条有效映射（实际 \(small.count)）")
    } catch {
        check(false, "无效映射测试异常：\(error.localizedDescription)")
    }

    // 严格挂载场景：只挂业务目录 4567、未显式挂 MOM_STRM 时，绝不自动去扫 115 根目录 /MOM_STRM。
    world.reset(.read)
    world.seedSTRM(count: 3, completeCount: 2)
    var strictConfig = PeachPipelineConfig()
    strictConfig.videoExtensions = ["mp4"]
    strictConfig.incrementalScanEnabled = true
    Peach115AccountStore.shared.simulateOnlyBusinessMount = true
    do {
        let strict = try await PeachMediaScanner.shared.scanCloud115(config: strictConfig, progress: { _ in })
        check(strict.isEmpty, "只挂业务目录 4567 时严格不扫描 /MOM_STRM（实际返回 \(strict.count) 条）")
        check(world.metrics().rootBrowseCalls == 0, "严格挂载时不再访问 115 根目录（实际 \(world.metrics().rootBrowseCalls) 次）")
        check(world.metrics().downloadCalls == 0, "严格挂载时不会下载未挂载目录的 .strm（实际 \(world.metrics().downloadCalls) 次）")
    } catch {
        check(false, "严格挂载测试异常：\(error.localizedDescription)")
    }
    Peach115AccountStore.shared.simulateOnlyBusinessMount = false

    // 显式挂载 MOM_STRM 后：增量读取新增映射单；未变化映射复用上次解析结果。
    world.reset(.read)
    world.seedSTRM(count: 3, completeCount: 2)
    do {
        let first = try await PeachMediaScanner.shared.scanCloud115(config: strictConfig, progress: { _ in })
        check(first.count == 3, "显式挂载 /MOM_STRM 时读取 3 条（实际 \(first.count)）")
        check(first.allSatisfy { $0.isSTRMIndexOnly && $0.path.hasPrefix("MOM_STRM/") }, "显式 MOM_STRM 挂载的映射记录路径与仅索引标记正确")
        check(world.metrics().downloadCalls == 3, "首次 3 条映射单均下载解析（实际 \(world.metrics().downloadCalls)）")

        world.appendSTRM(code: "SIM-9001", originalDir: "799900001", complete: true)
        let second = try await PeachMediaScanner.shared.scanCloud115(config: strictConfig, progress: { _ in })
        check(second.count == 4, "显式挂载增量扫描后新增 SIM-9001 被读取，共 4 条（实际 \(second.count)）")
        check(second.contains { $0.name == "SIM-9001.strm" && $0.isSTRMIndexOnly && $0.scanArtifactsComplete }, "新增 STRM 映射单进入已入库待水化")
        check(world.metrics().downloadCalls == 4, "未变化的 3 条复用上次映射，仅下载新增 1 条（累计下载 \(world.metrics().downloadCalls)）")
    } catch {
        check(false, "显式 MOM_STRM 增量读取测试异常：\(error.localizedDescription)")
    }

    // 限速器真实常量与逻辑自检
    let defaultPacer = PeachSTRMUploadPacer()
    let gaps = (defaultPacer.initGap, defaultPacer.commitGap, defaultPacer.pauseSeconds)
    check(gaps.0 == 2.0 && gaps.1 == 0.05 && gaps.2 == 120.0, "上传闸门默认 2s/0.05s/120s（实际 \(gaps.0)/\(gaps.1)/\(gaps.2)）")
    let p = PeachSTRMUploadPacer(initGap: 0.08, commitGap: 0, pauseSeconds: 0)
    let gapStart = Date()
    await p.waitForInitSlot()
    await p.waitForInitSlot()
    await p.waitForInitSlot()
    let gapElapsed = Date().timeIntervalSince(gapStart)
    check(gapElapsed >= 0.13, String(format: "init 槽位串行间隔实测 %.3f s（理论 ≥0.16 s）", gapElapsed))
    await defaultPacer.enterCooldown(retryAfter: 0.05)
    let remaining = await defaultPacer.cooldownRemaining
    check(remaining > 100, "enterCooldown 默认进入约 120s 冷却（实际 \(Int(remaining))s）")
    await defaultPacer.enterCooldown(retryAfter: 0.0)
    // 不再等 120 秒；仅验证剩余冷却被延长/锁定即可退出进程。
    print("  读取阶段结束 RSS=\(rssKB()) KB · Peak=\(peakRSSKB()) KB")
}

func runUpload() async {
    print("== 上传阶段：3000 个 .strm 平铺映射单（项目真实生成/计划/传输逻辑） ==")
    let world = SimSTRMWorld.shared
    world.reset(.upload)
    let (items, tasks, writebacks) = makeLibrary(count: 3000)
    var config = PeachPipelineConfig()
    config.strmIncludeIncomplete = true
    config.artifactConfig.scrapePoster = true
    config.artifactConfig.scrapeStill = true
    let existing: [PeachSTRMIndexEntry] = []
    let beforeRSS = rssKB()
    let genStart = Date()
    let entries = PeachSTRMIndexGenerator.buildEntries(
        items: items,
        uploadTasks: tasks,
        writebacks: writebacks,
        localKindsByCode: [:],
        config: config,
        accountUIDByID: ["acc-sim": "uid-sim"],
        existing: existing
    )
    let staging = PeachPaths.root.appendingPathComponent("STRMIndex", isDirectory: true)
    let staged = try! PeachSTRMIndexGenerator.stage(entries: entries, in: staging)
    let genElapsed = Date().timeIntervalSince(genStart)
    print(String(format: "  生成 + 落盘 3000 个 .strm 耗时 %.3f s · RSS %d → %d KB", genElapsed, beforeRSS, rssKB()))
    check(staged.count == 3000, "生成 3000 个 .strm 映射单（实际 \(staged.count)）")
    check(staged.filter { $0.complete }.count == 1500, "1500 complete=1（实际 \(staged.filter { $0.complete }.count)）")
    check(staged.filter { !$0.complete }.count == 1500, "1500 complete=0（实际 \(staged.filter { !$0.complete }.count)）")
    check(staged.allSatisfy { $0.fileName.hasSuffix(".strm") && $0.fileName == "\($0.code).strm" }, "全部平铺命名为 <番号>.strm")
    check(staged.allSatisfy { $0.isPendingUpload }, "首次生成全部待上传（3000）")
    let diskNames = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
    let strmFiles = diskNames.filter { $0.hasSuffix(".strm") }
    let totalBytes = strmFiles.compactMap { try? FileManager.default.attributesOfItem(atPath: staging.appendingPathComponent($0).path)[.size] as? NSNumber }.reduce(0) { $0 + $1.intValue }
    print("  暂存目录：\(strmFiles.count) 个 .strm · 总大小 \(totalBytes / 1024) KB（平均 \(strmFiles.isEmpty ? 0 : totalBytes / strmFiles.count) B/个）")
    check(strmFiles.count == 3000, "暂存目录只有 3000 个 .strm（实际 \(strmFiles.count)）")
    let sampleText = try! String(contentsOf: staging.appendingPathComponent("SIM-1001.strm"), encoding: .utf8)
    check(sampleText.contains("code=SIM-1001") && sampleText.contains("original_dir=700000000") && sampleText.contains("complete=1") && !sampleText.lowercased().contains("pickcode") && !sampleText.lowercased().contains("http"), "映射单字段正确且不含播放 URL/pickcode")
    let incompleteText = try! String(contentsOf: staging.appendingPathComponent("SIM-2501.strm"), encoding: .utf8)
    check(incompleteText.contains("complete=0"), "待刮削映射单 complete=0")

    let pacer = PeachSTRMUploadPacer(initGap: 0, commitGap: 0, pauseSeconds: 0.2)
    let upStart = Date()
    let first = await PeachSTRMIndexTransport.upload(
        entries: staged,
        stagingDirectory: staging,
        accountID: "acc-sim",
        directoryID: world.remoteDirectoryID,
        remoteFiles: [],
        client: PeachSTRMRealClientAdapter(),
        pacer: pacer,
        progress: nil
    )
    let upElapsed = Date().timeIntervalSince(upStart)
    let m1 = world.metrics()
    print(String(format: "  首次上传 3000 个耗时 %.2f s · RSS %d → %d KB · Peak %d KB", upElapsed, beforeRSS, rssKB(), peakRSSKB()))
    print("  统计：prepare=\(m1.prepareCalls) commit=\(m1.commitCalls) failed=\(first.failed.count) uploaded=\(first.uploaded.count) skipped=\(first.skipped.count) remote=\(m1.remoteFileCount)")
    check(first.rateLimited == false && first.failed.isEmpty, "首次上传无 405/429 且无失败")
    check(first.uploaded.count == 3000, "首次上传 3000 个（实际 \(first.uploaded.count)）")
    check(m1.commitCalls == 3000, "OSS commit 3000 次（实际 \(m1.commitCalls)）")
    check(m1.prepareCalls <= 2, "可复用票据只初始化 ≤2 次（实际 \(m1.prepareCalls)）")
    check(m1.remoteFileCount == 3000, "远端 /MOM_STRM 共 3000 个文件")

    // 幂等重传：远端 SHA1 相同 → 全部跳过，0 次上传请求
    let second = await PeachSTRMIndexTransport.upload(
        entries: staged,
        stagingDirectory: staging,
        accountID: "acc-sim",
        directoryID: world.remoteDirectoryID,
        remoteFiles: world.remoteSnapshot(),
        client: PeachSTRMRealClientAdapter(),
        pacer: PeachSTRMUploadPacer(initGap: 0, commitGap: 0, pauseSeconds: 0.2),
        progress: nil
    )
    let m2 = world.metrics()
    check(second.uploaded.isEmpty && second.skipped.count == 3000, "二次上传全部 SHA1 命中跳过：0 上传 / 3000 跳过")
    check(m2.prepareCalls == m1.prepareCalls && m2.commitCalls == m1.commitCalls, "二次上传 0 次 prepare / 0 次 commit")
    check(m2.remoteFileCount == 3000, "二次上传后仍 3000 个文件，无重复")

    // 覆盖更新 1 个变化项：先删旧再上传新，避免同名重复
    let changed = PeachSTRMMapping(code: "SIM-1001", originalDirectoryID: "799999999", nfo: true, poster: true, stills: 3, complete: true, accountUID: "uid-sim")
    let changedData = Data(changed.text.utf8)
    try! changedData.write(to: staging.appendingPathComponent("SIM-1001.strm"), options: .atomic)
    var changedEntries = staged
    let ci = changedEntries.firstIndex { $0.code == "SIM-1001" }!
    changedEntries[ci].originalDirectoryID = "799999999"
    changedEntries[ci].contentDigest = PeachHash.sha1Hex(data: changedData)
    changedEntries[ci].uploadedDigest = ""
    let third = await PeachSTRMIndexTransport.upload(
        entries: changedEntries,
        stagingDirectory: staging,
        accountID: "acc-sim",
        directoryID: world.remoteDirectoryID,
        remoteFiles: world.remoteSnapshot(),
        client: PeachSTRMRealClientAdapter(),
        pacer: PeachSTRMUploadPacer(initGap: 0, commitGap: 0, pauseSeconds: 0.2),
        progress: nil
    )
    let m3 = world.metrics()
    check(third.uploaded.count == 1 && third.skipped.count == 2999 && third.deletedCount == 1, "内容变化仅替换 1 个：上传 1 / 跳过 2999 / 删旧 1（实际 \(third.uploaded.count)/\(third.skipped.count)/\(third.deletedCount)）")
    check(m3.remoteFileCount == 3000, "替换后目录仍 3000 个，无同名重复（实际 \(m3.remoteFileCount)）")

    // 405/429 熔断测试（小样本）：立即停、剩余保留待上传、进入冷却
    let small = Array(staged.prefix(5))
    world.reset(.upload)
    world.setRateLimit(prepareOnCall: 1)
    let fastPacer = PeachSTRMUploadPacer(initGap: 0, commitGap: 0, pauseSeconds: 0.2)
    let limited = await PeachSTRMIndexTransport.upload(
        entries: small,
        stagingDirectory: staging,
        accountID: "acc-sim",
        directoryID: world.remoteDirectoryID,
        remoteFiles: [],
        client: PeachSTRMRealClientAdapter(),
        pacer: fastPacer,
        progress: nil
    )
    let m4 = world.metrics()
    let cooldown = await fastPacer.cooldownRemaining
    check(limited.rateLimited == true, "prepare 返回 429 时 rateLimited=true")
    check(m4.commitCalls == limited.uploaded.count && m4.commitCalls <= 1, "429 后停止派发新任务；仅允许至多 1 个已在途并发提交完成并如实入账（commit=\(m4.commitCalls)，uploaded=\(limited.uploaded.count)）")
    check(cooldown > 0, "429 后进入冷却（剩余 \(String(format: "%.2f", cooldown))s）")
    check(limited.failed.isEmpty, "429 不计入失败；剩余保留待上传")
    check(PeachSTRMIndexError.isRateLimit(PeachError.network(405, "prepare 405")) && PeachSTRMIndexError.isRateLimit(PeachError.network(429, "prepare 429")), "真实客户端 prepare 405/429 会进入限流分支")
    print("  上传阶段结束 RSS=\(rssKB()) KB · Peak=\(peakRSSKB()) KB")
}


func runUploadRate() async {
    print("== 上传节流实测：3000 条按项目默认节流器（init 2s / OSS commit 0.05s / 冷 120s） ==")
    let world = SimSTRMWorld.shared
    world.reset(.upload)
    let (items, tasks, writebacks) = makeLibrary(count: 3000)
    var config = PeachPipelineConfig()
    config.strmIncludeIncomplete = true
    let entries0 = PeachSTRMIndexGenerator.buildEntries(items: items, uploadTasks: tasks, writebacks: writebacks, localKindsByCode: [:], config: config, accountUIDByID: ["acc-sim": "uid-sim"], existing: [])
    let staging = PeachPaths.root.appendingPathComponent("STRMIndexRate", isDirectory: true)
    let staged = try! PeachSTRMIndexGenerator.stage(entries: entries0, in: staging)
    let rssBefore = rssKB()
    let start = Date()
    let outcome = await PeachSTRMIndexTransport.upload(entries: staged, stagingDirectory: staging, accountID: "acc-sim", directoryID: world.remoteDirectoryID, remoteFiles: [], client: PeachSTRMRealClientAdapter(), pacer: PeachSTRMUploadPacer(), progress: nil)
    let elapsed = Date().timeIntervalSince(start)
    let m = world.metrics()
    print(String(format: "  默认节流 3000 条耗时 %.2f s · RSS %d → %d KB · Peak %d KB", elapsed, rssBefore, rssKB(), peakRSSKB()))
    print("  统计：prepare=\(m.prepareCalls) commit=\(m.commitCalls) uploaded=\(outcome.uploaded.count) failed=\(outcome.failed.count) remote=\(m.remoteFileCount)")
    check(outcome.uploaded.count == 3000 && outcome.failed.isEmpty, "默认节流下 3000 条全部上传成功")
    check(m.prepareCalls == 1, "票据可复用时仅 1 次 prepare（实际 \(m.prepareCalls)）")
    check(elapsed >= 145, String(format: "3000 次 OSS commit 按 0.05s 排队耗时 %.2f s（理论 ≥149.95s）", elapsed))
}

@main
struct Entry {
    static func main() async {
        let mode = CommandLine.arguments.dropFirst().first ?? "read"
        if mode == "upload" {
            await runUpload()
        } else if mode == "rate" {
            await runUploadRate()
        } else {
            await runRead()
        }
        print("PeakRSS(end): \(peakRSSKB()) KB")
        if failures.isEmpty {
            print("RESULT: PASS — 0 断言失败")
            exit(0)
        } else {
            print("RESULT: FAIL — \(failures.count) 项失败：")
            for f in failures { print("  - \(f)") }
            exit(1)
        }
    }
}
