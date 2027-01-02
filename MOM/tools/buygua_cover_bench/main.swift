import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CoverOutcome: Sendable {
    let index: Int
    let bytes: Int
    let seconds: Double
    let ok: Bool
}

@main
struct BuyGuaCoverBench {
    static func fetchOne(index: Int, item: BuyGuaItem, folder: URL) async -> CoverOutcome {
        let oneStart = Date()
        var ok = false
        var bytes = 0
        do {
            let raw = try await BuyGuaService.shared.imageData(remoteURL: item.coverRemote)
            if let plain = BuyGuaCrypto.decryptedImageData(raw), !plain.isEmpty {
                let isJPEG = plain.count > 2 && plain[plain.startIndex] == 0xFF && plain[plain.startIndex + 1] == 0xD8
                let isPNG = plain.count > 8 && Array(plain.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
                if isJPEG || isPNG {
                    bytes = plain.count
                    ok = true
                    try? plain.write(to: folder.appendingPathComponent("\(index).img"), options: .atomic)
                }
            }
        } catch {}
        return CoverOutcome(index: index, bytes: bytes, seconds: Date().timeIntervalSince(oneStart), ok: ok)
    }

    static func main() async {
        let target = 100
        let started = Date()
        var seen = Set<String>()
        var items: [BuyGuaItem] = []
        let categories: [BuyGuaCategory] = [.recommend, .hot, .mustSee, .daily]
        outer: for category in categories {
            for page in 1...12 {
                do {
                    let result = try await BuyGuaService.shared.loadList(route: category.route, query: "", page: page)
                    for item in result.items where !item.coverRemote.isEmpty && seen.insert(item.coverRemote).inserted {
                        items.append(item)
                        if items.count >= target { break outer }
                    }
                    if !result.hasMore { break }
                } catch {
                    print("list-fail category=\(category.id) page=\(page) err=\(error.localizedDescription)")
                    break
                }
            }
        }
        let listElapsed = Date().timeIntervalSince(started)
        guard items.count >= target else {
            print("BENCH_FAIL 只拿到 \(items.count) 条列表项，不足 \(target)")
            exit(2)
        }
        let selected = Array(items.prefix(target))
        print(String(format: "LIST_OK count=%d elapsed=%.2fs", selected.count, listElapsed))

        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("buygua-cover-bench-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var results: [CoverOutcome] = []
        let networkStart = Date()
        let concurrency = 8

        await withTaskGroup(of: CoverOutcome.self) { group in
            var iterator = selected.enumerated().makeIterator()
            for _ in 0..<concurrency {
                guard let (index, item) = iterator.next() else { break }
                group.addTask { await fetchOne(index: index, item: item, folder: folder) }
            }
            while let outcome = await group.next() {
                results.append(outcome)
                if let (index, item) = iterator.next() {
                    group.addTask { await fetchOne(index: index, item: item, folder: folder) }
                }
            }
        }
        let networkElapsed = Date().timeIntervalSince(networkStart)
        let okResults = results.filter(\.ok)
        let success = okResults.count
        let avg = okResults.map(\.seconds).reduce(0, +) / Double(max(success, 1))
        let maxSec = okResults.map(\.seconds).max() ?? 0
        let totalBytes = okResults.map(\.bytes).reduce(0, +)
        print(String(format: "COLD_NETWORK covers=%d success=%d elapsed=%.2fs avg=%.2fs max=%.2fs totalMB=%.2f", target, success, networkElapsed, avg, maxSec, Double(totalBytes) / 1_048_576.0))

        let warmStart = Date()
        var warmHits = 0
        for index in 0..<success {
            let file = folder.appendingPathComponent("\(index).img")
            if let data = try? Data(contentsOf: file), data.count > 1024 { warmHits += 1 }
        }
        let warmElapsed = Date().timeIntervalSince(warmStart) * 1000.0
        print(String(format: "WARM_DISK covers=%d hits=%d elapsed=%.1fms (%.3fms/cover)", target, warmHits, warmElapsed, warmElapsed / Double(max(warmHits, 1))))
        try? FileManager.default.removeItem(at: folder)

        let pass = success >= 98 && warmHits == success
        print(pass ? "BENCH_PASS" : "BENCH_FAIL")
        exit(pass ? 0 : 1)
    }
}
