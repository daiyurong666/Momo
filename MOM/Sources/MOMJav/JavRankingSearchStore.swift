import Foundation
import MOMCloud
import MOMDesign
import MOMGate

/// JavRanking 站内搜索索引缓存（官方 `/zh-hans/search-index.json`，约 20MB）。
/// 关闭 MOM-Cloud 时走本机过门/直连；开启时经 MOM-Cloud 中转下载，并使用独立磁盘缓存。
/// 解析后的索引常驻内存（每种模式一份），每次搜索不再重复解析 20MB JSON。
public actor JavRankingSearchStore {
    public static let shared = JavRankingSearchStore()

    private let indexURL = URL(string: "https://javranking.cc/zh-hans/search-index.json")!
    private let cacheMaxAge: TimeInterval = 12 * 60 * 60
    private var memoryByMode: [Bool: (index: JavRankingSearchIndex, date: Date)] = [:]
    private var inFlightByMode: [Bool: Task<JavRankingSearchIndex, Error>] = [:]

    public func search(query: String, page: Int = 1) async throws -> JavPage {
        let index = try await loadIndex()
        return index.search(query: query, page: page)
    }

    /// 冷启动静默预取并落盘到版本化缓存目录，后续离线可检索。
    public func prefetch() async {
        _ = try? await loadIndex()
    }

    private func loadIndex() async throws -> JavRankingSearchIndex {
        let cloudEnabled = MOMCloudConfig.isEnabled
        if let entry = memoryByMode[cloudEnabled],
           Date().timeIntervalSince(entry.date) < cacheMaxAge {
            return entry.index
        }
        if let task = inFlightByMode[cloudEnabled] {
            return try await task.value
        }
        let url = indexURL
        let task = Task.detached(priority: .userInitiated) { () throws -> JavRankingSearchIndex in
            if let freshData = Self.readDiskCache(cloudEnabled: cloudEnabled, maxAge: 12 * 60 * 60),
               let freshIndex = JavRankingSearchIndex(data: freshData) {
                return freshIndex
            }
            let data = try await Self.fetchIndex(url: url, cloudEnabled: cloudEnabled)
            Self.writeDiskCache(data, cloudEnabled: cloudEnabled)
            guard let index = JavRankingSearchIndex(data: data) else {
                throw JavError.parse("JavRanking 搜索索引解析失败")
            }
            return index
        }
        inFlightByMode[cloudEnabled] = task
        do {
            let index = try await task.value
            inFlightByMode[cloudEnabled] = nil
            memoryByMode[cloudEnabled] = (index, Date())
            return index
        } catch {
            inFlightByMode[cloudEnabled] = nil
            // 网络失败时允许使用同模式的过期磁盘缓存，保证已成功搜索过的设备离线也能检索。
            if let stale = await Task.detached(priority: .utility, operation: {
                Self.readDiskCache(cloudEnabled: cloudEnabled, maxAge: nil).flatMap(JavRankingSearchIndex.init(data:))
            }).value {
                memoryByMode[cloudEnabled] = (stale, Date())
                return stale
            }
            throw error
        }
    }

    private static func fetchIndex(url: URL, cloudEnabled: Bool) async throws -> Data {
        let started = Date()
        let data: Data
        if cloudEnabled {
            data = try await JavCloudService.shared.fetchSearchIndexData()
        } else {
            data = try await JavRankingGateFetcher.fetchJSONData(
                url: url,
                headers: [
                    "Accept": "application/json",
                    "Referer": "https://javranking.cc/zh-hans/",
                ],
                timeout: 60
            )
        }
        guard data.count > 1024 else {
            throw JavError.parse("JavRanking 搜索索引返回为空")
        }
        MOMRuntimeLog.log("[Jav] JavRanking 搜索索引下载成功 mode=\(cloudEnabled ? "cloud" : "local") bytes=\(data.count) cost=\(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        return data
    }

    private static func cacheFileURL(cloudEnabled: Bool) -> URL? {
        if cloudEnabled {
            return MOMCacheNamespace.supportFile("cloud-javranking-search-index.json", in: "JavSearch")
        }
        return MOMCacheNamespace.supportFile("javranking-search-index.json", in: "JavSearch")
    }

    private static func readDiskCache(cloudEnabled: Bool, maxAge: TimeInterval?) -> Data? {
        guard let url = cacheFileURL(cloudEnabled: cloudEnabled),
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
              let modified = values.contentModificationDate,
              let data = try? Data(contentsOf: url),
              data.count > 1024 else { return nil }
        if let maxAge, Date().timeIntervalSince(modified) > maxAge { return nil }
        MOMRuntimeLog.log("[Jav] JavRanking 搜索索引命中磁盘缓存 mode=\(cloudEnabled ? "cloud" : "local") bytes=\(data.count)")
        return data
    }

    private static func writeDiskCache(_ data: Data, cloudEnabled: Bool) {
        guard let url = cacheFileURL(cloudEnabled: cloudEnabled) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            MOMRuntimeLog.log("[Jav] JavRanking 搜索索引写缓存失败 error=\(error.localizedDescription)")
        }
    }
}
