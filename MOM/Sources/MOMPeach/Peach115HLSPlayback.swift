import Foundation

// MARK: - 直链后台预热缓存
//
// 115 downurl 走令牌桶（约 1.4 秒/次），不能让它阻塞 HLS 首帧。
// 转码 HLS 预检通过时立即返回，直链并发预热并缓存 5 分钟：
// - HLS 403 / 非清单时才等待直链作为唯一源；
// - 首次 HLS 起播失败后再次点播 / 重试时，缓存直链直接追加为第二候选，零额外等待；
// - HLS 预检异常变慢时，先完成的直链抢先兜底，不再被 12 秒 HLS 超时拖住。

private final class Peach115DirectPlaybackCache: @unchecked Sendable {
    static let shared = Peach115DirectPlaybackCache()

    private let lock = PeachLock()
    private let ttl: TimeInterval = 300
    private var items: [String: (expires: Date, sources: [Peach115PlaybackSource])] = [:]
    private var inflight: [String: Task<[Peach115PlaybackSource], Error>] = [:]

    func cached(for key: String) -> [Peach115PlaybackSource]? {
        lock.withLock {
            guard let item = items[key] else { return nil }
            if item.expires <= Date() {
                items.removeValue(forKey: key)
                return nil
            }
            return item.sources
        }
    }

    func warmOrFetch(
        key: String,
        operation: @escaping @Sendable () async throws -> [Peach115PlaybackSource]
    ) -> (cached: [Peach115PlaybackSource]?, task: Task<[Peach115PlaybackSource], Error>?) {
        lock.lock()
        defer { lock.unlock() }
        if let item = items[key] {
            if item.expires > Date() { return (item.sources, nil) }
            items.removeValue(forKey: key)
        }
        if let existing = inflight[key] {
            return (nil, existing)
        }
        let task = Task(priority: .userInitiated) { [weak self] in
            do {
                let sources = try await operation()
                self?.store(sources, for: key)
                return sources
            } catch {
                self?.clearInflight(key)
                throw error
            }
        }
        inflight[key] = task
        return (nil, task)
    }

    private func store(_ sources: [Peach115PlaybackSource], for key: String) {
        lock.withLock {
            items[key] = (Date().addingTimeInterval(ttl), sources)
            inflight.removeValue(forKey: key)
        }
    }

    private func clearInflight(_ key: String) {
        lock.withLock { _ = inflight.removeValue(forKey: key) }
    }
}

// MARK: - HLS / 直链竞速等待器

private enum PeachCandidateRaceEvent: @unchecked Sendable {
    case hls(Peach115PlaybackSource?)
    case direct(Result<[Peach115PlaybackSource], Error>)
    case timeout
}

/// 单次唤醒竞速盒：先到的事件胜出，后到事件直接丢弃，保证 continuation 只 resume 一次。
private final class PeachCandidateRaceBox: @unchecked Sendable {
    private let lock = PeachLock()
    private var continuation: CheckedContinuation<PeachCandidateRaceEvent, Never>?
    private var result: PeachCandidateRaceEvent?
    private var finished = false

    func resolve(_ event: PeachCandidateRaceEvent) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        result = event
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: event)
    }

    func wait() async -> PeachCandidateRaceEvent {
        await withCheckedContinuation { (continuation: CheckedContinuation<PeachCandidateRaceEvent, Never>) in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }
}

// MARK: - 115 转码 HLS 预检与播放候选（对齐 5.1 Cloud115Service 转码兜底）

extension Peach115Client {
    /// 115 转码 HLS 固定使用 115Browser 身份；清单与分片由回环网关继续注入同一组请求头。
    public static let transcodedHLSUserAgent = "Mozilla/5.0 115Browser/27.0.5.7"
    public static let transcodedHLSQualityLabel = "115 转码"
    private static let transcodedHLSMaxBytes = 4 * 1024 * 1024

    /// 从 115 转码 master playlist 的 `RESOLUTION=` 读取真实分辨率；无 RESOLUTION 时返回 nil，
    /// 由 Jav 层继续探测首分片，不再写死「自动」。
    public static func transcodedPlaylistResolution(from text: String) -> (width: Int, height: Int, label: String)? {
        var bestWidth = 0
        var bestHeight = 0
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.uppercased().hasPrefix("#EXT-X-STREAM-INF"),
                  let range = line.range(of: "RESOLUTION=", options: .caseInsensitive) else { continue }
            let token = line[range.upperBound...].prefix { $0 != "," && $0 != "\"" && !$0.isWhitespace }
            let parts = token.lowercased().split(separator: "x")
            guard parts.count >= 2, let width = Int(parts[0]), let height = Int(parts[1]), height > bestHeight else { continue }
            bestWidth = width
            bestHeight = height
        }
        guard bestHeight > 0 else { return nil }
        let label: String
        if bestHeight >= 2160 { label = "4K" }
        else if bestHeight >= 1440 { label = "1440P" }
        else if bestHeight >= 1080 { label = "1080P" }
        else if bestHeight >= 720 { label = "720P" }
        else if bestHeight >= 480 { label = "480P" }
        else if bestHeight >= 360 { label = "360P" }
        else { label = "\(bestHeight)P" }
        return (bestWidth, bestHeight, label)
    }

    /// 预检 `https://115.com/api/video/m3u8/<pickcode>.m3u8`：
    /// 只有 HTTPS、HTTP 200、响应体不超过 4MB、正文以 `#EXTM3U` 开头且最终地址仍为 HTTPS 时才认为是可用转码源。
    /// 115 对无效/未转码 pickcode 会返回 HTTP 200 + JSON 错误，因此不能只看状态码。
    public func resolveTranscodedPlaylist(
        pickCode: String,
        accountID: String = "",
        fallbackCookie: String = ""
    ) async -> Peach115PlaybackSource? {
        let code = pickCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty,
              code.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) == nil else {
            return nil
        }
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        var cookie = Peach115AccountStore.shared.cookie(for: target)
        if cookie.isEmpty { cookie = Peach115AccountStore.shared.activeCookie }
        if cookie.isEmpty { cookie = fallbackCookie }
        guard !cookie.isEmpty else { return nil }
        guard let url = URL(string: "https://115.com/api/video/m3u8/\(code).m3u8") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(Self.transcodedHLSUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/vnd.apple.mpegurl, application/x-mpegURL, text/plain, */*", forHTTPHeaderField: "Accept")

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                PeachLog("[115云播] 转码 HLS 预检无 HTTP 响应 pickcode=\(code.prefix(10))")
                return nil
            }
            guard http.statusCode == 200 else {
                let businessCode = Self.transcodedErrorCode(data)
                PeachLog("[115云播] 转码 HLS 不可用 pickcode=\(code.prefix(10)) status=\(http.statusCode) bytes=\(data.count) code=\(businessCode)")
                return nil
            }
            guard data.count > 0, data.count <= Self.transcodedHLSMaxBytes else {
                PeachLog("[115云播] 转码 HLS 响应体超限或为空 pickcode=\(code.prefix(10)) bytes=\(data.count)")
                return nil
            }
            let text = String(data: data, encoding: .utf8) ?? ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#EXTM3U") else {
                let businessCode = Self.transcodedErrorCode(data)
                PeachLog("[115云播] 转码 HLS 返回非清单 pickcode=\(code.prefix(10)) status=200 bytes=\(data.count) code=\(businessCode)")
                return nil
            }
            guard let finalURL = http.url, finalURL.scheme?.lowercased() == "https" else {
                PeachLog("[115云播] 转码 HLS 最终地址非 HTTPS pickcode=\(code.prefix(10))")
                return nil
            }
            let playbackCookie = Peach115Signer.playbackCookie(baseCookie: cookie, response: http)
            let headers = [
                "User-Agent": Self.transcodedHLSUserAgent,
                "Referer": "https://115.com/",
                "Cookie": playbackCookie,
            ]
            let resolution = Self.transcodedPlaylistResolution(from: text)
            PeachLog("[115云播] 转码 HLS 可用 pickcode=\(code.prefix(10)) bytes=\(data.count) cookieLen=\(playbackCookie.count) quality=\(resolution?.label ?? Self.transcodedHLSQualityLabel)")
            return Peach115PlaybackSource(
                urlString: url.absoluteString,
                width: resolution?.width ?? 0,
                height: resolution?.height ?? 0,
                qualityLabel: resolution?.label ?? Self.transcodedHLSQualityLabel,
                headers: headers
            )
        } catch {
            PeachLog("[115云播] 转码 HLS 预检失败 pickcode=\(code.prefix(10)) error=\(error.localizedDescription)")
            return nil
        }
    }

    /// 播放候选：转码 HLS 秒开优先，原文件 downurl 直链并发预热并作为回退兜底。
    ///
    /// - HLS 快速可用：只等 HLS 预检（约 0.4–0.5s），不再等 downurl 令牌桶（约 1.4s）；直链在后台
    ///   预热进 5 分钟缓存，重试 / 再次点播时直接附加为第二候选。
    /// - HLS 403 / 非清单：等待直链结果作为唯一播放源，保留原有直链兜底能力。
    /// - HLS 变慢而直链先完成：直链抢先返回，不被 HLS 12 秒超时拖住；HLS 可用但已有缓存直链命中时
    ///   最多等 HLS 1.2 秒，超时直接用缓存直链。
    /// - 并发调用同一 pickcode 时直链预热单飞复用，避免重复消耗 115 downurl 配额。
    public func resolvePlaybackCandidates(
        pickCode: String,
        accountID: String = "",
        fallbackCookie: String = ""
    ) async throws -> [Peach115PlaybackSource] {
        let code = pickCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            throw PeachError.message("该条目缺少 115 pickcode，无法取链播放")
        }
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        let cacheKey = "\(target)|\(code)"
        let slot = Peach115DirectPlaybackCache.shared.warmOrFetch(key: cacheKey) { [self] in
            do {
                return try await self.resolvePlaybackSources(
                    pickCode: code,
                    accountID: target,
                    fallbackCookie: fallbackCookie
                )
            } catch {
                PeachLog("[115云播] 原文件直链后台预热失败 pickcode=\(code.prefix(10)) error=\(error.localizedDescription)")
                throw error
            }
        }

        let hlsTask = Task<Peach115PlaybackSource?, Never> { [self] in
            await self.resolveTranscodedPlaylist(
                pickCode: code,
                accountID: target,
                fallbackCookie: fallbackCookie
            )
        }
        let race = PeachCandidateRaceBox()
        Task {
            let hls = await hlsTask.value
            race.resolve(.hls(hls))
        }
        if let directTask = slot.task {
            Task {
                do {
                    let direct = try await directTask.value
                    race.resolve(.direct(.success(direct)))
                } catch {
                    race.resolve(.direct(.failure(error)))
                }
            }
        } else if slot.cached != nil {
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                race.resolve(.timeout)
            }
        }

        let first = await race.wait()
        var sources: [Peach115PlaybackSource] = []
        var transcoded: Peach115PlaybackSource?
        var direct: [Peach115PlaybackSource] = []
        var directError: Error?

        switch first {
        case .hls(let hls):
            if let hls {
                transcoded = hls
                sources.append(hls)
                if let cached = slot.cached {
                    appendDeduplicated(cached, to: &sources)
                    PeachLog("[115云播] 播放候选就绪 pickcode=\(code.prefix(10)) hls=1 direct=\(cached.count) fast=1 warm=0")
                } else {
                    let warm = slot.task == nil ? 0 : 1
                    PeachLog("[115云播] 播放候选就绪 pickcode=\(code.prefix(10)) hls=1 direct=0 fast=1 warm=\(warm)")
                }
                return sources
            }
            if let cached = slot.cached {
                direct = cached
            } else if let task = slot.task {
                do {
                    direct = try await task.value
                } catch {
                    directError = error
                }
            }
        case .direct(let result):
            switch result {
            case .success(let value):
                hlsTask.cancel()
                direct = value
            case .failure(let error):
                directError = error
                // 直链失败时 HLS 若仍在途，继续等它，避免可播资源被直接判死。
                if let lateHLS = await hlsTask.value {
                    transcoded = lateHLS
                    sources.append(lateHLS)
                }
            }
        case .timeout:
            hlsTask.cancel()
            if let cached = slot.cached {
                PeachLog("[115云播] HLS 预检超过 1.2s，直接用缓存直链 pickcode=\(code.prefix(10)) hls=0 direct=\(cached.count) fast=0 warm=0 timeout=1")
                return cached
            }
        }

        appendDeduplicated(direct, to: &sources)
        guard !sources.isEmpty else {
            if let directError { throw directError }
            throw PeachError.message("115 未返回可播放地址，请检查账号下载权限或资源是否已失效")
        }
        if let directError {
            PeachLog("[115云播] 原文件直链失败，已回退转码 HLS pickcode=\(code.prefix(10)) error=\(directError.localizedDescription)")
        } else {
            PeachLog("[115云播] 播放候选就绪 pickcode=\(code.prefix(10)) hls=\(transcoded == nil ? 0 : 1) direct=\(direct.count) fast=0 warm=0")
        }
        return sources
    }

    private func appendDeduplicated(_ direct: [Peach115PlaybackSource], to sources: inout [Peach115PlaybackSource]) {
        for item in direct where !sources.contains(where: { $0.urlString == item.urlString }) {
            sources.append(item)
        }
    }

    private static func transcodedErrorCode(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "-" }
        if let number = json["code"] as? NSNumber { return number.stringValue }
        if let text = json["code"] as? String { return text }
        return "-"
    }
}