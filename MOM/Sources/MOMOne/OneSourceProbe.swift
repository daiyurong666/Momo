import Foundation

/// One 直链起播前的轻量排序器。
///
/// 5.1 的详情页会先跑线路测速，再只把选中的那条交给播放器；MOM 之前把同一
/// `video` / `video_file` 字段展开成十几条镜像后直接按顺序试，第一条镜像只要
/// 半死不活就会把起播拖到 30 秒看门狗。这里在真正创建 AVPlayerItem 之前，
/// 用 HEAD 并发确认前几条镜像是否可达，把最先返回 2xx/3xx 的地址提到最前面。
///
/// 只是排序，不做首帧预检：探测失败时保留原始顺序，播放器仍会按候选逐条兜底。
enum OneSourceProbe {
    private static let delegate = OneMediaTrustDelegate()
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }()

    static func ordered(
        _ urls: [URL],
        headers: [String: String] = [:],
        limit: Int = 4,
        timeout: TimeInterval = 1.4
    ) async -> [URL] {
        guard urls.count > 2 else { return urls }
        let head = Array(urls.prefix(max(2, limit)))
        let tail = Array(urls.dropFirst(head.count))

        var results: [(url: URL, latency: Int)] = []
        await withTaskGroup(of: (URL, Int?).self) { group in
            for url in head {
                group.addTask {
                    (url, await latency(for: url, headers: headers, timeout: timeout))
                }
            }
            for await (url, latency) in group {
                if let latency {
                    results.append((url, latency))
                }
            }
        }
        guard !results.isEmpty else { return urls }
        results.sort { $0.latency < $1.latency }
        let winners = results.map(\.url)
        let winnersSet = Set(winners.map(\.absoluteString))
        // 未探测的候选取原始顺序；探测失败但可能只是 HEAD 不受支持的地址也保留在尾部。
        let remaining = head.filter { !winnersSet.contains($0.absoluteString) } + tail
        var seen = Set<String>()
        return (winners + remaining).filter { seen.insert($0.absoluteString).inserted }
    }

    /// 真实媒体地址的轻量探测：GET + 1 字节 Range，收到响应头立即取消 task。
    /// 不能用 data(for:)：部分 CDN 忽略 Range 返回完整 MP4，会把探测变成下载整片。
    static func latency(for url: URL, headers: [String: String] = [:], timeout: TimeInterval = 2.5) async -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let start = Date()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else { return nil }
            // 403/404 是确定的失效；405 说明源站可达但边界请求被拒，仍可作为候选。
            guard (200...399).contains(http.statusCode) || http.statusCode == 405 else { return nil }
            return Int(Date().timeIntervalSince(start) * 1_000)
        } catch {
            return nil
        }
    }
}