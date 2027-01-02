import Foundation
import Glibc

func peakRSSKB() -> Int {
    guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return -1 }
    for line in status.split(separator: "\n") where line.hasPrefix("VmHWM:") {
        let digits = line.filter { $0.isNumber }
        return Int(digits) ?? -1
    }
    return -1
}

func checkpointExists() -> Bool {
    FileManager.default.fileExists(atPath: PeachPaths.databaseFile("scan-checkpoint-115.json").path)
}

@main
struct ScanSimMain {
    static func main() async {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if condition { print("  [PASS] \(message)") }
            else { print("  [FAIL] \(message)"); failures.append(message) }
        }

        // 全程 180 秒看门狗：任何挂起/死锁直接结束进程并返回 124，绝不无限等待。
        Task.detached {
            try? await Task.sleep(nanoseconds: 180_000_000_000)
            let msg = "WATCHDOG TIMEOUT: 模拟超过 180 秒未完成，判定挂起\n"
            FileHandle.standardError.write(Data(msg.utf8))
            exit(124)
        }

        print("== MOM 扫描 3000 条 Linux 代码级模拟 ==")
        print("Swift: 真实项目源码 PeachMediaScanner.swift / PeachModels.swift / PeachFilenameCodeRules.swift / PeachLibraryStore.swift")
        print("网络层：SimWorld 模拟 115（每请求 0.1ms，绕过线上 2s 限速）；UI/真机不在本模拟范围")
        print("PeakRSS(start): \(peakRSSKB()) KB")

        var config = PeachPipelineConfig()
        config.fileSource = "cloud115"
        config.pageSize = 500
        config.qps = 10
        config.qpm = 600
        // 现有方向性用例统一按全量模式跑；增量模式由后面的 Case 6/7 专门覆盖。
        config.incrementalScanEnabled = false

        // 用例 1：根目录 3000 个子目录，每目录 1 条视频（与真机 3361 目录结构一致）
        do {
            print("\n[Case 1] dirs3000：根目录 3000 个子目录 × 1 条视频")
            if FileManager.default.fileExists(atPath: PeachPaths.databaseFile("scan-checkpoint-115.json").path) {
                try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json"))
            }
            SimWorld.shared.configure(.dirs3000)
            let metrics = SimMetrics()
            let start = Date()
            let records = try await PeachMediaScanner.shared.scan(
                config: config,
                progress: { metrics.progress($0) },
                onBatch: { metrics.batch($0) },
                onJunkResults: { metrics.recordJunk($0) }
            )
            let elapsed = Date().timeIntervalSince(start)
            let snap = metrics.snapshot
            let uniqueScanIDs = Set(records.map(\.id)).count
            print(String(format: "  耗时 %.2fs，records=%d，唯一ID=%d，progress=%d，batch=%d，batched=%d，maxBatch=%d，browseCalls=%d",
                         elapsed, records.count, uniqueScanIDs, snap.progressCount, snap.batchCount, snap.batchedRecords, snap.maxBatch, SimWorld.shared.browseCallCount))
            check(records.count == 3000, "扫描记录数 == 3000（实际 \(records.count)）")
            check(uniqueScanIDs == 3000, "扫描记录 ID 去重 == 3000（实际 \(uniqueScanIDs)）")
            check(snap.maxFound == 3000, "最终进度 found == 3000（实际 \(snap.maxFound)）")
            check(metrics.maxDiscoveredValue == 3001, "根目录分页期间已发现目录实时累计到 3001（挂载根 + 3000 子目录，实际 \(metrics.maxDiscoveredValue)）")
            check(snap.batchedRecords == 3000 && snap.uniqueBatchedIDs == 3000, "onBatch 汇总 == 3000 且去重 3000（实际 \(snap.batchedRecords)/\(snap.uniqueBatchedIDs)）")
            check(SimWorld.shared.browseCallCount == 3006, "列目录请求数 == 3006（根 6 页 + 3000 子目录，实际 \(SimWorld.shared.browseCallCount)）")
            check(metrics.junkSnapshot?.directoryCount == 3001 && metrics.junkSnapshot?.candidates.isEmpty == true,
                  "常规扫描直接发布垃圾结果：3001 个目录、0 候选，无额外目录扫描")
            check(snap.last?.junkScanCompleted == true && snap.last?.junkCandidateCount == 0,
                  "最终进度明确标记垃圾识别完成，即使候选为 0")
            check(SimWorld.shared.browseCallCount == 3006, "垃圾识别后列目录请求仍为 3006，不重复扫描")
            check(snap.last?.found == 3000, "最后一条进度 found == 3000")
            check(!checkpointExists(), "扫描成功后断点文件已清理")
            check(records.allSatisfy { !$0.name.isEmpty && $0.bytes > 0 }, "记录字段有效（name/bytes 非空）")
        } catch {
            print("  [FAIL] dirs3000 抛出异常：\(error)")
            failures.append("dirs3000 error: \(error)")
        }

        // 用例 2：单目录 6 页 × 500 条共 3000 条视频
        var pageRecords: [PeachMediaRecord] = []
        do {
            print("\n[Case 2] pages3000：单目录 6 页 × 500 条视频")
            SimWorld.shared.configure(.pages3000)
            let metrics = SimMetrics()
            let start = Date()
            pageRecords = try await PeachMediaScanner.shared.scan(
                config: config,
                progress: { metrics.progress($0) },
                onBatch: { metrics.batch($0) }
            )
            let elapsed = Date().timeIntervalSince(start)
            let snap = metrics.snapshot
            let uniqueScanIDs = Set(pageRecords.map(\.id)).count
            print(String(format: "  耗时 %.2fs，records=%d，唯一ID=%d，progress=%d，batch=%d，batched=%d，maxBatch=%d，browseCalls=%d",
                         elapsed, pageRecords.count, uniqueScanIDs, snap.progressCount, snap.batchCount, snap.batchedRecords, snap.maxBatch, SimWorld.shared.browseCallCount))
            check(pageRecords.count == 3000, "扫描记录数 == 3000（实际 \(pageRecords.count)）")
            check(uniqueScanIDs == 3000, "扫描记录 ID 去重 == 3000（实际 \(uniqueScanIDs)）")
            check(snap.maxFound == 3000, "最终进度 found == 3000（实际 \(snap.maxFound)）")
            check(snap.batchCount == 1 && snap.maxBatch == 3000, "6 页聚合为 1 批 3000 条（实际 batch=\(snap.batchCount), maxBatch=\(snap.maxBatch)）")
            check(snap.batchedRecords == 3000 && snap.uniqueBatchedIDs == 3000, "onBatch 汇总 == 3000 且去重 3000")
            check(SimWorld.shared.browseCallCount == 6, "列目录请求数 == 6（实际 \(SimWorld.shared.browseCallCount)）")
            check(!checkpointExists(), "扫描成功后断点文件已清理")
        } catch {
            print("  [FAIL] pages3000 抛出异常：\(error)")
            failures.append("pages3000 error: \(error)")
        }

        // 用例 3：真实 PeachLibraryStore 批量入库 3000 条 + 幂等重放 + 落盘校验
        await MainActor.run {
            print("\n[Case 3] PeachLibraryStore.upsertBatch(3000) + flushSave + 重读校验")
            let store = PeachLibraryStore.shared
            store.replaceAll([])
            guard pageRecords.count == 3000 else {
                print("  [FAIL] 前序扫描记录不足，跳过入库校验")
                failures.append("library test skipped: records=\(pageRecords.count)")
                return
            }
            let start = Date()
            store.upsertBatch(records: pageRecords, status: .unscraped, immediateSave: true)
            let firstMs = Date().timeIntervalSince(start) * 1000
            print(String(format: "  首次批量入库 3000 条（含同步 JSON 落盘）耗时 %.1f ms，items=%d", firstMs, store.items.count))
            check(store.items.count == 3000, "入库后 items.count == 3000（实际 \(store.items.count)）")
            check(Set(store.items.map(\.id)).count == 3000, "入库后 ID 去重 == 3000")
            check(firstMs < 15_000, "3000 条批量入库+落盘 < 15s（实际 \(String(format: "%.1f", firstMs)) ms）")

            let dupStart = Date()
            store.upsertBatch(records: pageRecords, status: .unscraped, immediateSave: true)
            let dupMs = Date().timeIntervalSince(dupStart) * 1000
            print(String(format: "  重复批量重放 3000 条耗时 %.1f ms，items=%d", dupMs, store.items.count))
            check(store.items.count == 3000, "重复批次后 items.count 仍 == 3000（实际 \(store.items.count)）")
            check(dupMs < 15_000, "3000 条重复批次+落盘 < 15s（实际 \(String(format: "%.1f", dupMs)) ms）")

            let url = PeachPaths.databaseFile("peach-library.json")
            let reloaded = PeachJSON.load([PeachLibraryItem].self, from: url)
            check(reloaded?.count == 3000, "落盘 JSON 重读 == 3000（实际 \(reloaded?.count ?? -1)）")
            check(Set(reloaded?.map(\.id) ?? []).count == 3000, "落盘 JSON 重读 ID 去重 == 3000")
            let sizeKB = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0) / 1024
            print("  落盘文件：\(url.path)（\(sizeKB) KB）")
        }

        // 用例 3b：扫描产物齐全的条目直接计入入库，不再进入未刮削（本轮用户口径）
        await MainActor.run {
            print("\n[Case 3b] upsertScanResults(3000)：一半已有产物直接计入入库")
            let store = PeachLibraryStore.shared
            store.replaceAll([])
            var candidates = pageRecords
            for index in candidates.indices {
                candidates[index].scanArtifactsComplete = (index % 2 == 0)
            }
            let start = Date()
            let result = store.upsertScanResults(records: candidates)
            let ms = Date().timeIntervalSince(start) * 1000
            print(String(format: "  分流入库 3000 条耗时 %.1f ms：入库 %d（其中已有产物 %d）· 待刮削 %d", ms, result.imported, result.ready, result.pending))
            check(result.imported == 1500 && result.ready == 1500 && result.pending == 1500,
                  "分流计数 == 1500/1500/1500（实际 \(result.imported)/\(result.ready)/\(result.pending)）")
            check(store.scrapedItems.count == 1500, "已入库 == 1500（实际 \(store.scrapedItems.count)）")
            check(store.unscrapedItems.count == 1500, "未刮削 == 1500（实际 \(store.unscrapedItems.count)）")
            check(store.hydrationItems.count == 1500, "已有产物条目全部进入待水化 == 1500（实际 \(store.hydrationItems.count)）")
            check(store.unscrapedItems.allSatisfy { !$0.record.scanArtifactsComplete }, "产物齐全的条目不再出现在未刮削")
            check(ms < 20_000, "3000 条分流入库+落盘 < 20s（实际 \(String(format: "%.1f", ms)) ms）")

            let replay = store.upsertScanResults(records: candidates)
            check(store.scrapedItems.count == 1500 && store.unscrapedItems.count == 1500,
                  "幂等重放不改变入库/未刮削数量（实际 \(store.scrapedItems.count)/\(store.unscrapedItems.count)）")
            check(replay.ready == 1500 && replay.pending == 1500, "幂等重放分流计数稳定")
            let reloaded = PeachJSON.load([PeachLibraryItem].self, from: PeachPaths.databaseFile("peach-library.json"))
            check(reloaded?.filter { $0.status == .scraped }.count == 1500, "落盘后已入库仍 == 1500")
            // 还原用例 4 需要的 3000 条底库（3b 的断言已完成，不能把后面的喜欢/封面用例清空）。
            store.replaceAll([])
            store.upsertBatch(records: pageRecords, status: .unscraped, immediateSave: true)
        }

        // 用例 4：5.1 新字段旧库兼容 + 馆藏喜欢 / 手动封面绑定
        await MainActor.run {
            print("\n[Case 4] 旧库 Codable 兼容 + 喜欢馆藏 / 封面覆盖绑定")
            guard let first = pageRecords.first else {
                failures.append("case4 skipped")
                return
            }
            var meta = PeachMediaMetadata()
            meta.posterURLString = "https://example.invalid/original.jpg"
            let sample = PeachLibraryItem(record: first, metadata: meta, status: .unscraped)
            guard let encoded = try? JSONEncoder().encode([sample]),
                  var raw = try? JSONSerialization.jsonObject(with: encoded) as? [[String: Any]],
                  var obj = raw.first else {
                check(false, "样本编码失败")
                return
            }
            for key in ["isFavorite", "coverPath", "originalPosterURLString", "autoCropEnabled"] { obj.removeValue(forKey: key) }
            raw[0] = obj
            if let legacy = try? JSONSerialization.data(withJSONObject: raw),
               let decoded = try? JSONDecoder().decode([PeachLibraryItem].self, from: legacy),
               let d = decoded.first {
                check(d.isFavorite == false && d.coverPath.isEmpty && d.originalPosterURLString.isEmpty && d.autoCropEnabled == true,
                      "旧库 JSON 缺新字段时按默认值补齐（false / 空 / true）")
            } else {
                check(false, "旧库 JSON 解码失败")
            }

            let store = PeachLibraryStore.shared
            check(store.favoriteItems.isEmpty, "初始馆藏为空（喜欢才归档）")
            let id = first.id
            check(store.setFavorite(true, recordID: id), "setFavorite(true) 成功")
            check(store.favoriteItems.count == 1 && store.favoriteItems.first?.id == id, "喜欢后 favoriteItems 仅含该条")
            check(store.toggleFavorite(recordID: id) == false && store.favoriteItems.isEmpty, "再次点击喜欢取消馆藏")
            _ = store.setFavorite(true, recordID: id)

            store.update(item: sample)
            let tmp = NSTemporaryDirectory() + "cover-test-\(UUID().uuidString).jpg"
            FileManager.default.createFile(atPath: tmp, contents: Data([0xFF, 0xD8, 0xFF, 0xD9]))
            check(store.setCoverPath(tmp, recordID: id), "setCoverPath 成功")
            if let item = store.item(for: id) {
                check(item.effectivePosterPath == tmp, "effectivePosterPath 优先取手动封面")
                check(item.effectiveRemotePosterURLString.isEmpty, "手动封面生效时不再回源远程图")
                check(item.originalPosterURLString == "https://example.invalid/original.jpg", "原刮削封面地址被保留")
            } else { check(false, "封面绑定后找不到条目") }
            check(store.restoreOriginalCover(recordID: id), "restoreOriginalCover 成功")
            check(!FileManager.default.fileExists(atPath: tmp), "恢复原封面后覆盖文件已删除")
            if let item = store.item(for: id) {
                check(item.coverPath.isEmpty && item.effectiveRemotePosterURLString == "https://example.invalid/original.jpg", "恢复后回到原始封面")
            }
            check(store.setAutoCropEnabled(false, recordID: id) && store.item(for: id)?.autoCropEnabled == false, "自动裁切开关按条目绑定")
        }

        // 用例 5：扫描实时产物判定 + 实时未刮削分流（用户 0.12.1 明确要求）
        do {
            print("\n[Case 5] artifactsMixed：扫描发现即按产物齐全归入已入库/未刮削")
            if FileManager.default.fileExists(atPath: PeachPaths.databaseFile("scan-checkpoint-115.json").path) {
                try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json"))
            }
            SimWorld.shared.configure(.artifactsMixed)
            let metrics = SimMetrics()
            let mixedRecords = try await PeachMediaScanner.shared.scan(
                config: config,
                progress: { metrics.progress($0) },
                onBatch: { metrics.batch($0) }
            )
            let complete = mixedRecords.filter(\.scanArtifactsComplete).map(\.name).sorted()
            let incomplete = mixedRecords.filter { !$0.scanArtifactsComplete }.map(\.name).sorted()
            check(mixedRecords.count == 3, "混合目录发现 3 条视频（实际 \(mixedRecords.count)）")
            check(complete == ["SSNI-001.mp4"], "仅三件套齐全的 SSNI-001 标记为可直入入库（实际 \(complete)）")
            check(incomplete == ["SSNI-002.mp4", "SSNI-003.mp4"], "缺产物/缺剧照的 2 条标记为不齐全（实际 \(incomplete)）")
            check(metrics.snapshot.batchCount == 1 && metrics.snapshot.batchedRecords == 3, "目录完成即回调 1 批 3 条")
            let batchFlags = metrics.batchRecordsSnapshot
            check(batchFlags.filter(\.scanArtifactsComplete).count == 1 && batchFlags.filter({ !$0.scanArtifactsComplete }).count == 2,
                  "onBatch 批次内已带真实齐全标记（齐全 \(batchFlags.filter(\.scanArtifactsComplete).count) / 不齐 \(batchFlags.filter({ !$0.scanArtifactsComplete }).count)）")
            await MainActor.run {
                let store = PeachLibraryStore.shared
                store.replaceAll([])
                let result = store.upsertScanResults(records: batchFlags)
                check(result.ready == 1 && result.pending == 2, "实时收敛分流 1 条已入库 / 2 条未刮削（实际 \(result.ready)/\(result.pending)）")
                check(store.scrapedItems.count == 1 && store.unscrapedItems.count == 2, "媒体库实时数量正确（已入库 \(store.scrapedItems.count) / 未刮削 \(store.unscrapedItems.count)）")
            }
        } catch {
            print("  [FAIL] artifactsMixed 抛出异常：\(error)")
            failures.append("artifactsMixed error: \(error)")
        }


        // 用例 6：115 列目录自适应限速纯状态机（90→120→150、2 路并发、±抖动由调用方传入、风控冷却、传输降档、取消排队不卡死）
        do {
            print("\n[Case 6] Peach115ListRateState：按发起间隔限速、升档、并发、风控冷却与取消排队")
            var st = Peach115ListRateState(qps: 1.5, qpm: 90)
            check(st.stage == 0 && st.currentMaxInFlight == 1 && abs(st.currentQPM - 90) < 0.001 && abs(st.currentInterval - 60.0 / 90.0) < 0.0001,
                  "默认 90 次/分钟、单路、发起间隔 0.667s")
            var now = 100.0
            var ticket = st.nextTicket()
            check(st.acquire(ticket: ticket, now: now, jitterFactor: 1.0), "第 1 票放行")
            let blockedTicket = st.nextTicket()
            check(!st.acquire(ticket: blockedTicket, now: now + 0.6, jitterFactor: 1.0), "单路档未到间隔时后续票被挡住")
            check(st.cancelWaiting(ticket: blockedTicket), "等待中的票可取消")
            var promotedAt20 = false
            for successIndex in 1...20 {
                let out = st.finish(ticket: ticket, now: now + 0.1, status: 200, transportFailed: false)
                if successIndex == 20 { promotedAt20 = out.promoted && out.stageAfter == 1 }
                if successIndex < 20 {
                    now = max(st.nextAllowed, now + 0.1)
                    ticket = st.nextTicket()
                    if !st.acquire(ticket: ticket, now: now, jitterFactor: 1.0) {
                        check(false, "第 \(successIndex + 1) 次按发起间隔应放行 now=\(now) nextAllowed=\(st.nextAllowed)")
                        break
                    }
                }
            }
            check(promotedAt20 && st.stage == 1 && abs(st.currentQPM - 120) < 0.001 && st.currentMaxInFlight == 2,
                  "连续 20 次成功升到 120 次/分钟、2 路并发（stage=\(st.stage) qpm=\(st.currentQPM) 并发=\(st.currentMaxInFlight)）")

            let stage1Start = max(st.nextAllowed, now + 0.1)
            let ta = st.nextTicket()
            check(st.acquire(ticket: ta, now: stage1Start, jitterFactor: 1.0), "120 档放行第 1 路")
            let tb = st.nextTicket()
            check(st.acquire(ticket: tb, now: stage1Start + 0.5, jitterFactor: 1.0), "120 档间隔 0.5s 放行第 2 路并发")
            let tc = st.nextTicket()
            check(!st.acquire(ticket: tc, now: stage1Start + 2.0, jitterFactor: 1.0), "已有 2 路在途时第 3 路被挡住")
            _ = st.cancelWaiting(ticket: tc)
            let finishA = st.finish(ticket: ta, now: stage1Start + 0.6, status: 200, transportFailed: false)
            let finishB = st.finish(ticket: tb, now: stage1Start + 0.7, status: 200, transportFailed: false)
            check(finishA.wasActive && finishB.wasActive && !finishB.promoted, "2 路并发都能完成并释放名额")

            var promotedAt100 = false
            for successIndex in 3...100 {
                let nextTicket = st.nextTicket()
                let at = max(st.nextAllowed, stage1Start + 0.8)
                if !st.acquire(ticket: nextTicket, now: at, jitterFactor: 1.0) {
                    check(false, "120 档升 150 档第 \(successIndex) 次未放行")
                    break
                }
                let out = st.finish(ticket: nextTicket, now: at + 0.05, status: 200, transportFailed: false)
                if successIndex == 100 { promotedAt100 = out.promoted && out.stageAfter == 2 }
            }
            check(promotedAt100 && st.stage == 2 && abs(st.currentQPM - 150) < 0.001 && st.currentMaxInFlight == 2 && abs(st.currentInterval - 0.4) < 0.0001,
                  "再连续 100 次成功升到 150 次/分钟、2 路、间隔 0.4s（stage=\(st.stage) qpm=\(st.currentQPM)）")

            let rlTime = max(st.nextAllowed, stage1Start + 120)
            let rlTicket = st.nextTicket()
            _ = st.acquire(ticket: rlTicket, now: rlTime, jitterFactor: 1.0)
            let rlOutcome = st.finish(ticket: rlTicket, now: rlTime + 0.05, status: 405, transportFailed: false, rateLimited: true)
            check(rlOutcome.rateLimited && st.stage == 0 && abs(st.currentQPM - 90) < 0.001 && st.currentMaxInFlight == 1,
                  "405/429/403 立即降回 90 次/分钟单路")
            check(st.cooldownRemaining(now: rlTime + 1.0) > 100, "触发风控后进入约 120 秒全局冷却")
            let coolTicket = st.nextTicket()
            check(!st.acquire(ticket: coolTicket, now: rlTime + 60.0, jitterFactor: 1.0), "全局冷却期内不放行")
            check(st.acquire(ticket: coolTicket, now: rlTime + 130.0, jitterFactor: 1.0), "冷却结束后恢复单路放行")
            _ = st.finish(ticket: coolTicket, now: rlTime + 130.05, status: 200, transportFailed: false)

            var tf = Peach115ListRateState(qps: 1.5, qpm: 90)
            let tf1 = tf.nextTicket()
            _ = tf.acquire(ticket: tf1, now: 10.0, jitterFactor: 1.0)
            let tfOut1 = tf.finish(ticket: tf1, now: 10.1, status: 0, transportFailed: true)
            check(tfOut1.transportBackoff == 5 && tf.stage == 0 && tf.nextAllowed >= 15.09,
                  "传输失败降回单路并退避 5s（nextAllowed=\(tf.nextAllowed)）")
            let tf2 = tf.nextTicket()
            check(!tf.acquire(ticket: tf2, now: 14.0, jitterFactor: 1.0), "退避期内不放行")
            check(tf.acquire(ticket: tf2, now: 15.2, jitterFactor: 1.0), "退避结束后放行")
            let tfOut2 = tf.finish(ticket: tf2, now: 15.3, status: 0, transportFailed: true)
            check(tfOut2.transportBackoff == 10, "连续传输失败退避翻倍 5→10s（实际 \(tfOut2.transportBackoff)）")

            var over = Peach115ListRateState(qps: 3.0, qpm: 180)
            check(!over.adaptiveEnabled && over.currentMaxInFlight == 1 && abs(over.currentQPM - 180) < 0.001,
                  "用户配置超过自动上限时原样尊重且固定单路、不自动升档")

            let posterStillCase = PeachMediaScanner.artifactsComplete(names: ["SSNI-001.nfo", "SSNI-001.jpg", "SSNI-001-1.jpg"], code: "SSNI-001", videoFileName: "SSNI-001.mp4", config: PeachArtifactConfig())
            let stillConsumedPoster = PeachMediaScanner.artifactsComplete(names: ["SSNI-001.nfo", "SSNI-001-1.jpg"], code: "SSNI-001", videoFileName: "SSNI-001-1.mp4", config: PeachArtifactConfig())
            check(posterStillCase && !stillConsumedPoster, "产物索引判定保持旧语义（code.jpg 是封面；code-1.jpg 先被当前番号当剧照，不再算封面）")
        }

        // 用例 7：持久目录快照与增量扫描（无新增只列根目录、有新增只补新目录、24–72h 超时/关闭增量/手动触发自动全量对账）
        do {
            print("\n[Case 7] 持久目录快照 + 增量扫描 + 24–72h/关闭/手动触发全量对账")
            let catalogURL = PeachPaths.databaseFile("scan-catalog-115.json")
            try? FileManager.default.removeItem(at: catalogURL)
            if checkpointExists() { try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json")) }
            let defaultConfig = PeachPipelineConfig()
            check(defaultConfig.incrementalScanEnabled && defaultConfig.fullScanIntervalHours == 72 && defaultConfig.scanPolicyVersion == 2,
                  "新配置默认：增量扫描开启 + 全量对账 72 小时（实际 enabled=\(defaultConfig.incrementalScanEnabled) interval=\(defaultConfig.fullScanIntervalHours) policy=\(defaultConfig.scanPolicyVersion)）")
            do {
                let encoded = try JSONEncoder().encode(defaultConfig)
                if var obj = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] {
                    obj.removeValue(forKey: "scanPolicyVersion")
                    obj["fullScanIntervalHours"] = 24
                    let data = try JSONSerialization.data(withJSONObject: obj)
                    let migrated = try JSONDecoder().decode(PeachPipelineConfig.self, from: data)
                    check(migrated.fullScanIntervalHours == 72 && migrated.scanPolicyVersion == 2,
                          "旧配置无 scanPolicyVersion 且为旧默认 24h → 一次性迁移为 72h（实际 \(migrated.fullScanIntervalHours)）")
                } else { check(false, "旧配置迁移夹具对象生成失败") }
            } catch { check(false, "旧配置迁移夹具异常：\(error)") }

            var incConfig = PeachPipelineConfig()
            incConfig.fileSource = "cloud115"
            incConfig.pageSize = 500
            incConfig.qps = 10
            incConfig.qpm = 600
            incConfig.incrementalScanEnabled = true
            incConfig.fullScanIntervalHours = 24
            incConfig.scanPolicyVersion = 2
            do {
                let roundTrip = try JSONDecoder().decode(PeachPipelineConfig.self, from: JSONEncoder().encode(incConfig))
                check(roundTrip.fullScanIntervalHours == 24, "新策略版本下用户显式选择 24h 原样保留（实际 \(roundTrip.fullScanIntervalHours)）")
            } catch { check(false, "新策略 24h 往返异常：\(error)") }
            func catalogRaw() -> [String: Any]? {
                guard let data = try? Data(contentsOf: catalogURL),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                return obj
            }
            func rawDouble(_ value: Any?) -> Double? {
                if let d = value as? Double { return d }
                if let n = value as? NSNumber { return n.doubleValue }
                return nil
            }

            SimWorld.shared.configure(.incrementalBase)
            let m1 = SimMetrics()
            let r1 = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { m1.progress($0) }, onBatch: { m1.batch($0) }, onJunkResults: { m1.recordJunk($0) })
            let calls1 = SimWorld.shared.browseCallCount
            check(r1.count == 2 && calls1 == 3, "首次无快照→全量建快照：2 条、列目录 3 次（根 1 + 2 目录，实际 \(calls1)）")
            check(m1.snapshot.batchCount == 2 && m1.snapshot.batchedRecords == 2, "首次全量逐目录回调 2 批 2 条")
            check(!checkpointExists() && FileManager.default.fileExists(atPath: catalogURL.path), "成功后清理断点并写入 scan-catalog-115.json")
            let raw1 = catalogRaw()
            let fullAt1 = rawDouble(raw1?["lastFullScanAt"])
            check((raw1?["completedKeys"] as? [String])?.count == 2 && fullAt1 != nil, "快照记录 2 个已完成目录与 lastFullScanAt")
            check(((raw1?["version"] as? NSNumber)?.intValue ?? 0) == 2, "目录快照 schema v2（旧配置仍可缺 entriesByDirectory 回退）")
            let entriesRaw1 = raw1?["entriesByDirectory"] as? [String: Any]
            check((entriesRaw1?.count ?? 0) == 3, "目录快照持久化 3 个目录的原始条目（根 + 2 子目录，实际 \(entriesRaw1?.count ?? 0)）")
            check(m1.junkSnapshot?.candidates.map(\.name) == ["saved.url"], "首次常规扫描直接识别 saved.url")

            SimWorld.shared.configure(.incrementalBase)
            let m2 = SimMetrics()
            let r2 = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { m2.progress($0) }, onBatch: { m2.batch($0) }, onJunkResults: { m2.recordJunk($0) })
            let calls2 = SimWorld.shared.browseCallCount
            check(r2.count == 2 && Set(r2.map(\.name)) == ["INC-0000.mp4", "INC-0001.mp4"], "增量无新增：返回快照旧记录 2 条，不丢历史")
            check(calls2 == 1, "增量无新增只列根目录 1 次，旧目录 0 请求（实际 \(calls2)）")
            check(m2.snapshot.batchCount == 0, "增量无新增不产生新 onBatch")
            check(!checkpointExists(), "增量成功后断点已清理")
            check(calls2 == 1 && m2.junkSnapshot?.candidates.map(\.name) == ["saved.url"],
                  "旧目录 0 请求时仍从完整快照保留垃圾候选，不需单独重扫")

            SimWorld.shared.configure(.incrementalNew)
            let m3 = SimMetrics()
            let r3 = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { m3.progress($0) }, onBatch: { m3.batch($0) }, onJunkResults: { m3.recordJunk($0) })
            let calls3 = SimWorld.shared.browseCallCount
            check(r3.count == 3 && Set(r3.map(\.name)) == ["INC-0000.mp4", "INC-0001.mp4", "INC-0002.mp4"],
                  "根目录新增第 3 个文件夹：旧 2 条保留 + 新 1 条 = 3 条")
            check(calls3 == 2, "增量有新增：只列根目录 1 次 + 新目录 1 次（实际 \(calls3)）")
            check(m3.snapshot.batchCount == 1 && m3.snapshot.batchedRecords == 1 && m3.batchRecordsSnapshot.first?.name == "INC-0002.mp4",
                  "只有新目录的 1 条进入 onBatch 实时分流")
            check(calls3 == 2 && m3.junkSnapshot?.candidates.map(\.name) == ["saved.url"],
                  "只读取新增目录后仍保留旧快照垃圾候选")
            let raw3 = catalogRaw()
            check((raw3?["completedKeys"] as? [String])?.count == 3, "快照更新为 3 个已完成目录")
            if let old = fullAt1, let new = rawDouble(raw3?["lastFullScanAt"]) {
                check(abs(new - old) < 0.01, "增量扫描保留 lastFullScanAt（72h 对账基准不被提前刷新）")
            } else { check(false, "读取 lastFullScanAt 失败") }
            if let full = rawDouble(raw3?["lastFullScanAt"]), let incr = rawDouble(raw3?["lastIncrementalAt"]) {
                check(incr >= full, "lastIncrementalAt 已刷新")
            } else { check(false, "读取 lastIncrementalAt 失败") }

            // 48h 边界：72h 间隔内（但已超过旧 24h）必须仍走增量，只列根目录 1 次
            var longIntervalConfig = incConfig
            longIntervalConfig.fullScanIntervalHours = 72
            if var boundary = catalogRaw() ?? raw3 {
                boundary["lastFullScanAt"] = Date().timeIntervalSince1970 - 48 * 3600
                if let data = try? JSONSerialization.data(withJSONObject: boundary) {
                    try? data.write(to: catalogURL, options: .atomic)
                }
            }
            SimWorld.shared.configure(.incrementalBase)
            let mBoundary = SimMetrics()
            let rBoundary = try await PeachMediaScanner.shared.scan(config: longIntervalConfig, progress: { mBoundary.progress($0) }, onBatch: { mBoundary.batch($0) })
            let callsBoundary = SimWorld.shared.browseCallCount
            check(rBoundary.count == 3 && callsBoundary == 1, "全量快照 48h 仍在 72h 间隔内 → 增量只列根目录 1 次（实际 calls=\(callsBoundary)，records=\(rBoundary.count)）")
            check(mBoundary.snapshot.batchCount == 0, "48h 边界增量无新增不产生 onBatch")

            // 把 lastFullScanAt 改成 0，模拟超过 72h，必须自动转全量对账
            if var stale = catalogRaw() ?? raw3 {
                stale["lastFullScanAt"] = 0
                if let data = try? JSONSerialization.data(withJSONObject: stale) {
                    try? data.write(to: catalogURL, options: .atomic)
                }
            }
            SimWorld.shared.configure(.incrementalNew)
            let m4 = SimMetrics()
            let r4 = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { m4.progress($0) }, onBatch: { m4.batch($0) })
            let calls4 = SimWorld.shared.browseCallCount
            check(r4.count == 3 && calls4 == 4, "快照超过 72h 自动全量对账：根 1 + 3 目录 = 4 次（实际 \(calls4)）")
            check(m4.snapshot.batchedRecords == 3, "全量对账逐目录重发 3 条")
            let raw4 = catalogRaw()
            if let refreshed = rawDouble(raw4?["lastFullScanAt"]) {
                check(refreshed > 1_000_000_000, "全量对账后刷新 lastFullScanAt（值 \(refreshed)）")
            } else { check(false, "全量对账后 lastFullScanAt 缺失") }

            // 手动全量对账：即使快照刚刷新、处于增量窗口内，forceFullScan=true 也必须全量重列并刷新 lastFullScanAt
            let raw4FullAt = rawDouble(catalogRaw()?["lastFullScanAt"])
            try await Task.sleep(nanoseconds: 20_000_000)
            SimWorld.shared.configure(.incrementalNew)
            let mManual = SimMetrics()
            let rManual = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { mManual.progress($0) }, onBatch: { mManual.batch($0) }, forceFullScan: true)
            let callsManual = SimWorld.shared.browseCallCount
            check(rManual.count == 3 && callsManual == 4 && mManual.snapshot.batchedRecords == 3,
                  "forceFullScan 忽略新鲜快照强制全量：根 1 + 3 目录 = 4 次（实际 calls=\(callsManual)）")
            if let after = rawDouble(catalogRaw()?["lastFullScanAt"]), let before = raw4FullAt {
                check(after > before, "手动全量对账刷新 lastFullScanAt（\(before) → \(after)）")
            } else { check(false, "手动全量对账 lastFullScanAt 校验失败") }

            var noIncConfig = incConfig
            noIncConfig.incrementalScanEnabled = false
            SimWorld.shared.configure(.incrementalNew)
            let m5 = SimMetrics()
            let r5 = try await PeachMediaScanner.shared.scan(config: noIncConfig, progress: { m5.progress($0) }, onBatch: { m5.batch($0) })
            check(r5.count == 3 && SimWorld.shared.browseCallCount == 4 && m5.snapshot.batchedRecords == 3,
                  "关闭增量扫描后即使快照很新也走全量（实际列目录 \(SimWorld.shared.browseCallCount) 次）")

            // 旧 v1 目录快照没有 entriesByDirectory：不能靠增量跳过旧目录，否则齐全条目永远没有 pickcode 快照；
            // 必须自动全量一次补齐条目缓存，之后再恢复 72h 增量。
            if var legacy = catalogRaw() {
                legacy["version"] = 1
                legacy.removeValue(forKey: "entriesByDirectory")
                legacy["lastFullScanAt"] = Date().timeIntervalSince1970
                if let data = try? JSONSerialization.data(withJSONObject: legacy) {
                    try? data.write(to: catalogURL, options: .atomic)
                }
            }
            SimWorld.shared.configure(.incrementalBase)
            let mLegacy = SimMetrics()
            let rLegacy = try await PeachMediaScanner.shared.scan(config: longIntervalConfig, progress: { mLegacy.progress($0) }, onBatch: { mLegacy.batch($0) })
            let callsLegacy = SimWorld.shared.browseCallCount
            check(rLegacy.count == 2 && callsLegacy == 3, "旧版快照缺少 entriesByDirectory → 首轮自动全量补齐条目缓存（根 1 + 2 目录 = 3 次，实际 calls=\(callsLegacy) records=\(rLegacy.count)）")
            check(((catalogRaw()?["entriesByDirectory"] as? [String: Any])?.count ?? 0) == 3, "补齐后 v2 快照含 3 个目录条目缓存")
        } catch {
            print("  [FAIL] 增量扫描抛出异常：\(error)")
            failures.append("incremental error: \(error)")
        }


        // 用例 7b：失败目录不永久丢失——本轮延后写入断点，下次续扫重试成功并最终落快照
        do {
            print("\n[Case 7b] 失败目录延后续扫：不永久跳过、重试成功后可收敛并生成快照")
            let catalogURL = PeachPaths.databaseFile("scan-catalog-115.json")
            try? FileManager.default.removeItem(at: catalogURL)
            if checkpointExists() { try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json")) }
            var incConfig = PeachPipelineConfig()
            incConfig.fileSource = "cloud115"
            incConfig.pageSize = 500
            incConfig.qps = 10
            incConfig.qpm = 600
            incConfig.incrementalScanEnabled = true

            SimWorld.shared.configure(.incrementalBase, failingCIDs: ["d-0001"])
            let mFail = SimMetrics()
            let rFail = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { mFail.progress($0) }, onBatch: { mFail.batch($0) })
            check(rFail.count == 1 && rFail.first?.name == "INC-0000.mp4", "首轮 d-0001 失败：只返回成功的 INC-0000 1 条（实际 \(rFail.count)）")
            check(checkpointExists(), "首轮有失败目录时保留断点")
            check(!FileManager.default.fileExists(atPath: catalogURL.path), "首轮有失败目录时不写成功快照")
            check(mFail.snapshot.batchedRecords == 1, "首轮只实时回调成功的 1 条")

            SimWorld.shared.configure(.incrementalBase)
            let mRetry = SimMetrics()
            let rRetry = try await PeachMediaScanner.shared.scan(config: incConfig, progress: { mRetry.progress($0) }, onBatch: { mRetry.batch($0) })
            let callsRetry = SimWorld.shared.browseCallCount
            check(callsRetry == 1, "续扫只重试失败目录 1 次，不重扫根目录和已完成目录（实际 \(callsRetry)）")
            check(rRetry.count == 2 && Set(rRetry.map(\.name)) == ["INC-0000.mp4", "INC-0001.mp4"], "续扫成功后返回完整 2 条")
            check(mRetry.snapshot.batchedRecords == 1 && mRetry.batchRecordsSnapshot.first?.name == "INC-0001.mp4", "续扫只补发新成功的 INC-0001")
            check(!checkpointExists() && FileManager.default.fileExists(atPath: catalogURL.path), "全部成功后续扫断点清理并写入快照")
        } catch {
            print("  [FAIL] 失败目录续扫抛出异常：\(error)")
            failures.append("retry error: \(error)")
        }

        // 用例 8：扫描中取消（暂停/后台中断）后重启，必须从断点续扫，不能从头重列已完成目录
        do {
            print("\n[Case 8] cancelResume：扫描中途取消保存断点，再次启动只补剩余目录")
            try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-catalog-115.json"))
            if checkpointExists() { try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json")) }
            SimWorld.shared.configure(.dirs3000)
            final class TaskBox: @unchecked Sendable {
                private let lock = NSLock()
                private var value: Task<[PeachMediaRecord], Error>?
                func set(_ task: Task<[PeachMediaRecord], Error>?) { lock.lock(); value = task; lock.unlock() }
                func cancel() { lock.lock(); let task = value; lock.unlock(); task?.cancel() }
            }
            let box = TaskBox()
            let firstMetrics = SimMetrics()
            let firstTask = Task {
                try await PeachMediaScanner.shared.scan(
                    config: config,
                    progress: { update in
                        firstMetrics.progress(update)
                        if update.directoriesProcessed >= 120 { box.cancel() }
                    },
                    onBatch: { firstMetrics.batch($0) }
                )
            }
            box.set(firstTask)
            var cancelled = false
            do {
                _ = try await firstTask.value
            } catch let error as PeachError where error.isCancellation {
                cancelled = true
            } catch is CancellationError {
                cancelled = true
            } catch {
                print("  [FAIL] 取消扫描抛出非取消错误：\(error)")
                failures.append("cancel resume first error: \(error)")
            }
            let firstCalls = SimWorld.shared.browseCallCount
            let savedCheckpointURL = PeachPaths.databaseFile("scan-checkpoint-115.json")
            let savedRawData = try? Data(contentsOf: savedCheckpointURL)
            let savedRaw = savedRawData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            print("  首次取消：cancelled=\(cancelled) calls=\(firstCalls) 断点存在=\(checkpointExists()) processed峰值=\(firstMetrics.snapshot.maxProcessed)")
            check(cancelled, "任务取消后扫描器以取消错误返回")
            check(checkpointExists(), "取消后保留 scan-checkpoint-115.json")
            check(savedRaw != nil, "断点文件为合法 JSON")
            if let savedRaw {
                let completedCount = (savedRaw["completedKeys"] as? [String])?.count ?? 0
                let pendingCount = (savedRaw["pending"] as? [[String: Any]])?.count ?? 0
                check(completedCount >= 100 && pendingCount > 0, "断点包含已完成目录与待处理队列（completed=\(completedCount) pending=\(pendingCount)）")
            }

            SimWorld.shared.configure(.dirs3000)
            let secondMetrics = SimMetrics()
            let secondStart = Date()
            let resumedRecords = try await PeachMediaScanner.shared.scan(
                config: config,
                progress: { secondMetrics.progress($0) },
                onBatch: { secondMetrics.batch($0) }
            )
            let secondCalls = SimWorld.shared.browseCallCount
            print(String(format: "  续扫完成：耗时 %.2fs records=%d calls=%d 起始processed=%d", Date().timeIntervalSince(secondStart), resumedRecords.count, secondCalls, secondMetrics.snapshot.firstProcessed))
            check(resumedRecords.count == 3000, "续扫汇聚后记录仍为 3000（实际 \(resumedRecords.count)）")
            check(secondMetrics.snapshot.firstProcessed >= 120, "续扫首个进度从断点目录数继续（实际 \(secondMetrics.snapshot.firstProcessed)）")
            check(secondCalls < 3000, "续扫不重列已完成目录（实际列目录 \(secondCalls) 次，全量应为 3006 次）")
            check(!checkpointExists(), "续扫成功后断点清理")
        } catch {
            print("  [FAIL] 取消续扫抛出异常：\(error)")
            failures.append("cancel resume error: \(error)")
        }


        // 用例 9：刮削断点/队列游标（真实 PeachScrapeQueueState + PeachScrapeCheckpointStore 代码）
        do {
            print("\n[Case 9] scrapeCheckpoint：逐条断点保存、匹配模式恢复、剩余队列不重做")
            let store = PeachScrapeCheckpointStore.shared
            store.clear()
            var queue = PeachScrapeQueueState(pendingIDs: (0..<3000).map { "record-\($0)" })
            for index in 0..<120 {
                queue.markApplied(id: "record-\(index)", failed: index % 24 == 0, existing: index % 3 == 0)
            }
            let original = queue.makeCheckpoint(mode: "rescrapeAll", forceFresh: true, createdAt: Date().addingTimeInterval(-60))
            store.save(original)
            let loaded = store.load()
            check(loaded != nil, "断点文件可读并解码")
            check(loaded?.pendingIDs.count == 2880, "断点剩余 2880 条（实际 \(loaded?.pendingIDs.count ?? -1)）")
            check(loaded?.completed == 120 && loaded?.failed == 5 && loaded?.existing == 40, "断点计数保留 completed=120 failed=5 existing=40")
            check(loaded?.pendingIDs.first == "record-120" && loaded?.pendingIDs.last == "record-2999", "断点剩余队列顺序连续，不重做已完成条目")
            check(store.loadMatching(mode: "rescrapeAll", forceFresh: true) != nil, "相同模式/forceFresh 命中断点")
            check(store.loadMatching(mode: "queue", forceFresh: false) == nil, "不同模式不误用其他任务断点")
            if let loaded {
                var resumed = PeachScrapeQueueState(
                    pendingIDs: loaded.pendingIDs,
                    total: loaded.total,
                    completed: loaded.completed,
                    failed: loaded.failed,
                    existing: loaded.existing
                )
                for index in 120..<150 {
                    resumed.markApplied(id: "record-\(index)", failed: false, existing: false)
                }
                let second = resumed.makeCheckpoint(mode: loaded.mode, forceFresh: loaded.forceFresh, createdAt: loaded.createdAt)
                check(second.completed == 150 && second.pendingIDs.count == 2850, "继续 30 条后 completed=150 剩余=2850")
                check(second.pendingIDs.first == "record-150", "续接从第 151 条开始")
                store.save(second)
                let rawData = try Data(contentsOf: URL(fileURLWithPath: store.path))
                let rawJSON = try JSONSerialization.jsonObject(with: rawData) as? [String: Any]
                check(rawJSON != nil, "断点落盘为合法 JSON")
            }
            store.clear()
            check(!store.exists(), "完成后清理 scrape-checkpoint-115.json")
        } catch {
            print("  [FAIL] 刮削断点用例异常：\(error)")
            failures.append("scrape checkpoint error: \(error)")
        }


        // 用例 10：flushSaveAsync 非阻塞调用线程，且最终文件是最新快照（本轮“点停止闪退/主线程卡死”回归）
        await MainActor.run {
            print("\n[Case 10] flushSaveAsync：取消/收尾不阻塞主线程且最新快照落盘")
            let store = PeachLibraryStore.shared
            store.replaceAll([])
            guard pageRecords.count == 3000 else {
                print("  [FAIL] 前序扫描记录不足，跳过异步落盘校验")
                failures.append("flushSaveAsync test skipped: records=\(pageRecords.count)")
                return
            }
            store.upsertBatch(records: pageRecords, status: .unscraped, immediateSave: false)
            let start = Date()
            store.flushSaveAsync()
            store.upsertBatch(records: Array(pageRecords.prefix(10)), status: .scraped, immediateSave: false)
            store.flushSaveAsync()
            let elapsedMs = Date().timeIntervalSince(start) * 1000
            print(String(format: "  3000 条快照两次 flushSaveAsync 入队耗时 %.1f ms", elapsedMs))
            check(elapsedMs < 500, "flushSaveAsync 不等待 3000 条 JSON 编码落盘（实际 \(String(format: "%.1f", elapsedMs)) ms）")
            let url = PeachPaths.databaseFile("peach-library.json")
            var reloaded: [PeachLibraryItem]?
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                reloaded = PeachJSON.load([PeachLibraryItem].self, from: url)
                if reloaded?.count == 3000, reloaded?.filter({ $0.status == .scraped }).count == 10 { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            let reloadedCount = reloaded?.count ?? -1
            let reloadedScraped = reloaded?.filter({ $0.status == .scraped }).count ?? -1
            print("  异步落盘重读：items=\(reloadedCount) scraped=\(reloadedScraped)")
            check(reloadedCount == 3000, "flushSaveAsync 最终快照条数 == 3000（实际 \(reloadedCount)）")
            check(reloadedScraped == 10, "flushSaveAsync 最终快照状态为最新（scraped=10，实际 \(reloadedScraped)）")
        }

        // 用例 11：扫描条目快照供刮削水化复用 + 未齐全条目跳过 115 远端复列（本轮用户两条提速方案）
        do {
            print("\n[Case 11] artifactSnapshot：齐全条目按快照 pickcode 水化，未齐全条目跳过往返 115 复列")
            let catalogURL = PeachPaths.databaseFile("scan-catalog-115.json")
            try? FileManager.default.removeItem(at: catalogURL)
            if checkpointExists() { try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json")) }
            var snapshotConfig = PeachPipelineConfig()
            snapshotConfig.fileSource = "cloud115"
            snapshotConfig.pageSize = 500
            snapshotConfig.qps = 10
            snapshotConfig.qpm = 600
            snapshotConfig.incrementalScanEnabled = true
            snapshotConfig.fullScanIntervalHours = 72
            SimWorld.shared.configure(.artifactsMixed)
            let snapshotMetrics = SimMetrics()
            let snapshotRecords = try await PeachMediaScanner.shared.scan(
                config: snapshotConfig,
                progress: { snapshotMetrics.progress($0) },
                onBatch: { snapshotMetrics.batch($0) },
                onJunkResults: { snapshotMetrics.recordJunk($0) }
            )
            check(snapshotRecords.count == 3 && snapshotRecords.filter(\.scanArtifactsComplete).count == 1,
                  "artifactsMixed 快照：3 条视频、仅 SSNI-001 齐全")
            let cachedEntries = PeachMediaScanner.loadCachedDirectoryEntries()
            let rootKey = "acc-sim|3553222009745835539"
            let rootEntries = cachedEntries[rootKey] ?? []
            check(rootEntries.count == 11 && rootEntries.filter { $0.name.hasSuffix(".mp4") }.count == 3,
                  "目录条目快照完整保留 11 条：产物、3 条正片及 3 个垃圾线索（实际 \(rootEntries.count)）")
            check(snapshotMetrics.junkSnapshot?.candidates.count == 3 &&
                  Set(snapshotMetrics.junkSnapshot?.candidates.map(\.name) ?? []).isSuperset(of: ["最新地址.txt", "saved.url", "setup.apk"]),
                  "常规扫描同次识别 3 个垃圾候选，保护正片与作品资料")
            check(snapshotMetrics.junkSnapshot?.candidates.allSatisfy { $0.accountID == "acc-sim" } == true,
                  "垃圾候选保留所属 115 账号，供删除前按账号复核")
            check(SimWorld.shared.browseCallCount == 1, "垃圾识别复用同次目录结果，未增加任何请求")
            let nfoEntry = rootEntries.first { $0.name == "SSNI-001.nfo" }
            let posterEntry = rootEntries.first { $0.name == "SSNI-001.jpg" }
            let stillEntry = rootEntries.first { $0.name == "SSNI-001-1.jpg" }
            check(nfoEntry?.pickCode == "mixpc1" && posterEntry?.pickCode == "mixpc2" && stillEntry?.pickCode == "mixpc3",
                  "快照保留 NFO/封面/剧照的 pickcode，可零列目录直接取链下载")
            let candidates = PeachMediaScanner.artifactCandidateEntries(
                entriesByDirectory: cachedEntries,
                accountID: "acc-sim",
                directoryID: "3553222009745835539",
                code: "SSNI-001"
            ) ?? []
            let candidateNames = Set(candidates.map(\.name))
            check(candidateNames == Set(["SSNI-001.nfo", "SSNI-001.jpg", "SSNI-001-1.jpg", "SSNI-003.nfo", "SSNI-003.jpg"]),
                  "完整快照下水化仍只选目录内 NFO/图片，不混入正片和垃圾附件（实际 \(candidateNames.sorted())）")
            var incomplete = snapshotRecords.first { $0.name == "SSNI-002.mp4" }!
            var complete = snapshotRecords.first { $0.name == "SSNI-001.mp4" }!
            incomplete.scanArtifactsComplete = false
            complete.scanArtifactsComplete = true
            check(!Peach115ArtifactHydrationPolicy.shouldReadRemoteArtifacts(for: incomplete, forceFresh: false),
                  "scanArtifactsComplete=false → 跳过 115 远端复列，直接在线刮削")
            check(Peach115ArtifactHydrationPolicy.shouldReadRemoteArtifacts(for: complete, forceFresh: false),
                  "scanArtifactsComplete=true → 进入 115 水化（命中快照则不列目录）")
            check(!Peach115ArtifactHydrationPolicy.shouldReadRemoteArtifacts(for: complete, forceFresh: true),
                  "forceFresh 重新刮削不走 115 复用")
            var localRecord = complete
            localRecord.source = .local
            check(!Peach115ArtifactHydrationPolicy.shouldReadRemoteArtifacts(for: localRecord, forceFresh: false),
                  "本地记录不进入 115 远端水化")
            check(Peach115ArtifactHydrationPolicy.skipLogMessage(for: incomplete).contains("跳过 115 远端复列"),
                  "未齐全条目输出跳过往返复列日志")
        } catch {
            print("  [FAIL] artifactSnapshot 用例异常：\(error)")
            failures.append("artifactSnapshot error: \(error)")
        }

        // 用例 12：扫描结果跨轮持久化合并 + 115 产物在线地址（不落盘）+ 入库读取成功/失败回写
        await MainActor.run {
            print("\n[Case 12] scanPersistenceOnline：扫描结果跨轮保留 + 115 产物在线地址与入库回写")
            let store = PeachLibraryStore.shared
            store.replaceAll([])
            let completeRecord = PeachMediaRecord(
                id: "scan-complete-1",
                source: .cloud115,
                path: "/115/SSNI-001.mp4",
                name: "SSNI-001.mp4",
                directoryIdentifier: "3553222009745835539",
                accountID: "acc-sim",
                scanArtifactsComplete: true
            )
            let pendingRecord = PeachMediaRecord(
                id: "scan-pending-1",
                source: .cloud115,
                path: "/115/SSNI-002.mp4",
                name: "SSNI-002.mp4",
                directoryIdentifier: "3553222009745835539",
                accountID: "acc-sim",
                scanArtifactsComplete: false
            )
            let first = store.upsertScanResults(records: [completeRecord, pendingRecord], immediateSave: true)
            check(first.imported == 1 && first.pending == 1 && store.items.count == 2,
                  "首轮扫描写入 2 条：入库 1、待刮削 1（实际 imported=\(first.imported) pending=\(first.pending)）")
            check(store.unscrapedItems.count == 1 && store.hydrationItems.count == 1,
                  "首轮未刮削 1、待读 115 产物 1")
            check(store.scrapedItems.count == 1 && store.importedItems.isEmpty,
                  "首轮扫描预标已入库待读不计入真正已入库（scraped=\(store.scrapedItems.count) imported=\(store.importedItems.count)）")
            // 模拟再次点扫描触发全新对账：只带本轮部分记录，上一轮未刮削必须保留，已入库统计不得增长。
            let second = store.reconcileCloudScan(records: [completeRecord])
            check(second.pruned == 0 && store.items.count == 2 && store.unscrapedItems.count == 1,
                  "再次扫描合并后仍保留上一轮未刮削记录（items=\(store.items.count) unscraped=\(store.unscrapedItems.count)）")
            check(store.importedItems.isEmpty && store.scrapedItems.count == 1 && store.hydrationItems.count == 1,
                  "再次扫描合并不增长已入库统计（imported=\(store.importedItems.count) scraped=\(store.scrapedItems.count)）")
            let reloaded = PeachJSON.load([PeachLibraryItem].self, from: PeachPaths.databaseFile("peach-library.json")) ?? []
            check(reloaded.count == 2 && reloaded.contains { $0.record.id == pendingRecord.id && $0.status == .unscraped },
                  "扫描合并结果落盘可重读，未刮削记录未丢失")

            let entries: [Peach115Entry] = [
                Peach115Entry(id: "nfo", name: "SSNI-001.nfo", isDirectory: false, pickCode: "pc-nfo"),
                Peach115Entry(id: "poster", name: "SSNI-001.jpg", isDirectory: false, pickCode: "pc-poster"),
                Peach115Entry(id: "still1", name: "SSNI-001-1.jpg", isDirectory: false, pickCode: "pc-still-1"),
                Peach115Entry(id: "still2", name: "SSNI-001-2.jpg", isDirectory: false, pickCode: "pc-still-2"),
                Peach115Entry(id: "extra", name: "SSNI-001-3.jpg", isDirectory: false, pickCode: "pc-still-3")
            ]
            let selection = Peach115OnlineArtifactSelection.select(candidates: entries, code: "SSNI-001", videoFileName: "SSNI-001.mp4", config: PeachArtifactConfig())
            check(selection?.nfo.pickCode == "pc-nfo" && selection?.poster?.pickCode == "pc-poster" && selection?.stills.count == 3,
                  "在线产物选择器选中 NFO/封面/剧照 3 张（最多 5 张）")
            let posterURL = selection?.onlinePosterURLString(accountID: "acc-sim") ?? ""
            let stillURLs = selection?.onlineStillURLStrings(accountID: "acc-sim", limit: 5) ?? []
            check(posterURL.hasPrefix("mom115://file?") && Peach115OnlineArtifactSource.is115OnlineURL(posterURL),
                  "封面登记 mom115:// 在线地址（实际 \(posterURL)）")
            let parsed = Peach115OnlineArtifactSource.parse(posterURL)
            check(parsed?.pickCode == "pc-poster" && parsed?.accountID == "acc-sim" && parsed?.name == "SSNI-001.jpg",
                  "在线地址往返解析 pickcode/账号/文件名一致")
            check(stillURLs.count == 3 && stillURLs.allSatisfy { Peach115OnlineArtifactSource.parse($0)?.pickCode.hasPrefix("pc-still-") == true },
                  "剧照登记 mom115:// 在线地址，不落盘")
            let incompleteEntries = [entries[0], entries[1]]
            check(Peach115OnlineArtifactSelection.select(candidates: incompleteEntries, code: "SSNI-001", videoFileName: "SSNI-001.mp4", config: PeachArtifactConfig()) == nil,
                  "缺剧照时候选选择器返回 nil，交由在线刮削补齐")

            var onlineMetadata = PeachMediaMetadata(id: "meta-1")
            onlineMetadata.title = "SSNI-001 在线测试"
            onlineMetadata.normalizedNumber = "SSNI-001"
            onlineMetadata.posterURLString = posterURL
            onlineMetadata.artworkURLStrings = stillURLs
            onlineMetadata.sourceName = "115 已有刮削产物（在线）"
            store.applyHydrated(record: completeRecord, metadata: onlineMetadata)
            let hydratedItem = store.item(for: completeRecord.id)
            check(hydratedItem?.status == .scraped && hydratedItem?.needsMetadataHydration == false &&
                  hydratedItem?.effectiveRemotePosterURLString == posterURL && hydratedItem?.localPosterPath == "",
                  "入库读取成功：清待读标记、封面走在线地址、不写本地封面路径")
            check(store.item(for: completeRecord.id)?.status.title == "已入库", "已入库状态标题为「已入库」")
            check(store.importedItems.count == 1, "入库读取完成后已入库统计为 1（实际 \(store.importedItems.count)）")
            _ = store.reconcileCloudScan(records: [completeRecord, pendingRecord])
            check(store.importedItems.count == 1 && store.scrapedItems.count == 1 && store.unscrapedItems.count == 1,
                  "已入库后再次扫描已入库统计不增长（imported=\(store.importedItems.count)）")

            store.replaceAll([])
            let retryRecord = PeachMediaRecord(id: "retry-1", source: .cloud115, path: "/115/RETRY-001.mp4", name: "RETRY-001.mp4", directoryIdentifier: "dir", accountID: "acc-sim", scanArtifactsComplete: true)
            _ = store.upsertScanResults(records: [retryRecord], immediateSave: true)
            store.recordImportHydrationFailure(recordID: retryRecord.id, message: "115 超时")
            check(store.item(for: retryRecord.id)?.needsMetadataHydration == true && store.hydrationItems.count == 1 &&
                  store.item(for: retryRecord.id)?.status == .scraped,
                  "入库读取失败/暂停保留待读标记与已入库状态，再次入库只重试剩余条目")
            check(store.importedItems.isEmpty,
                  "入库读取失败/暂停时不计入真正已入库统计（imported=\(store.importedItems.count)）")
            store.applyHydrated(record: retryRecord, metadata: onlineMetadata)
            check(store.hydrationItems.isEmpty && store.item(for: retryRecord.id)?.lastError == "",
                  "重试成功后清除待读标记与旧错误")
            check(store.importedItems.count == 1, "重试成功后已入库统计为 1（实际 \(store.importedItems.count)）")
            let nfoChunks = Peach115DownurlBatchPlanner.chunk(Array(0..<422), maxCount: Peach115DownurlBatchPlanner.importNFOBatchSize)
            check(nfoChunks.count == 11 && nfoChunks.reduce(0) { $0 + $1.count } == 422 &&
                  nfoChunks.allSatisfy { $0.count <= 40 },
                  "入库批量取链规划：422 条 NFO 合并为 11 次 downurl，而不是 422 次单条取链")
            let imageChunks = Peach115DownurlBatchPlanner.chunk(Array(0..<30), maxCount: Peach115DownurlBatchPlanner.onlineImageBatchSize)
            check(imageChunks.count == 1 && imageChunks.first?.count == 30,
                  "在线图片 30 张合并为 1 次 downurl")
            let overflowChunks = Peach115DownurlBatchPlanner.chunk(Array(0..<65), maxCount: Peach115DownurlBatchPlanner.onlineImageBatchSize)
            check(overflowChunks.map(\.count) == [30, 30, 5], "在线图片超过 30 张自动分成 30/30/5 三批")
            check(Peach115DownurlBatchPlanner.importNFODownloadConcurrency == 24 &&
                  Peach115DownurlBatchPlanner.onlineImageDownloadConcurrency == 24,
                  "入库 NFO 与在线图片下载并发均为 24 路")
            let pruned = store.pruneCloudUnscraped(keepingIDs: [])
            check(pruned == 0 && store.items.count == 1, "已入库条目不被未刮削清理误删")
        }

        // 用例 13：垃圾结果扫描意图归属 + 当前挂载树可达性
        await MainActor.run {
            print("\n[Case 13] junkResultOwnership：旧扫描迟到不覆盖 + 移除不可达旧目录")
            let junkStore = PeachJunkFileStore.shared
            func result(_ source: String, startedAt: Date) -> PeachJunkScanResult {
                PeachJunkScanResult(candidates: [], directoryCount: 1, fileCount: 0, isPartial: false, source: source, startedAt: startedAt, status: source)
            }
            junkStore.replace(with: result("较新独立扫描", startedAt: Date(timeIntervalSince1970: 200)))
            junkStore.replace(with: result("较旧常规扫描", startedAt: Date(timeIntervalSince1970: 100)))
            check(junkStore.source == "较新独立扫描", "旧常规扫描晚完成不得覆盖较新独立扫描")
            junkStore.clear()
            junkStore.replace(with: result("清空后的旧任务", startedAt: Date(timeIntervalSinceNow: -1000)))
            check(junkStore.result == nil, "用户清空或开始新任务后，旧任务迟到结果不得复活")

            let rootKey = "acc-prune|root"
            let entries: [String: [Peach115Entry]] = [
                rootKey: [
                    Peach115Entry(id: "d1", entryID: "d1", name: "ABC-001", isDirectory: true, parentID: "root", bytes: 0, accountID: "acc-prune"),
                    Peach115Entry(id: "d2", entryID: "d2", name: "ABC-002", isDirectory: true, parentID: "root", bytes: 0, accountID: "acc-prune"),
                ],
                "acc-prune|d1": [Peach115Entry(id: "101", entryID: "101", name: "saved.url", isDirectory: false, parentID: "d1", bytes: 128, accountID: "acc-prune")],
                "acc-prune|d2": [Peach115Entry(id: "102", entryID: "102", name: "old.url", isDirectory: false, parentID: "d2", bytes: 128, accountID: "acc-prune")],
            ]
            // 当前根目录只剩 d1；d2 仅是旧快照残留，不应进入候选。
            var current = entries
            current[rootKey] = entries[rootKey]?.filter { $0.entryID == "d1" }
            let pruned = PeachMediaScanner.identifyJunkFiles(
                entriesByDirectory: current,
                roots: [Peach115Mount(accountID: "acc-prune", directoryID: "root", name: "LTX", path: "/LTX")]
            )
            check(pruned.directoryCount == 2 && pruned.candidates.map(\.name) == ["saved.url"],
                  "垃圾结果只覆盖当前挂载树，可达目录保留、不可达旧目录剔除")
            junkStore.clear()
        }

        print("\nPeakRSS(end): \(peakRSSKB()) KB")
        if failures.isEmpty {
            print("RESULT: PASS — 14 个用例全部通过，0 挂起 / 0 崩溃 / 0 断言失败")
            exit(0)
        } else {
            print("RESULT: FAIL — \(failures.count) 项失败：")
            for f in failures { print("  - \(f)") }
            exit(1)
        }
    }
}
