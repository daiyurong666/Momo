import Foundation
import MOMCloud

// MARK: - 远端配置加载

final class OneConfigLoader {
    static let defaultRemoteURL = URL(string: "https://gist.githubusercontent.com/ios151/17454c8d4caf1f813735e87710e4f24c/raw/one-config.json")!

    private let session: URLSession
    private let cacheURL: URL
    private let remoteURL: URL
    private let etagKey = "one.remoteconfig.etag"
    private let updatedKey = "one.remoteconfig.updatedat"
    private let cacheVersionKey = "one.remoteconfig.cacheversion"
    private let cacheVersion = "3"

    /// 旧版本缓存过期的远端配置（含失效 hosts / 旧加密上下文）会在启动 bootstrap 前污染线路，
    /// 表现为所有宿主都返回空响应并报“加解密失败：空数据”。升级后一次性丢弃旧缓存。
    private func ensureCacheVersion() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: cacheVersionKey) != cacheVersion else { return }
        try? FileManager.default.removeItem(at: cacheURL)
        defaults.removeObject(forKey: etagKey)
        defaults.removeObject(forKey: updatedKey)
        defaults.set(cacheVersion, forKey: cacheVersionKey)
    }

    private func discardCache() {
        try? FileManager.default.removeItem(at: cacheURL)
        UserDefaults.standard.removeObject(forKey: etagKey)
        UserDefaults.standard.removeObject(forKey: updatedKey)
        UserDefaults.standard.set(cacheVersion, forKey: cacheVersionKey)
    }

    init(session: URLSession = .shared, remoteURL: URL = OneConfigLoader.defaultRemoteURL) {
        self.session = session
        self.remoteURL = remoteURL
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        cacheURL = base.appendingPathComponent("mom-one-config.json")
    }

    func cached() -> OneRemoteConfig? {
        ensureCacheVersion()
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        guard let decoded = try? JSONDecoder().decode(OneRemoteConfig.self, from: data) else {
            discardCache()
            return nil
        }
        return decoded
    }

    func load() async -> (config: OneEffectiveConfig, source: String) {
        ensureCacheVersion()
        let cloudKey = "one:config"
        if MOMCloudFeatureFlags.isEnabled(.one), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            do {
                let data = try await MOMCloudClient.getData(path: "/api/one/config", timeout: 15)
                let remote = try JSONDecoder().decode(OneRemoteConfig.self, from: data)
                try? data.write(to: cacheURL, options: .atomic)
                UserDefaults.standard.set(cacheVersion, forKey: cacheVersionKey)
                UserDefaults.standard.set(Date(), forKey: updatedKey)
                MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                return (OneEffectiveConfig.merge(remote), "MOM-Cloud 配置")
            } catch {
                MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                if let cached = cached() {
                    return (OneEffectiveConfig.merge(cached), "本地缓存")
                }
                return (.default, "内置兜底")
            }
        }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(OneEffectiveConfig.builtinUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let etag = UserDefaults.standard.string(forKey: etagKey), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw OneError.decoding("远程配置没有 HTTP 响应")
            }
            if http.statusCode == 304, let cached = cached() {
                UserDefaults.standard.set(Date(), forKey: updatedKey)
                return (OneEffectiveConfig.merge(cached), "远端未更新（304）")
            }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 404 {
                    // gist 已删除/迁移：继续保留本地旧配置会让签名与接口失配，直接回到内置配置。
                    discardCache()
                    return (.default, "内置兜底")
                }
                throw OneError.http(status: http.statusCode)
            }
            let remote = try JSONDecoder().decode(OneRemoteConfig.self, from: data)
            try? data.write(to: cacheURL, options: .atomic)
            UserDefaults.standard.set(cacheVersion, forKey: cacheVersionKey)
            if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                UserDefaults.standard.set(etag, forKey: etagKey)
            }
            UserDefaults.standard.set(Date(), forKey: updatedKey)
            return (OneEffectiveConfig.merge(remote), "远端配置")
        } catch {
            if let cached = cached() {
                return (OneEffectiveConfig.merge(cached), "本地缓存")
            }
            return (.default, "内置兜底")
        }
    }
}

// MARK: - 线路轮换

final class OneHostDirectory {
    private var hosts: [URL]
    private var index = 0
    private let lock = NSLock()

    init(hosts: [URL]) {
        self.hosts = hosts
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return hosts
    }

    func replace(_ newHosts: [URL]) {
        guard !newHosts.isEmpty else { return }
        lock.lock()
        hosts = newHosts
        index = 0
        lock.unlock()
    }

    func markFailure(_ host: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard hosts.count > 1, let position = hosts.firstIndex(of: host) else { return }
        hosts.remove(at: position)
        hosts.append(host)
        index = 0
    }
}

// MARK: - HTTP 客户端

final class OneAPIClient: @unchecked Sendable {
    /// 5.1 `OneAppVersion = @"1.6.0"`：旧协议（<= 2.0.0）才下发 `video_download` 完整正片，
    /// 新版本协议只返回 4 分钟预览或占位地址。
    static let appVersion = "1.6.0"
    static let legacyUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let platform = "3"

    private let directory: OneHostDirectory
    private let urlSession: URLSession

    private let lock = NSLock()
    private var config: OneEffectiveConfig
    private var session: OneSession

    init(config: OneEffectiveConfig, session: OneSession, session urlSession: URLSession = .shared) {
        self.config = config
        self.session = session
        self.directory = OneHostDirectory(hosts: config.hosts)
        self.urlSession = urlSession
    }

    func update(session: OneSession) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    func update(domain: OneDomain) {
        lock.lock()
        if let hosts = domain.api, !hosts.isEmpty {
            let mergedStrings = config.hosts.map(\.absoluteString) + hosts
            var seen = Set<String>()
            let merged = mergedStrings.filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
            if !merged.isEmpty {
                config.hosts = merged
                directory.replace(merged)
            }
        }
        if let hosts = domain.image, !hosts.isEmpty {
            var seen = Set(config.imageHosts.map(\.absoluteString))
            config.imageHosts += hosts.filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
        }
        // `video_download` 的完整版 decrypt MP4 优先走 flutter_video_download /
        // flutter_video_play 域；旧解析只收 `video`，会漏掉上游实际下发的主域。
        let flutterVideoHosts = (domain.flutterVideoDownload ?? []) + (domain.flutterVideoPlay ?? [])
        if !flutterVideoHosts.isEmpty || !(domain.video ?? []).isEmpty {
            var seen = Set<String>()
            let mergedStrings = flutterVideoHosts + (domain.video ?? []) + config.videoHosts.map(\.absoluteString)
            config.videoHosts = mergedStrings
                .filter { seen.insert($0).inserted }
                .compactMap(URL.init(string:))
        }
        if !(domain.videoHls ?? []).isEmpty || !(domain.flutterTsDomain ?? []).isEmpty {
            var seen = Set<String>()
            let mergedStrings = (domain.flutterTsDomain ?? []) + (domain.videoHls ?? []) + config.hlsHosts.map(\.absoluteString)
            config.hlsHosts = mergedStrings
                .filter { seen.insert($0).inserted }
                .compactMap(URL.init(string:))
        }
        lock.unlock()
    }

    /// 远端配置真正落地：hosts / prefix / UA / 路径 / 加密参数全部热更新。
    func update(config newConfig: OneEffectiveConfig) {
        lock.lock()
        config = newConfig
        let merged = newConfig.hosts
        lock.unlock()
        if !merged.isEmpty {
            directory.replace(merged)
        }
    }

    func currentConfig() -> OneEffectiveConfig {
        snapshot().config
    }

    private func endpoint(_ key: String, fallback: String) -> String {
        snapshot().config.path(for: key, fallback: fallback)
    }

    private func snapshot() -> (config: OneEffectiveConfig, session: OneSession) {
        lock.lock()
        defer { lock.unlock() }
        return (config, session)
    }

    // MARK: 端点

    func bootstrap() async throws -> OneBootstrap {
        try await request(
            path: endpoint("bootstrap", fallback: "bootstrap"),
            fields: [
                "channel_code": "00",
                "device": "iPhone",
                "language": "zh",
                "source": "Apple Computer, Inc.",
                "user-agent": "CocoaCurveNx/2",
            ],
            as: OneBootstrap.self,
            includeToken: false
        )
    }

    func demandTags(modelId: Int, date: String) async throws -> [OneTag] {
        var fields = [
            "demand_tag_id": "0",
            "model_id": String(modelId),
            "page": "1",
            "size": "20",
            "sort": "published_at",
        ]
        if !date.isEmpty {
            fields["published_at"] = date
        }
        return try await request(
            path: endpoint("navigation/getDemandTagList", fallback: "navigation/getDemandTagList"),
            fields: fields,
            as: [OneTag].self
        )
    }

    func discovery(modelId: Int, page: Int, startDate: String, size: Int = 100) async throws -> [OneArticle] {
        var fields = [
            "model_id": String(modelId),
            "page": String(page),
            "size": String(size),
            "sort": "published_at",
        ]
        // 空 startDate 表示全部时间线；不要传空 published_at，避免上游按空日期过滤成空列表。
        if !startDate.isEmpty {
            fields["published_at"] = startDate
        }
        return try await request(
            path: endpoint("article/discovery", fallback: "article/discovery"),
            fields: fields,
            as: [OneArticle].self
        )
    }

    func search(keyword: String, modelId: Int, page: Int, size: Int = 24) async throws -> [OneArticle] {
        let path = endpoint("article/search", fallback: "article/search")
        let fields = [
            "keyword": keyword,
            "model_id": String(modelId),
            "page": String(page),
            "series_category": "0",
            "size": String(size),
            "sort": "published_at",
        ]
        // 搜索接口不能 16 路同时竞速：瞬时限流会全部返回 HTTP 200 + 空 data（日志里的「空数据」），
        // 页面再并发翻页时更严重。这里按健康线路轮转单线请求，空响应/失败先错峰重试，
        // 第 1 页必须拿到非空 data 才接受，从根上避免专区首屏被空响应误判为空列表。
        var lastError: Error?
        let hosts = directory.snapshot()
        guard !hosts.isEmpty else { throw OneError.noHost }
        for attempt in 0..<2 {
            let snapshot = snapshot()
            for offset in 0..<hosts.count {
                if Task.isCancelled { throw CancellationError() }
                let host = hosts[(offset + page + attempt) % hosts.count]
                do {
                    let envelope: OneEnvelope<[OneArticle]> = try await perform(
                        host: host,
                        path: path,
                        fields: fields,
                        as: [OneArticle].self,
                        config: snapshot.config,
                        session: snapshot.session,
                        includeToken: true
                    )
                    if let items = envelope.data {
                        if !items.isEmpty || page > 1 {
                            return items
                        }
                        lastError = OneError.transport("搜索返回空列表")
                    } else {
                        lastError = OneError.decoding("搜索缺少 data")
                    }
                } catch let error as OneError {
                    if case .unauthorized = error { throw error }
                    if case .business = error { throw error }
                    lastError = error
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                }
                directory.markFailure(host)
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
            try? await Task.sleep(nanoseconds: attempt == 0 ? 320_000_000 : 520_000_000)
        }
        throw lastError ?? OneError.transport("搜索失败")
    }

    func detail(id: Int) async throws -> OneArticle {
        try await request(path: endpoint("article/detail", fallback: "article/detail"), fields: ["id": String(id)], as: OneArticle.self)
    }

    func seriesList(page: Int = 1, size: Int = 20) async throws -> [OneSeries] {
        try await request(
            path: endpoint("series/manga/list", fallback: "series/manga/list"),
            fields: [
                "page": String(page),
                "size": String(size),
                "sort": "published_at",
                "type": "0",
            ],
            as: [OneSeries].self
        )
    }

    func seriesDetail(id: Int) async throws -> OneSeriesDetail {
        try await request(
            path: endpoint("series/chapters", fallback: "series/chapters"),
            fields: ["series_id": String(id)],
            as: OneSeriesDetail.self
        )
    }

    func lastArticleDate() async throws -> String? {
        let result: OneLastDate = try await request(
            path: endpoint("article/last/date", fallback: "article/last/date"),
            fields: [:],
            as: OneLastDate.self
        )
        return result.date
    }

    func comments(articleId: Int, page: Int, size: Int = 20) async throws -> [OneComment] {
        try await request(
            path: endpoint("comment/list", fallback: "comment/list"),
            fields: [
                "article_id": String(articleId),
                "page": String(page),
                "size": String(size),
                "sorting": "likes",
            ],
            as: [OneComment].self
        )
    }

    /// 登录成功时服务端可能直接下发 user；失败时 data 为 null，message 带原因。
    func login(mobile: String, password: String) async throws -> OneLoginResponse {
        let envelope: OneEnvelope<OneUser> = try await send(
            path: endpoint("user/login", fallback: "user/login"),
            fields: [
                "area": "86",
                "login_type": "1",
                "mobile": mobile,
                "password": password,
            ],
            as: OneUser.self
        )
        if envelope.code == 200 {
            return OneLoginResponse(code: 200, message: envelope.message, data: envelope.data)
        }
        throw OneError.business(code: envelope.code, message: envelope.message ?? "登录失败")
    }

    func logout() async throws -> OneUser {
        try await request(path: endpoint("user/logout", fallback: "user/logout"), fields: [:], as: OneUser.self)
    }

    private func request<T: Decodable>(
        path: String,
        fields: [String: String],
        as type: T.Type,
        includeToken: Bool = true,
        preferNonEmpty: Bool = false
    ) async throws -> T {
        let envelope: OneEnvelope<T> = try await send(
            path: path,
            fields: fields,
            as: type,
            includeToken: includeToken,
            preferNonEmpty: preferNonEmpty
        )
        guard let value = envelope.data else {
            throw OneError.decoding("\(path) 缺少 data")
        }
        return value
    }

    private struct OneHostAttempt<T: Decodable>: @unchecked Sendable {
        let host: URL
        let envelope: OneEnvelope<T>?
        let error: OneError?
        let fatal: Bool
        let cancelled: Bool
    }

    private func send<T: Decodable>(
        path: String,
        fields: [String: String],
        as type: T.Type,
        includeToken: Bool = true,
        preferNonEmpty: Bool = false
    ) async throws -> OneEnvelope<T> {
        let snapshot = snapshot()
        let hosts = directory.snapshot()
        guard !hosts.isEmpty else { throw OneError.noHost }

        // 16 条 API 线路并发竞速：旧实现按 host 串行 + 每条 20s 超时，最坏会
        // 卡在加载态数分钟，One 首页顶部菜单也因 loading 被禁用。现在全部并发、
        // 首个成功立即返回并取消其余请求；整体等待上限由单请求 8s 超时兜底。
        let result: OneHostAttempt<T> = await withTaskGroup(of: OneHostAttempt<T>.self) { group in
            for host in hosts {
                group.addTask { [self] in
                    do {
                        let envelope = try await perform(
                            host: host,
                            path: path,
                            fields: fields,
                            as: type,
                            config: snapshot.config,
                            session: snapshot.session,
                            includeToken: includeToken
                        )
                        return OneHostAttempt(host: host, envelope: envelope, error: nil, fatal: false, cancelled: false)
                    } catch is CancellationError {
                        return OneHostAttempt(host: host, envelope: nil, error: .transport("已取消"), fatal: false, cancelled: true)
                    } catch let url as URLError where url.code == .cancelled {
                        return OneHostAttempt(host: host, envelope: nil, error: .transport("已取消"), fatal: false, cancelled: true)
                    } catch let error as OneError {
                        let fatal: Bool
                        switch error {
                        case .unauthorized, .business:
                            fatal = true
                        case .transport, .http, .noHost, .crypto, .decoding:
                            // 单个线路返回空串/坏密文不应该盖住其他线路的成功响应或真实网络错误。
                            fatal = false
                        }
                        return OneHostAttempt(host: host, envelope: nil, error: error, fatal: fatal, cancelled: false)
                    } catch {
                        return OneHostAttempt(host: host, envelope: nil, error: .transport(error.localizedDescription), fatal: false, cancelled: false)
                    }
                }
            }

            var lastFailure: OneHostAttempt<T>?
            var fatalFailure: OneHostAttempt<T>?
            var emptyEnvelope: OneHostAttempt<T>?
            var sawCancelled = false
            for await attempt in group {
                if let envelope = attempt.envelope {
                    let hasData: Bool
                    if let array = envelope.data as? [Any] {
                        hasData = !array.isEmpty
                    } else {
                        hasData = envelope.data != nil
                    }
                    if !preferNonEmpty || hasData {
                        group.cancelAll()
                        return attempt
                    }
                    if emptyEnvelope == nil { emptyEnvelope = attempt }
                    continue
                }
                if attempt.cancelled {
                    sawCancelled = true
                    continue
                }
                if let error = attempt.error {
                    OneRuntimeLog.write("线路 \(attempt.host.host ?? "未知") 失败：\(error.localizedDescription)")
                    if attempt.fatal {
                        if fatalFailure == nil { fatalFailure = attempt }
                    } else {
                        directory.markFailure(attempt.host)
                        lastFailure = attempt
                    }
                }
            }
            if let emptyEnvelope { return emptyEnvelope }
            if let fatalFailure { return fatalFailure }
            if let lastFailure { return lastFailure }
            if sawCancelled && Task.isCancelled {
                return OneHostAttempt(host: hosts[0], envelope: nil, error: .transport("已取消"), fatal: false, cancelled: true)
            }
            return OneHostAttempt(host: hosts[0], envelope: nil, error: .noHost, fatal: false, cancelled: false)
        }

        if let envelope = result.envelope { return envelope }
        if result.cancelled || Task.isCancelled { throw CancellationError() }
        if let url = result.error {
            if case .transport("已取消") = url { throw CancellationError() }
            OneRuntimeLog.write("全部线路均失败，最后错误：\(url.localizedDescription)")
            throw url
        }
        throw OneError.noHost
    }

    private func perform<T: Decodable>(
        host: URL,
        path: String,
        fields: [String: String],
        as type: T.Type,
        config: OneEffectiveConfig,
        session: OneSession,
        includeToken: Bool
    ) async throws -> OneEnvelope<T> {
        let prefix = config.prefixes.first ?? "v2.5"
        let base = host.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/" + prefix + "/" + path) else {
            throw OneError.transport("线路地址无效")
        }

        let crypto = OneCryptoContext(config: config)
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let sign = OneCrypto.sign(
            platform: Self.platform,
            timestamp: timestamp,
            userKey: session.userKey,
            uuid: session.uuid,
            context: crypto
        )

        // 5.1 请求体只放业务参数：token / user-key 仅走请求头，避免新协议分支。
        _ = includeToken
        let form = Self.formEncode(fields)
        let body = try OneCrypto.encryptedForm(form, context: crypto)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.httpBody = Data(body.utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.appVersion, forHTTPHeaderField: "app-version")
        request.setValue("0.0.0.0", forHTTPHeaderField: "ip")
        request.setValue(Self.platform, forHTTPHeaderField: "platform")
        request.setValue(session.uuid, forHTTPHeaderField: "uuid")
        request.setValue(session.userKey, forHTTPHeaderField: "user-key")
        request.setValue(timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(sign, forHTTPHeaderField: "sign")
        request.setValue(Self.legacyUserAgent, forHTTPHeaderField: "User-Agent")
        if !session.token.isEmpty {
            request.setValue(session.token, forHTTPHeaderField: "token")
        }

        let data: Data
        let statusCode: Int?
        if MOMCloudFeatureFlags.isEnabled(.one) {
            do {
                let result = try await MOMCloudRelay.send(
                    module: "one",
                    url: url,
                    method: "POST",
                    headers: request.allHTTPHeaderFields ?? [:],
                    body: request.httpBody,
                    timeout: 25
                )
                data = result.data
                statusCode = result.statusCode
            } catch is CancellationError {
                throw CancellationError()
            } catch let url as URLError where url.code == .cancelled {
                throw CancellationError()
            } catch {
                throw OneError.transport("MOM-Cloud：\(error.localizedDescription)")
            }
        } else {
            let response: URLResponse
            do {
                (data, response) = try await urlSession.data(for: request)
            } catch let url as URLError where url.code == .cancelled {
                throw CancellationError()
            }
            statusCode = (response as? HTTPURLResponse)?.statusCode
        }
        if let statusCode, !(200..<300).contains(statusCode) {
            throw OneError.http(status: statusCode)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw OneError.decoding("响应不是 UTF-8 文本")
        }

        let plain = try OneCrypto.decodeResponse(text, context: crypto)
        let envelope: OneEnvelope<T>
        do {
            envelope = try JSONDecoder().decode(OneEnvelope<T>.self, from: plain)
        } catch {
            throw OneError.decoding(error.localizedDescription)
        }

        if envelope.code == 401 {
            throw OneError.unauthorized(envelope.message ?? "请求被拒绝")
        }
        guard [0, 1, 200].contains(envelope.code) else {
            throw OneError.business(
                code: envelope.code,
                message: envelope.message ?? "未知错误"
            )
        }
        return envelope
    }

    private static func formEncode(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.keys.sorted().map { key in
            let name = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let value = (fields[key] ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            return name + "=" + value
        }.joined(separator: "&")
    }

    // MARK: 地址拼接

    func absoluteURL(path: String?, hosts: [URL]) -> URL? {
        absoluteURLs(path: path, hosts: hosts).first
    }

    /// 同一张图可能有多个镜像域名；按顺序返回，UI 在失败时自动换下一个。
    func absoluteURLs(path: String?, hosts: [URL]) -> [URL] {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            guard let original = URL(string: raw) else { return [] }
            var result: [URL] = []
            // 上游有些条目直接返回绝对 HTTPS 媒体地址；AVPlayer 对自签证书的
            // 处理不可控，而同一 CDN 的 HTTP 端点可用。命中已知媒体域名时
            // 先给 HTTP 候选，再保留原 HTTPS 地址兜底。
            let knownHosts = Set(hosts.compactMap { $0.host?.lowercased() })
            if original.scheme?.lowercased() == "https",
               let host = original.host?.lowercased(),
               knownHosts.contains(host),
               let http = URL(string: raw.replacingOccurrences(of: "https://", with: "http://", options: [.anchored, .caseInsensitive])) {
                result.append(http)
            }
            result.append(original)

            // 绝对地址的域名可能已经失效或证书异常；把同一路径再拼到配置的
            // 图片 / 视频镜像域名上，作为真正的兜底，而不是只给原站地址。
            let path = original.path
            if !path.isEmpty {
                let suffix = path.hasPrefix("/") ? path : "/" + path
                let query = original.query.map { "?" + $0 } ?? ""
                for host in hosts {
                    let base = host.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if let url = URL(string: base + suffix + query), !result.contains(url) {
                        result.append(url)
                    } else if let encoded = (suffix + query).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                              let url = URL(string: base + encoded), !result.contains(url) {
                        result.append(url)
                    }
                }
            }
            return result
        }
        var result: [URL] = []
        for host in hosts {
            let base = host.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let suffix = raw.hasPrefix("/") ? raw : "/" + raw
            if let url = URL(string: base + suffix), !result.contains(url) {
                result.append(url)
            } else if let encoded = suffix.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let url = URL(string: base + encoded), !result.contains(url) {
                result.append(url)
            }
        }
        return result
    }
}