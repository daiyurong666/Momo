import Foundation

public struct Peach115ValidatedAccount {
    public let nickname: String
    public let userID: String
    public let cookie: String
}

public enum Peach115UploadFailure: Error, LocalizedError {
    case refreshTicket(String)
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .refreshTicket(let text): return "上传票据已失效：\(text)"
        case .failed(let text): return text
        }
    }
}

/// 115 网络客户端：扫码登录、状态校验、列目录、写操作、downurl 播放取链、OSS 两阶段上传。
public final class Peach115Client {
    public static let shared = Peach115Client()

    private let session: URLSession
    private let longPollSession: URLSession
    private let webUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1"
    private let webWriteUA = "Mozilla/5.0 115Browser/36.0.1"
    private let browserUA = "Mozilla/5.0 115Browser/27.0.5.7"

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)

        let pollConfig = URLSessionConfiguration.ephemeral
        pollConfig.httpShouldSetCookies = false
        pollConfig.httpCookieStorage = nil
        pollConfig.timeoutIntervalForRequest = 45
        pollConfig.timeoutIntervalForResource = 50
        pollConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        longPollSession = URLSession(configuration: pollConfig)
    }

    // MARK: - 通用请求

    private func formBody(_ fields: [(String, String)]) -> Data {
        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    /// 硬超时网络竞速盒：URLSession 的 timeoutIntervalForRequest 只是空闲超时，
    /// 服务端不回包或 HTTP/2 连接卡住时可能永不触发；这里用 DispatchWorkItem 强制取消 dataTask 并只 resume 一次，
    /// 同时响应 Swift Task 取消，避免结构化并发任务组在超时后仍等待未响应取消的子任务。
    private final class PeachHTTPRace: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        private var task: URLSessionDataTask?
        private var timer: DispatchWorkItem?
        private var finished = false
        private var timedOut = false

        func install(continuation: CheckedContinuation<(Data, URLResponse), Error>) {
            lock.lock()
            if finished {
                lock.unlock()
                continuation.resume(throwing: PeachError.cancelled)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func attach(task: URLSessionDataTask) {
            lock.lock()
            let alreadyFinished = finished
            if !alreadyFinished { self.task = task }
            lock.unlock()
            if alreadyFinished { task.cancel() }
        }

        func attach(timer: DispatchWorkItem) {
            lock.lock()
            let alreadyFinished = finished
            if !alreadyFinished { self.timer = timer }
            lock.unlock()
            if alreadyFinished { timer.cancel() }
        }

        func finish(_ result: Result<(Data, URLResponse), Error>, timedOut: Bool = false) {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            finished = true
            if timedOut { self.timedOut = true }
            let continuation = self.continuation
            self.continuation = nil
            let task = self.task
            self.task = nil
            let timer = self.timer
            self.timer = nil
            lock.unlock()
            timer?.cancel()
            task?.cancel()
            continuation?.resume(with: result)
        }
    }

    private func send(_ request: URLRequest, using target: URLSession? = nil, timeout: TimeInterval? = nil) async throws -> (Data, HTTPURLResponse) {
        let active = target ?? session
        let hardTimeout: TimeInterval = {
            if let timeout, timeout > 0 { return timeout }
            if active === longPollSession { return 45 }
            return 15
        }()
        let race = PeachHTTPRace()
        let path = request.url?.path ?? "unknown"
        let result: (Data, URLResponse)
        do {
            result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                    race.install(continuation: continuation)
                    let dataTask = active.dataTask(with: request) { data, response, error in
                        if let error {
                            if let urlError = error as? URLError, urlError.code == .cancelled {
                                race.finish(.failure(PeachError.cancelled))
                            } else {
                                race.finish(.failure(PeachError.message("115 网络请求失败：\(error.localizedDescription)")))
                            }
                            return
                        }
                        guard let response else {
                            race.finish(.failure(PeachError.message("115 响应格式异常")))
                            return
                        }
                        race.finish(.success((data ?? Data(), response)))
                    }
                    race.attach(task: dataTask)
                    dataTask.resume()
                    let timer = DispatchWorkItem {
                        PeachLog("115 请求硬超时 path=\(path) 超过 \(Int(hardTimeout)) 秒，已取消连接")
                        race.finish(.failure(PeachError.message("115 请求超时（\(Int(hardTimeout)) 秒），请重试")), timedOut: true)
                    }
                    race.attach(timer: timer)
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + hardTimeout, execute: timer)
                }
            } onCancel: {
                race.finish(.failure(PeachError.cancelled))
            }
        } catch let error as PeachError {
            throw error
        } catch is CancellationError {
            throw PeachError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw PeachError.cancelled
        } catch {
            throw PeachError.message("115 网络请求失败：\(error.localizedDescription)")
        }
        guard let http = result.1 as? HTTPURLResponse else {
            throw PeachError.message("115 响应格式异常")
        }
        return (result.0, http)
    }

    /// 真实扫描/接口流量计量：列目录、播放取链与其它 115 接口按响应体大小归集。
    private func recordTraffic(dataCount: Int, url: URL) {
        let path = url.path.lowercased()
        let category: String
        if path.contains("/files") || path.contains("show_dir") {
            category = "115 列目录"
        } else if path.contains("downurl") || path.contains("play") {
            category = "115 播放取链"
        } else if url.host?.contains("uplb") == true || url.host?.contains("aliyuncs") == true {
            category = "115 上传"
        } else {
            category = "115 接口"
        }
        let directoryID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "cid" })?.value ?? ""
        PeachTrafficMeter.shared.record(bytes: max(0, dataCount), category: category, directoryID: directoryID)
    }

    private func parseJSON(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func errorFromJSON(_ json: [String: Any], status: Int, fallback: String) -> Error {
        let state = json["state"]
        let stateFalse: Bool
        if let number = state as? NSNumber { stateFalse = !number.boolValue }
        else if let text = state as? String { stateFalse = (text == "false" || text == "0") }
        else { stateFalse = false }
        let errno = (json["errno"] as? NSNumber)?.intValue ?? (json["errNo"] as? NSNumber)?.intValue ?? (json["code"] as? NSNumber)?.intValue ?? 0
        let message = (json["error"] as? String) ?? (json["message"] as? String) ?? (json["error_msg"] as? String) ?? (json["msg"] as? String) ?? fallback
        if status == 405 || status == 429 || errno == 405 || errno == 429 {
            return PeachError.network(405, message)
        }
        if status < 200 || status >= 300 {
            return PeachError.network(status, message.isEmpty ? fallback : message)
        }
        if stateFalse || (errno != 0 && errno != 990001) {
            if errno == 990001 { return PeachError.auth(message.isEmpty ? "115 Cookie 已失效，请重新登录" : message) }
            return PeachError.message(message.isEmpty ? fallback : message)
        }
        return PeachError.message(message.isEmpty ? fallback : message)
    }

    private func jsonTask(url: URL, method: String = "GET", cookie: String, fields: [(String, String)]? = nil, headers: [String: String] = [:], useWriteUA: Bool = true, timeout: TimeInterval? = nil, fallback: String = "115 请求失败") async throws -> ([String: Any], HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(useWriteUA ? webWriteUA : webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        if let host = url.host, host.hasSuffix("115.com") {
            request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let fields {
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = formBody(fields)
        }
        let (data, response) = try await send(request, timeout: timeout)
        recordTraffic(dataCount: data.count + (request.httpBody?.count ?? 0), url: url)
        guard let json = parseJSON(data) else {
            if response.statusCode == 405 || response.statusCode == 429 { throw PeachError.network(405, fallback) }
            if response.statusCode < 200 || response.statusCode >= 300 { throw PeachError.network(response.statusCode, fallback) }
            throw PeachError.message("115 返回了无法解析的响应")
        }
        if response.statusCode == 405 || response.statusCode == 429 {
            throw PeachError.network(405, (json["error"] as? String) ?? (json["message"] as? String) ?? fallback)
        }
        let state = json["state"]
        let stateFalse: Bool
        if let number = state as? NSNumber { stateFalse = !number.boolValue }
        else if let text = state as? String { stateFalse = (text == "false" || text == "0") }
        else { stateFalse = false }
        let errno = (json["errno"] as? NSNumber)?.intValue ?? (json["errNo"] as? NSNumber)?.intValue ?? (json["code"] as? NSNumber)?.intValue ?? 0
        if response.statusCode < 200 || response.statusCode >= 300 || stateFalse || (errno != 0 && errno != 990001 && errno != 0) {
            throw errorFromJSON(json, status: response.statusCode, fallback: fallback)
        }
        return (json, response)
    }

    private static func stringValue(_ any: Any?) -> String {
        guard let any else { return "" }
        if let text = any as? String { return text }
        if let number = any as? NSNumber { return number.stringValue }
        return ""
    }

    private static func intValue(_ any: Any?) -> Int {
        if let number = any as? NSNumber { return number.intValue }
        if let text = any as? String { return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }

    private static func boolValue(_ any: Any?) -> Bool {
        if let number = any as? NSNumber { return number.boolValue }
        if let text = any as? String { return text == "1" || text.lowercased() == "true" }
        return false
    }

    private func retryAfterSeconds(_ response: HTTPURLResponse) -> TimeInterval {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return 0 }
        if let seconds = TimeInterval(raw) { return min(86400, max(0, seconds)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        if let date = formatter.date(from: raw) { return min(86400, max(0, date.timeIntervalSinceNow)) }
        return 0
    }

    // MARK: - 登录（扫码）

    public func requestQRCode(clientApp: String = "web") async throws -> Peach115QRCode {
        let client = clientApp.isEmpty ? "web" : clientApp
        let tokenURL = URL(string: "https://qrcodeapi.115.com/api/1.0/\(client)/1.0/token/")!
        var request = URLRequest(url: tokenURL)
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        guard response.statusCode == 200, let json = parseJSON(data), let payload = json["data"] as? [String: Any] else {
            throw PeachError.message("115 二维码令牌获取失败")
        }
        let uid = Self.stringValue(payload["uid"])
        let time = Self.stringValue(payload["time"])
        let sign = Self.stringValue(payload["sign"])
        guard !uid.isEmpty, !time.isEmpty, !sign.isEmpty else {
            throw PeachError.message("115 二维码令牌字段不完整")
        }
        let imageURL = URL(string: "https://qrcodeapi.115.com/api/1.0/web/1.0/qrcode?uid=\(uid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? uid)")!
        var imageRequest = URLRequest(url: imageURL)
        imageRequest.setValue(webUA, forHTTPHeaderField: "User-Agent")
        let (imageData, imageResponse) = try await send(imageRequest)
        guard imageResponse.statusCode == 200, !imageData.isEmpty else {
            throw PeachError.message("115 二维码图片加载失败")
        }
        PeachLog("115 登录二维码已生成 client=\(client)")
        return Peach115QRCode(uid: uid, time: time, sign: sign, clientApp: client, imageData: imageData)
    }

    public func pollQRCode(_ qr: Peach115QRCode) async throws -> Peach115QRStatus {
        var components = URLComponents(string: "https://qrcodeapi.115.com/get/status/")!
        components.queryItems = [
            URLQueryItem(name: "uid", value: qr.uid),
            URLQueryItem(name: "time", value: qr.time),
            URLQueryItem(name: "sign", value: qr.sign),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request, using: longPollSession)
        guard response.statusCode == 200, let json = parseJSON(data) else {
            throw PeachError.message("115 扫码状态请求失败")
        }
        let payload = json["data"] as? [String: Any] ?? [:]
        if payload.isEmpty, (json["state"] as? NSNumber)?.boolValue == true {
            return .waiting
        }
        let code = Self.intValue(payload["status"] ?? json["status"])
        switch code {
        case 0: return .waiting
        case 1: return .scanned
        case 2: return .confirmed
        case -1: return .expired
        case -2: return .cancelled
        default: return .unknown
        }
    }

    public func confirmQRCode(_ qr: Peach115QRCode) async throws -> String {
        let url = URL(string: "https://passportapi.115.com/app/1.0/\(qr.clientApp.isEmpty ? "web" : qr.clientApp)/1.0/login/qrcode/")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        request.httpBody = formBody([("app", qr.clientApp.isEmpty ? "web" : qr.clientApp), ("account", qr.uid)])
        let (data, response) = try await send(request)
        guard let json = parseJSON(data), response.statusCode == 200 else {
            throw PeachError.message("115 登录确认失败")
        }
        let payload = json["data"] as? [String: Any] ?? [:]
        if let dict = payload["cookie"] as? [String: Any] {
            let parts = ["UID", "CID", "SEID", "KID"].compactMap { key -> String? in
                let value = Self.stringValue(dict[key])
                return value.isEmpty ? nil : "\(key)=\(value)"
            }
            return try Peach115Signer.normalizedCookie(parts.joined(separator: "; "))
        }
        if let raw = payload["cookie"] as? String {
            return try Peach115Signer.normalizedCookie(raw)
        }
        if let err = json["message"] as? String ?? json["error"] as? String {
            throw PeachError.auth("115 登录确认失败：\(err)")
        }
        throw PeachError.message("115 登录确认未返回 Cookie")
    }

    // MARK: - Cookie 校验

    public func validateCookie(_ rawCookie: String) async throws -> Peach115ValidatedAccount {
        let cookie = try Peach115Signer.normalizedCookie(rawCookie)
        var components = URLComponents(string: "https://my.115.com/")!
        components.queryItems = [
            URLQueryItem(name: "ct", value: "guide"),
            URLQueryItem(name: "ac", value: "status"),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000))),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await send(request)
        if response.statusCode == 405 || response.statusCode == 429 {
            throw PeachError.message("115 状态校验触发频率限制，请稍后重试")
        }
        // 5.1 口径：状态接口用 my.115.com 的 CookieCheck；Cookie 失效时 115 会 302 到 www.115.com 登录页，
        // URLSession 会自动跟随，最终返回 HTML 而不是 JSON。这里必须判为鉴权失效，不能当普通格式异常。
        guard let json = parseJSON(data) else {
            let finalHost = response.url?.host?.lowercased() ?? ""
            let html = String(data: data, encoding: .utf8) ?? ""
            if !finalHost.hasSuffix("my.115.com") || html.contains("115生活") || html.contains("window.location.href") {
                throw PeachError.auth("登录超时，请重新登录。")
            }
            throw PeachError.message("115 Cookie 状态响应不完整，请稍后重试")
        }
        let errno = (json["errno"] as? NSNumber)?.intValue ?? (json["errNo"] as? NSNumber)?.intValue ?? 0
        let serverMessage = (json["error"] as? String) ?? (json["message"] as? String) ?? ""
        if errno == 990001 {
            throw PeachError.auth(serverMessage.isEmpty ? "登录超时，请重新登录。" : serverMessage)
        }
        guard let state = json["state"] as? NSNumber else {
            throw PeachError.message("115 Cookie 状态响应不完整，请稍后重试")
        }
        guard state.boolValue else {
            throw PeachError.auth(serverMessage.isEmpty ? "115 登录超时或 Cookie 已失效，请重新登录" : serverMessage)
        }
        let payload = json["data"] as? [String: Any] ?? [:]
        let user = payload["user"] as? [String: Any] ?? [:]
        let nicknameCandidates = [payload["nickname"], payload["user_name"], payload["username"], user["nickname"], user["user_name"]]
        let nickname = nicknameCandidates.lazy.map { Self.stringValue($0) }.first { !$0.isEmpty } ?? "115 账号"
        let idCandidates = [payload["user_id"], payload["uid"], payload["userId"], user["user_id"], user["uid"]]
        let userID = idCandidates.lazy.map { Self.stringValue($0) }.first { !$0.isEmpty } ?? ""
        return Peach115ValidatedAccount(nickname: nickname, userID: userID, cookie: cookie)
    }

    // MARK: - 列目录

    public func browseDirectory(cid: String, offset: Int = 0, limit: Int = 1000, accountID: String = "", order: String = "user_ptime", ascending: Bool = false) async throws -> Peach115BrowsePage {
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        let cookie = Peach115AccountStore.shared.cookie(for: target)
        guard !cookie.isEmpty else { throw PeachError.auth("115 登录状态为空，无法读取目录") }
        let account = Peach115AccountStore.shared.accounts.first { $0.id == target }
        if let account, let cooldown = account.rateLimitedUntil, cooldown > Date() {
            throw PeachError.network(429, "115 列目录处于风控冷却期，\(Int(cooldown.timeIntervalSinceNow)) 秒后重试")
        }

        let gate = Peach115RateGate.shared
        let ticket: UInt64
        do {
            ticket = try await gate.acquireListSlot()
        } catch let error as PeachError {
            throw error
        } catch {
            if Task.isCancelled || error is CancellationError { throw PeachError.cancelled }
            throw PeachError.message("115 列目录排队失败：\(error.localizedDescription)")
        }
        let watchdogSeconds = gate.listWatchdogInterval
        let watchdogID = PeachWatchdog.shared.start(name: "列目录 cid=\(cid)", kind: "115-list", timeout: watchdogSeconds, onTimeout: {
            gate.expireListTask(token: ticket)
            PeachLog("115 列目录看门狗收口 cid=\(cid) ticket=\(ticket)")
        })

        var components = URLComponents(string: "https://webapi.115.com/files")!
        components.queryItems = [
            URLQueryItem(name: "aid", value: "1"),
            URLQueryItem(name: "cid", value: cid),
            URLQueryItem(name: "show_dir", value: "1"),
            URLQueryItem(name: "stdir", value: "1"),
            URLQueryItem(name: "o", value: order),
            URLQueryItem(name: "asc", value: ascending ? "1" : "0"),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "snap", value: "0"),
            URLQueryItem(name: "natsort", value: "1"),
            URLQueryItem(name: "format", value: "json"),
        ]
        do {
            let listURL = components.url!
            PeachLog("115 列目录请求发起 cid=\(cid) offset=\(offset) limit=\(limit) ticket=\(ticket)")
            // 列目录单次请求 8 秒硬超时：115 软风控常表现为连接挂起而不是返回 405/429，
            // 不能把界面拖在 15 秒 + 重试 30 秒里；超时后由扫描器延后重试并继续其它目录。
            let (json, _) = try await self.jsonTask(url: listURL, method: "GET", cookie: cookie, useWriteUA: true, timeout: 8.0, fallback: "115 目录读取失败")
            gate.listTaskDidFinish(token: ticket, status: 200, transportFailed: false)
            PeachWatchdog.shared.finish(watchdogID, note: "列目录成功")
            return parseDirectoryPage(json, cid: cid, offset: offset, limit: limit, accountID: target)
        } catch let error as PeachError {
            PeachLog("115 列目录失败 cid=\(cid) offset=\(offset) limit=\(limit) ticket=\(ticket) error=\(error.localizedDescription)")
            if case .network(let status, _) = error, status == 403 || status == 405 || status == 429 {
                gate.listTaskDidFinish(token: ticket, status: status, transportFailed: false, rateLimited: true)
                Peach115AccountStore.shared.markRateLimited(accountID: target, until: Date().addingTimeInterval(120))
                PeachWatchdog.shared.finish(watchdogID, note: "列目录风控 HTTP \(status)", timedOut: true)
                PeachLog("115 列目录 HTTP \(status) 风控，进入 120s 冷却 cid=\(cid) ticket=\(ticket)")
                throw PeachError.network(status, "115 列目录触发风控（HTTP \(status)），已停止并保存扫描进度，全局冷却 120 秒后可继续")
            }
            if case .message(let text) = error, text.contains("无法解析") || text.contains("登录") || text.lowercased().contains("html") {
                gate.listTaskDidFinish(token: ticket, status: 0, transportFailed: true)
                PeachWatchdog.shared.finish(watchdogID, note: "列目录返回 HTML/登录页", timedOut: true)
                throw PeachError.auth("115 列目录返回 HTML 或非 JSON（可能登录失效或触发人机验证），已停止扫描并保存进度")
            }
            if error.isCancellation {
                gate.listTaskDidFinish(token: ticket, status: 0, transportFailed: false, cancelled: true)
                PeachWatchdog.shared.cancel(watchdogID, note: "已取消")
                throw error
            }
            gate.listTaskDidFinish(token: ticket, status: 0, transportFailed: true)
            PeachWatchdog.shared.finish(watchdogID, note: error.localizedDescription, timedOut: true)
            throw error
        } catch {
            gate.listTaskDidFinish(token: ticket, status: 0, transportFailed: true)
            PeachWatchdog.shared.finish(watchdogID, note: "\(error)", timedOut: true)
            throw error
        }
    }

    private func parseDirectoryPage(_ json: [String: Any], cid: String, offset: Int, limit: Int, accountID: String) -> Peach115BrowsePage {
        let dataObject = json["data"] as? [String: Any]
        let rawList: [Any]
        if let array = json["data"] as? [Any] { rawList = array }
        else if let array = dataObject?["list"] as? [Any] { rawList = array }
        else if let array = json["list"] as? [Any] { rawList = array }
        else { rawList = [] }

        var entries: [Peach115Entry] = []
        var folderCount = 0
        var skippedEmpty = 0
        var skippedSelf = 0
        var skippedNoIdentity = 0
        for item in rawList {
            guard let row = item as? [String: Any] else { skippedEmpty += 1; continue }
            let nameRaw = Self.stringValue(row["n"] ?? row["name"] ?? row["file_name"] ?? row["fn"])
            let decodedName: String
            if nameRaw.contains("%"), let decoded = nameRaw.removingPercentEncoding { decodedName = decoded } else { decodedName = nameRaw }
            let name = decodedName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { skippedEmpty += 1; continue }

            // 严格镜像 5.1 Cloud115Service+Directory.m：
            // 115 网页端 /files 中文件夹行使用 cid 作为文件夹自身 ID（通常没有 fid）；
            // 文件行使用 fid 作为文件 ID、cid 作为父目录 ID，不能拿通用 id 字段覆盖文件夹判定。
            let explicitDirectory = Self.boolValue(row["is_dir"] ?? row["isDir"] ?? row["is_directory"])
            let categoryID = Self.stringValue(row["cid"])
            let fileID = Self.stringValue(row["fid"])
            let hasFileIdentity = !fileID.isEmpty
                || (row["file_id"] != nil && !(row["file_id"] is NSNull))
                || (row["pick_code"] != nil && !(row["pick_code"] is NSNull))
                || (row["pickcode"] != nil && !(row["pickcode"] is NSNull))
                || (row["pc"] != nil && !(row["pc"] is NSNull))
                || (row["sha"] != nil && !(row["sha"] is NSNull))
                || (row["sha1"] != nil && !(row["sha1"] is NSNull))
            let mRaw = row["m"]
            let mValue = Self.intValue(mRaw)
            let markedDirectory = (mRaw != nil) && mValue == 0 && !categoryID.isEmpty && fileID.isEmpty
            let isFolder = explicitDirectory || markedDirectory || (!categoryID.isEmpty && !hasFileIdentity)

            if isFolder {
                var folderID = categoryID
                if folderID.isEmpty && explicitDirectory {
                    folderID = Self.stringValue(row["category_id"] ?? row["id"] ?? row["fid"] ?? row["file_id"])
                }
                // 115 根目录列表偶尔带当前目录自身条目，跳过避免死循环。
                guard !folderID.isEmpty, folderID != cid else { skippedSelf += 1; continue }
                folderCount += 1
                let sizeRaw = max(0, max(Self.intValue(row["s"]), max(Self.intValue(row["size"]), max(Self.intValue(row["fs"]), Self.intValue(row["bytes"])))))
                let rawTime = row["t"] ?? row["user_ptime"] ?? row["ptime"] ?? row["create_time"] ?? row["te"]
                entries.append(Peach115Entry(
                    id: "\(accountID)|\(cid)|\(folderID)",
                    entryID: folderID,
                    name: name,
                    isDirectory: true,
                    pickCode: "",
                    parentID: cid,
                    fileID: "",
                    sha1: "",
                    bytes: UInt64(max(0, sizeRaw)),
                    modifiedAt: Self.dateValue(rawTime).timeIntervalSince1970,
                    accountID: accountID
                ))
                continue
            }

            guard hasFileIdentity else { skippedNoIdentity += 1; continue }
            let remoteID = !fileID.isEmpty ? fileID : Self.stringValue(row["file_id"] ?? row["pick_code"] ?? row["pickcode"] ?? row["pc"] ?? row["sha"] ?? row["sha1"])
            guard !remoteID.isEmpty else { skippedNoIdentity += 1; continue }
            let pickCode = Self.stringValue(row["pc"] ?? row["pickcode"] ?? row["pick_code"])
            let sizeRaw = max(0, max(Self.intValue(row["s"]), max(Self.intValue(row["size"]), max(Self.intValue(row["fs"]), Self.intValue(row["bytes"])))))
            let rawTime = row["t"] ?? row["user_ptime"] ?? row["ptime"] ?? row["create_time"] ?? row["te"]
            entries.append(Peach115Entry(
                id: "\(accountID)|\(cid)|\(remoteID)",
                entryID: remoteID,
                name: name,
                isDirectory: false,
                pickCode: pickCode,
                parentID: cid,
                fileID: remoteID,
                sha1: Self.stringValue(row["sha"]).isEmpty ? Self.stringValue(row["sha1"]) : Self.stringValue(row["sha"]),
                bytes: UInt64(max(0, sizeRaw)),
                modifiedAt: Self.dateValue(rawTime).timeIntervalSince1970,
                accountID: accountID
            ))
        }

        let explicitTotal = max(Self.intValue(json["count"]), Self.intValue(dataObject?["count"]))
        let received = rawList.count
        let total = explicitTotal > 0 ? max(explicitTotal, offset + received) : offset + received
        let pathValue = dataObject?["path"] ?? dataObject?["folder_path"] ?? json["path"]
        let path: String
        if let text = pathValue as? String { path = text }
        else if let parts = pathValue as? [[String: Any]] {
            let names = parts.compactMap { Self.stringValue($0["name"] ?? $0["n"] ?? $0["file_name"]) }.filter { !$0.isEmpty && $0 != "根目录" && $0 != "/" }
            path = names.isEmpty ? "" : "/" + names.joined(separator: "/")
        } else { path = "" }
        let reachedEnd = received <= 0 || offset + received >= total
        let sampleKeys: String
        if folderCount > 0 && folderCount == entries.count, let first = rawList.first as? [String: Any] {
            sampleKeys = " 样本字段=[\(first.keys.sorted().joined(separator: ","))]"
        } else {
            sampleKeys = ""
        }
        PeachLog("115 列目录 cid=\(cid) offset=\(offset) limit=\(limit) 原始=\(received) 文件夹=\(folderCount) 有效条目=\(entries.count) 跳过[空名=\(skippedEmpty) 自身=\(skippedSelf) 无身份=\(skippedNoIdentity)] 总数=\(total) reachedEnd=\(reachedEnd)\(sampleKeys)")
        return Peach115BrowsePage(
            entries: entries,
            totalCount: total,
            receivedCount: received,
            path: path,
            offset: offset,
            limit: limit,
            reachedEnd: reachedEnd
        )
    }

    private static func dateValue(_ any: Any?) -> Date {
        guard let any else { return Date() }
        if let number = any as? NSNumber {
            let value = number.doubleValue
            if value > 1_000_000_000_000 { return Date(timeIntervalSince1970: value / 1000) }
            if value > 1_000_000_000 { return Date(timeIntervalSince1970: value) }
            return Date()
        }
        guard let text = any as? String, !text.isEmpty else { return Date() }
        if let value = Double(text) {
            if value > 1_000_000_000_000 { return Date(timeIntervalSince1970: value / 1000) }
            if value > 1_000_000_000 { return Date(timeIntervalSince1970: value) }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text) ?? Date()
    }

    // MARK: - 新建 / 重命名 / 移动 / 删除

    public func createDirectory(name: String, parentID: String, accountID: String = "") async throws -> String {
        let cookie = try cookie(for: accountID)
        guard !name.isEmpty, !parentID.isEmpty else { throw PeachError.message("目录名或父目录为空") }
        let (json, _) = try await jsonTask(
            url: URL(string: "https://webapi.115.com/files/add")!,
            method: "POST",
            cookie: cookie,
            fields: [("pid", parentID), ("cname", name), ("filename", name)],
            fallback: "115 新建文件夹失败"
        )
        let data = json["data"] as? [String: Any] ?? [:]
        for key in ["cid", "category_id", "file_id", "fid", "id"] {
            let value = Self.stringValue(json[key]).isEmpty ? Self.stringValue(data[key]) : Self.stringValue(json[key])
            if !value.isEmpty {
                PeachLog("115 新建文件夹成功 name=\(name) cid=\(value)")
                return value
            }
        }
        throw PeachError.message("115 新建文件夹未返回目录 ID")
    }

    public func renameItem(itemID: String, to name: String, accountID: String = "") async throws {
        let cookie = try cookie(for: accountID)
        guard !itemID.isEmpty, !name.isEmpty else { throw PeachError.message("重命名参数为空") }
        _ = try await jsonTask(
            url: URL(string: "https://webapi.115.com/files/edit")!,
            method: "POST",
            cookie: cookie,
            fields: [("fid", itemID), ("file_name", name), ("name", name)],
            fallback: "115 重命名失败"
        )
        PeachLog("115 重命名完成 item=\(itemID) name=\(name)")
    }

    public func moveItems(itemIDs: [String], toDirectoryID: String, accountID: String = "") async throws {
        let cookie = try cookie(for: accountID)
        guard !itemIDs.isEmpty, !toDirectoryID.isEmpty else { throw PeachError.message("移动参数为空") }
        _ = try await jsonTask(
            url: URL(string: "https://webapi.115.com/files/move")!,
            method: "POST",
            cookie: cookie,
            fields: [("fid", itemIDs.joined(separator: ",")), ("pid", toDirectoryID), ("move_proid", "")],
            fallback: "115 移动失败"
        )
        PeachLog("115 移动完成 items=\(itemIDs.count) target=\(toDirectoryID)")
    }

    public func deleteItems(itemIDs: [String], accountID: String = "") async throws {
        let cookie = try cookie(for: accountID)
        let validIDs = itemIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { id in
            !id.isEmpty && id.allSatisfy { $0.isNumber }
        }
        guard !validIDs.isEmpty else { throw PeachError.message("没有可通过纯数字校验的文件 ID，未执行删除") }
        let batches = stride(from: 0, to: validIDs.count, by: 60).map { start -> [String] in
            Array(validIDs[start..<min(start + 60, validIDs.count)])
        }
        for batch in batches {
            let url = URL(string: "https://webapi.115.com/rb/delete")!
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpShouldHandleCookies = false
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            request.setValue(webWriteUA, forHTTPHeaderField: "User-Agent")
            request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            var pairs: [String] = []
            for (index, id) in batch.enumerated() { pairs.append("fid[\(index)]=\(id)") }
            pairs.append("ignore_warn=1")
            request.httpBody = Data(pairs.joined(separator: "&").utf8)
            let (data, response) = try await send(request)
            guard let json = parseJSON(data) else { throw PeachError.message("115 删除响应解析失败") }
            if response.statusCode == 405 || response.statusCode == 429 { throw PeachError.network(405, "115 删除触发风控") }
            let stateOK = Self.boolValue(json["state"]) || Self.boolValue(json["success"]) || Self.intValue(json["errno"] ?? json["errNo"]) == 0
            if !stateOK {
                throw errorFromJSON(json, status: response.statusCode, fallback: "115 返回删除失败")
            }
            PeachLog("115 删除完成 items=\(batch.joined(separator: ",")) count=\(batch.count)")
        }
    }

    private func cookie(for accountID: String) throws -> String {
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        let cookie = Peach115AccountStore.shared.cookie(for: target)
        guard !cookie.isEmpty else { throw PeachError.auth("115 登录状态为空，请先登录 115 网盘") }
        return cookie
    }

    // MARK: - downurl 播放取链

    /// 播放兜底：旧账本/断点记录可能只有 fid 没有 pickcode，按父目录分页找回同名文件的 pc 再取链。
    public func resolvePickCode(fileID: String, directoryID: String, accountID: String = "", fileName: String = "") async throws -> String {
        guard !fileID.isEmpty, !directoryID.isEmpty else { return "" }
        var offset = 0
        let limit = 1000
        for _ in 0..<40 {
            try Task.checkCancellation()
            let page = try await browseDirectory(cid: directoryID, offset: offset, limit: limit, accountID: accountID)
            if let hit = page.entries.first(where: { $0.fileID == fileID || $0.entryID == fileID || (!fileName.isEmpty && $0.name == fileName && !$0.isDirectory) }) {
                if !hit.pickCode.isEmpty { return hit.pickCode }
            }
            let received = max(0, page.receivedCount)
            offset += received
            if received <= 0 || offset >= page.totalCount || page.reachedEnd { break }
        }
        PeachLog("115 pickcode 兜底未命中 fileID=\(fileID.prefix(12)) cid=\(directoryID)")
        return ""
    }

    public func resolvePlaybackSources(pickCode: String, accountID: String = "", fallbackCookie: String = "") async throws -> [Peach115PlaybackSource] {
        var cookie = (try? self.cookie(for: accountID)) ?? ""
        if cookie.isEmpty { cookie = Peach115AccountStore.shared.activeCookie }
        if cookie.isEmpty { cookie = fallbackCookie }
        guard !cookie.isEmpty else { throw PeachError.auth("115 登录状态已失效，请重新登录") }
        guard !pickCode.isEmpty else { throw PeachError.message("该条目缺少 115 pickcode，无法取链播放") }

        let gate = Peach115RateGate.shared
        _ = try await gate.reserveDownurlSlot()
        let signed = try Self.signedPayload(pickCode)
        let encoded = signed.encoded
        let timestamp = String(Int64(Date().timeIntervalSince1970))
        let url = URL(string: "https://proapi.115.com/app/chrome/downurl?t=\(timestamp)")!
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let formValue = encoded.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        request.httpBody = Data("data=\(formValue)".utf8)

        let watchdogID = PeachWatchdog.shared.start(name: "downurl pickcode=\(pickCode.prefix(10))", kind: "115-downurl", timeout: 45)
        do {
            let urlRequest = request
            let (data, response) = try await self.send(urlRequest, timeout: 20)
            if response.statusCode == 405 || response.statusCode == 429 {
                gate.enterDownurlCooldown(retryAfter: retryAfterSeconds(response))
                PeachWatchdog.shared.finish(watchdogID, note: "downurl 405/429", timedOut: true)
                throw PeachError.network(405, "115 取链触发频率限制（405/429），已进入有界退避")
            }
            guard let json = parseJSON(data) else {
                PeachWatchdog.shared.finish(watchdogID, note: "响应无法解析", timedOut: true)
                throw PeachError.message("115 播放响应无法解析")
            }
            let state = json["state"]
            let stateFalse: Bool
            if let number = state as? NSNumber { stateFalse = !number.boolValue }
            else if let text = state as? String { stateFalse = (text == "false" || text == "0") }
            else { stateFalse = false }
            if stateFalse || response.statusCode < 200 || response.statusCode >= 300 {
                gate.enterDownurlCooldown(retryAfter: retryAfterSeconds(response))
                PeachWatchdog.shared.finish(watchdogID, note: "downurl 业务拒绝", timedOut: true)
                throw errorFromJSON(json, status: response.statusCode, fallback: "115 取链失败")
            }
            let responseData = Self.stringValue(json["data"])
            guard !responseData.isEmpty,
                  let decoded = Peach115Signer.decodeM115Payload(responseData, sessionKey: signed.sessionKey),
                  let object = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] else {
                PeachWatchdog.shared.finish(watchdogID, note: "解码失败", timedOut: true)
                throw PeachError.message("115 返回的播放响应无法解码，请重新登录后重试")
            }
            let root = (object[pickCode] as? [String: Any]) ?? object
            var sources: [Peach115PlaybackSource] = []
            var seen = Set<String>()
            Self.collectPlaybackSources(root, urlCandidate: false, width: 0, height: 0, label: "", depth: 0, sources: &sources, seen: &seen)
            // CDN 同时校验登录 Cookie 与 downurl 当次响应 Cookie（auth_cookie）。iOS 27 上
            // HTTPCookie 可能解析不到 Set-Cookie，直接从解码响应提取 auth_cookie 兜底合并。
            let authCookies = Self.collectAuthCookies(root)
            let playbackCookie = Peach115Signer.playbackCookie(baseCookie: cookie, response: response, authCookies: authCookies)
            let headers = ["User-Agent": browserUA, "Referer": "https://115.com/", "Cookie": playbackCookie]
            for index in sources.indices { sources[index].headers = headers }
            guard !sources.isEmpty else {
                PeachWatchdog.shared.finish(watchdogID, note: "无地址", timedOut: true)
                throw PeachError.message("115 未返回可播放地址，请检查账号下载权限或资源是否已失效")
            }
            gate.noteDownurlSuccess()
            PeachWatchdog.shared.finish(watchdogID, note: "成功 \(sources.count) 条")
            PeachLog("115 downurl 播放地址解析成功 pickcode=\(pickCode.prefix(10)) sources=\(sources.count) cookieLen=\(playbackCookie.count) authCookies=\(authCookies.count)")
            return sources
        } catch let error as PeachError {
            if error.isCancellation { PeachWatchdog.shared.cancel(watchdogID, note: "已取消") }
            else {
                if case .network(let status, _) = error, status == 405 || status == 429 {
                    // 已在上面或由网络异常进入退避
                    if gate.downurlCooldownRemaining <= 0 { gate.enterDownurlCooldown(retryAfter: 0) }
                }
                PeachWatchdog.shared.finish(watchdogID, note: error.localizedDescription, timedOut: true)
            }
            throw error
        } catch {
            PeachWatchdog.shared.finish(watchdogID, note: "\(error)", timedOut: true)
            throw error
        }
    }

    /// 批量取链（对齐 5.1 MOM115PlaybackResolver resolvePlaybackSourcesForPickCodes:fileIDs:）：
    /// 一次 downurl 覆盖 N 个 pickcode，响应以 fileID 为 key（pickcode 兜底），把 N 次限速请求压成 1 次。
    public func resolvePlaybackSources(pickCodes: [String], fileIDs: [String], accountID: String = "", fallbackCookie: String = "") async throws -> [String: [Peach115PlaybackSource]] {
        guard !pickCodes.isEmpty, pickCodes.count == fileIDs.count else {
            throw PeachError.message("115 批量取链参数不完整")
        }
        var cookie = (try? self.cookie(for: accountID)) ?? ""
        if cookie.isEmpty { cookie = Peach115AccountStore.shared.activeCookie }
        if cookie.isEmpty { cookie = fallbackCookie }
        guard !cookie.isEmpty else { throw PeachError.auth("115 登录状态已失效，请重新登录") }

        let gate = Peach115RateGate.shared
        _ = try await gate.reserveDownurlSlot()
        let signed = try Self.signedPayload(pickCodes: pickCodes)
        let encoded = signed.encoded
        let timestamp = String(Int64(Date().timeIntervalSince1970))
        let url = URL(string: "https://proapi.115.com/app/chrome/downurl?t=\(timestamp)")!
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let formValue = encoded.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        request.httpBody = Data("data=\(formValue)".utf8)

        let watchdogID = PeachWatchdog.shared.start(name: "batch-downurl count=\(pickCodes.count)", kind: "115-downurl", timeout: 30)
        do {
            let (data, response) = try await self.send(request, timeout: 20)
            if response.statusCode == 405 || response.statusCode == 429 {
                gate.enterDownurlCooldown(retryAfter: retryAfterSeconds(response))
                PeachWatchdog.shared.finish(watchdogID, note: "batch downurl 405/429", timedOut: true)
                throw PeachError.network(405, "115 取链触发频率限制（405/429），已进入有界退避")
            }
            guard let json = parseJSON(data) else {
                PeachWatchdog.shared.finish(watchdogID, note: "响应无法解析", timedOut: true)
                throw PeachError.message("115 批量取链响应无法解析")
            }
            let state = json["state"]
            let stateFalse: Bool
            if let number = state as? NSNumber { stateFalse = !number.boolValue }
            else if let text = state as? String { stateFalse = (text == "false" || text == "0") }
            else { stateFalse = false }
            if stateFalse || response.statusCode < 200 || response.statusCode >= 300 {
                gate.enterDownurlCooldown(retryAfter: retryAfterSeconds(response))
                PeachWatchdog.shared.finish(watchdogID, note: "batch downurl 业务拒绝", timedOut: true)
                throw errorFromJSON(json, status: response.statusCode, fallback: "115 批量取链失败")
            }
            let responseData = Self.stringValue(json["data"])
            guard !responseData.isEmpty,
                  let decoded = Peach115Signer.decodeM115Payload(responseData, sessionKey: signed.sessionKey),
                  let map = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] else {
                PeachWatchdog.shared.finish(watchdogID, note: "解码失败", timedOut: true)
                throw PeachError.message("115 返回的批量取链响应无法解码，请重新登录后重试")
            }
            var result: [String: [Peach115PlaybackSource]] = [:]
            var lastCookieLength = 0
            var totalAuthCookies = 0
            for index in pickCodes.indices {
                let pickCode = pickCodes[index]
                let fileID = fileIDs[index]
                let entry: Any? = fileID.isEmpty ? map[pickCode] : (map[fileID] ?? map[pickCode])
                guard let entry, !(entry is NSNull) else { continue }
                var sources: [Peach115PlaybackSource] = []
                var seen = Set<String>()
                Self.collectPlaybackSources(entry, urlCandidate: false, width: 0, height: 0, label: "", depth: 0, sources: &sources, seen: &seen)
                guard !sources.isEmpty else { continue }
                let authCookies = Self.collectAuthCookies(entry)
                let playbackCookie = Peach115Signer.playbackCookie(baseCookie: cookie, response: response, authCookies: authCookies)
                let headers = ["User-Agent": browserUA, "Referer": "https://115.com/", "Cookie": playbackCookie]
                for i in sources.indices { sources[i].headers = headers }
                lastCookieLength = playbackCookie.count
                totalAuthCookies += authCookies.count
                result[fileID.isEmpty ? pickCode : fileID] = sources
            }
            guard !result.isEmpty else {
                PeachWatchdog.shared.finish(watchdogID, note: "无地址", timedOut: true)
                throw PeachError.message("115 未返回可下载地址，请检查账号下载权限或资源是否已失效")
            }
            gate.noteDownurlSuccess()
            PeachWatchdog.shared.finish(watchdogID, note: "成功 \(result.count)/\(pickCodes.count)")
            PeachLog("115 批量 downurl 解析成功 requested=\(pickCodes.count) resolved=\(result.count) cookieLen=\(lastCookieLength) authCookies=\(totalAuthCookies)")
            return result
        } catch let error as PeachError {
            if error.isCancellation { PeachWatchdog.shared.cancel(watchdogID, note: "已取消") }
            else { PeachWatchdog.shared.finish(watchdogID, note: error.localizedDescription, timedOut: true) }
            throw error
        } catch {
            PeachWatchdog.shared.finish(watchdogID, note: "\(error)", timedOut: true)
            throw error
        }
    }

    public static func signedPayload(pickCodes: [String]) throws -> SignedM115Request {
        let joined = pickCodes.joined(separator: ",")
        let payload = try JSONSerialization.data(withJSONObject: ["pickcode": joined], options: [.sortedKeys])
        guard let result = Peach115Signer.encodeM115Payload(payload) else {
            throw PeachError.message("115 播放请求编码失败")
        }
        return SignedM115Request(encoded: result.encoded, sessionKey: result.sessionKey)
    }

    public struct SignedM115Request {
        public let encoded: String
        public let sessionKey: Data
    }

    public static func signedPayload(_ pickCode: String) throws -> SignedM115Request {
        let payload = try JSONSerialization.data(withJSONObject: ["pickcode": pickCode], options: [.sortedKeys])
        guard let result = Peach115Signer.encodeM115Payload(payload) else {
            throw PeachError.message("115 播放请求编码失败")
        }
        return SignedM115Request(encoded: result.encoded, sessionKey: result.sessionKey)
    }

    private static func collectPlaybackSources(_ object: Any, urlCandidate: Bool, width: Int, height: Int, label: String, depth: Int, sources: inout [Peach115PlaybackSource], seen: inout Set<String>) {
        if depth > 8 || sources.count >= 12 { return }
        if let text = object as? String {
            guard urlCandidate else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("https://"), let components = URLComponents(string: trimmed), components.host?.isEmpty == false, !seen.contains(trimmed) else { return }
            seen.insert(trimmed)
            sources.append(Peach115PlaybackSource(urlString: trimmed, width: width, height: height, qualityLabel: label, headers: [:]))
            return
        }
        if let array = object as? [Any] {
            for value in array { collectPlaybackSources(value, urlCandidate: urlCandidate, width: width, height: height, label: label, depth: depth + 1, sources: &sources, seen: &seen) }
            return
        }
        guard let json = object as? [String: Any] else { return }
        let widthKeys = ["width", "video_width", "videoWidth", "w"]
        let heightKeys = ["height", "video_height", "videoHeight", "h"]
        let foundWidth = widthKeys.compactMap { intValue(json[$0]) }.first { $0 > 0 } ?? width
        let foundHeight = heightKeys.compactMap { intValue(json[$0]) }.first { $0 > 0 } ?? height
        let qualityKeys = ["definition", "quality", "resolution"]
        let foundLabel = qualityKeys.compactMap { stringValue(json[$0]) }.first { !$0.isEmpty && $0.count <= 32 } ?? label
        let urlKeys: Set<String> = ["url", "download_url", "downloadUrl", "file_url", "fileUrl", "video_url", "videoUrl", "play_url", "playUrl", "download", "urls"]
        for (key, value) in json {
            collectPlaybackSources(value, urlCandidate: urlCandidate || urlKeys.contains(key), width: foundWidth, height: foundHeight, label: foundLabel, depth: depth + 1, sources: &sources, seen: &seen)
        }
    }

    /// 从 downurl 解码响应递归收集 `auth_cookie`（name/value）。CDN 403 `no cookie value`
    /// 常见原因就是只发了登录 Cookie、漏了这次响应下发的鉴权 Cookie。
    private static func collectAuthCookies(_ object: Any, depth: Int = 0) -> [String: String] {
        guard depth <= 8 else { return [:] }
        var result: [String: String] = [:]
        if let array = object as? [Any] {
            for value in array {
                for (k, v) in collectAuthCookies(value, depth: depth + 1) { result[k] = v }
            }
            return result
        }
        guard let json = object as? [String: Any] else { return [:] }
        if let cookie = json["auth_cookie"] as? [String: Any] {
            let name = stringValue(cookie["name"])
            let value = stringValue(cookie["value"])
            if !name.isEmpty, !value.isEmpty { result[name] = value }
        }
        for (key, value) in json where key != "auth_cookie" {
            for (k, v) in collectAuthCookies(value, depth: depth + 1) { result[k] = v }
        }
        return result
    }

    // MARK: - OSS 上传

    public func prepareUpload(fileName: String, fileSize: UInt64, directoryID: String, accountID: String = "") async throws -> Peach115UploadTicket {
        let cookie = try cookie(for: accountID)
        guard !fileName.isEmpty, !directoryID.isEmpty else { throw PeachError.message("上传参数为空") }
        let fields: [(String, String)] = [
            ("filename", fileName),
            ("filesize", String(fileSize)),
            ("target", "U_1_\(directoryID)"),
        ]
        let requestURL = URL(string: "https://uplb.115.com/3.0/sampleinitupload.php")!
        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.httpBody = formBody(fields)
        let (data, response) = try await send(request)
        if response.statusCode == 405 || response.statusCode == 429 {
            throw PeachError.network(response.statusCode, "115 上传初始化触发频率限制（405/429），已暂停上传")
        }
        guard response.statusCode == 200, let json = parseJSON(data) else {
            throw PeachError.message("115 上传初始化失败 HTTP \(response.statusCode)")
        }
        let initErrno = (json["errno"] as? NSNumber)?.intValue ?? (json["errNo"] as? NSNumber)?.intValue ?? (json["code"] as? NSNumber)?.intValue ?? 0
        if initErrno == 405 || initErrno == 429 {
            throw PeachError.network(405, "115 上传初始化触发频率限制（405/429），已暂停上传")
        }
        if initErrno == 990001 {
            throw PeachError.auth("115 Cookie 已失效，请重新登录")
        }
        let dataObject = json["data"] as? [String: Any] ?? [:]
        func value(_ keys: [String]) -> String {
            for container in [json, dataObject] {
                for key in keys {
                    let found = Self.stringValue(container[key])
                    if !found.isEmpty { return found }
                }
            }
            return ""
        }
        let host = value(["host"])
        let objectKey = value(["object"])
        let callback = value(["callback"])
        let accessID = value(["accessid", "OSSAccessKeyId"])
        let policy = value(["policy"])
        let signature = value(["signature"])
        guard let hostURL = URL(string: host), let scheme = hostURL.scheme?.lowercased(), scheme == "https" else {
            throw PeachError.message("115 上传初始化未返回可信的 HTTPS 主机，拒绝直传")
        }
        let hostName = hostURL.host?.lowercased() ?? ""
        let trusted = hostName.hasSuffix(".aliyuncs.com") || hostName.hasSuffix(".aliyuncdn.com") || hostName.hasSuffix(".115.com") || hostName.hasSuffix(".115cdn.com")
        guard trusted, !objectKey.isEmpty, !accessID.isEmpty, !policy.isEmpty, !signature.isEmpty else {
            throw PeachError.message("115 上传初始化未返回可信的完整凭证，拒绝直传")
        }
        var ticket = Peach115UploadTicket(host: host, objectKey: objectKey, callback: callback, accessID: accessID, policy: policy, signature: signature, fileName: fileName, createdAt: ProcessInfo.processInfo.systemUptime)
        let reusableInfo = Self.evaluateReusablePolicy(policy)
        ticket.reusable = reusableInfo.reusable
        ticket.keyPrefix = reusableInfo.prefix
        PeachLog("115 上传凭证获取 name=\(fileName) reusable=\(ticket.reusable) prefix=\(ticket.keyPrefix)")
        return ticket
    }

    private static func evaluateReusablePolicy(_ raw: String) -> (reusable: Bool, prefix: String) {
        let normalized = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let decoded = Data(base64Encoded: normalized, options: .ignoreUnknownCharacters),
              let root = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any],
              let conditions = root["conditions"] as? [Any] else { return (false, "") }
        var prefix = ""
        for cond in conditions {
            guard let pair = cond as? [Any], pair.count >= 3 else { continue }
            let op = (pair[0] as? String) ?? ""
            let field = (pair[1] as? String) ?? ""
            guard field == "$key" else { continue }
            if op.lowercased() == "eq" { return (false, "") }
            if op.lowercased() == "starts-with" {
                let value = (pair[2] as? String) ?? ""
                if !value.isEmpty { prefix = value }
            }
        }
        return prefix.isEmpty ? (false, "") : (true, prefix)
    }

    public func commitUpload(ticket: Peach115UploadTicket, fileData: Data, fileName: String, reuse: Bool) async throws {
        guard let hostURL = URL(string: ticket.host) else { throw Peach115UploadFailure.failed("115 上传主机无效") }
        let key = (reuse && ticket.reusable && !ticket.keyPrefix.isEmpty) ? ticket.keyPrefix + fileName : ticket.objectKey
        let boundary = "----MOMPeach\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        let fields: [(String, String)] = [
            ("name", fileName),
            ("key", key),
            ("policy", ticket.policy),
            ("OSSAccessKeyId", ticket.accessID),
            ("success_action_status", "200"),
            ("callback", ticket.callback),
            ("signature", ticket.signature),
        ]
        let safeName = fileName.replacingOccurrences(of: "\"", with: "_")
        for (name, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append(value)
            append("\r\n")
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n")
        append("Content-Type: application/octet-stream\r\n\r\n")
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n")
        var request = URLRequest(url: hostURL)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.httpBody = body
        let (data, response) = try await send(request, timeout: 45)
        if response.statusCode >= 200 && response.statusCode < 300 { return }
        let text = String(data: data, encoding: .utf8) ?? ""
        if response.statusCode >= 400 && response.statusCode < 500 && response.statusCode != 408 && response.statusCode != 429 {
            throw Peach115UploadFailure.refreshTicket("OSS HTTP \(response.statusCode) \(text.prefix(120))")
        }
        throw Peach115UploadFailure.failed("OSS 上传失败 HTTP \(response.statusCode) \(text.prefix(120))")
    }

    // MARK: - 下载远端文件（NFO / 封面 / 剧照）

    public func downloadData(urlString: String, headers: [String: String], timeout: TimeInterval = 15, maxBytes: Int = 8 * 1024 * 1024) async throws -> Data {
        guard let url = URL(string: urlString) else { throw PeachError.message("下载地址无效") }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await send(request, timeout: max(5, timeout + 5))
        guard response.statusCode >= 200 && response.statusCode < 300 else {
            throw PeachError.network(response.statusCode, "下载失败")
        }
        guard data.count <= maxBytes else { throw PeachError.message("文件超过大小限制") }
        return data
    }
}

public struct Peach115DownloadedSource {
    public let data: Data
    public let contentType: String
}