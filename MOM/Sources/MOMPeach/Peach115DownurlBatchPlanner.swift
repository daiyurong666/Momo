import Foundation

/// 115 批量取链（downurl）分批规划：把 N 次分散取链合并为少量批量请求，降低 downurl 限速门占用。
/// 纯函数、无 UIKit 依赖，供入库读取与在线图片加载器共用，并可在 Linux 模拟器直接验证。
public enum Peach115DownurlBatchPlanner {
    /// 入库读取 115 NFO：每批 40 条记录合并成 1 次批量 downurl。
    public static let importNFOBatchSize = 40
    /// 在线图片加载器：最多 30 张图片合并成 1 次批量 downurl。
    public static let onlineImageBatchSize = 30
    /// 入库 NFO 下载并发数（批量取链后并发下载 NFO 到内存）。
    public static let importNFODownloadConcurrency = 24
    /// 在线图片下载并发数（取链后并发下载图片到内存）。
    public static let onlineImageDownloadConcurrency = 24

    public static func chunk<T>(_ items: [T], maxCount: Int) -> [[T]] {
        guard maxCount > 0, !items.isEmpty else { return [] }
        var result: [[T]] = []
        result.reserveCapacity((items.count + maxCount - 1) / maxCount)
        var index = 0
        while index < items.count {
            let end = min(index + maxCount, items.count)
            result.append(Array(items[index..<end]))
            index = end
        }
        return result
    }

    public static func requestCount(itemCount: Int, batchSize: Int) -> Int {
        guard itemCount > 0, batchSize > 0 else { return 0 }
        return (itemCount + batchSize - 1) / batchSize
    }
}