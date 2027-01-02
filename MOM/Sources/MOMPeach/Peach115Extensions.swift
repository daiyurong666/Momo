import Foundation

// MARK: - 115 客户端身份（对齐 5.1 Cloud115Store.clients）
public struct Peach115ClientIdentity: Identifiable, Equatable, Sendable {
    public let app: String
    public let name: String
    public var id: String { app }

    public static let all: [Peach115ClientIdentity] = [
        Peach115ClientIdentity(app: "web", name: "网页版"),
        Peach115ClientIdentity(app: "android", name: "115 生活 (Android端)"),
        Peach115ClientIdentity(app: "115android", name: "115 (Android端)"),
        Peach115ClientIdentity(app: "ios", name: "115 生活 (iOS端)"),
        Peach115ClientIdentity(app: "115ipad", name: "115 (iPad端)"),
        Peach115ClientIdentity(app: "tv", name: "115 网盘 (Android电视端)"),
        Peach115ClientIdentity(app: "alipaymini", name: "115 生活 (支付宝小程序)"),
        Peach115ClientIdentity(app: "wechatmini", name: "115 生活 (微信小程序)"),
        Peach115ClientIdentity(app: "qandroid", name: "115 管理 (Android端)"),
        Peach115ClientIdentity(app: "115ios", name: "115 (iOS端)"),
    ]

    public static func name(for app: String) -> String {
        all.first(where: { $0.app == app })?.name ?? (app.isEmpty ? "115 已登录账号" : app)
    }
}

// MARK: - 115 云下载任务（对齐 5.1 Cloud115OfflineTask 字段）
public struct Peach115OfflineTask: Identifiable, Equatable, Sendable {
    public let id: String
    public let infoHash: String
    public let name: String
    public let bytes: Int64
    public let status: Int
    public let hasStatus: Bool
    public let percent: Double
    public let hasPercent: Bool
    public let failureReason: String
    /// 115 云下载生成的文件或目录 ID（回执/任务列表中的 file_id）。
    public let fileIdentifier: String
    /// 115 云下载任务返回的 pick_code；单文件任务可直接精确命中文件，文件夹任务需结合 fileIdentifier 判定。
    public let pickCode: String
    /// 115 云下载落点目录 ID（wp_path_id / dir_id）。
    public let directoryIdentifier: String
    /// 提交时使用的磁力链接。
    public let sourceURL: String
}

/// 115 提交回执明确返回“任务已存在”（errcode 10008 / 重复链接文案）时抛出。
/// 调用方应转入已有任务接管：先全量任务列表按 InfoHash/MD4 查找，再按任务名定位保存目录里的已下载文件。
public struct Peach115OfflineTaskExistsError: Error, LocalizedError, Sendable {
    public let message: String
    public let infoHash: String
    public let displayName: String
    public let sourceURL: String

    public init(message: String, infoHash: String, displayName: String, sourceURL: String) {
        self.message = message
        self.infoHash = infoHash
        self.displayName = displayName
        self.sourceURL = sourceURL
    }

    public var errorDescription: String? { message }
}

public struct Peach115OfflinePage: Equatable, Sendable {
    public let tasks: [Peach115OfflineTask]
    public let page: Int
    public let pageCount: Int
    public let totalCount: Int
}

extension Peach115Client {
    /// 读取 115 云下载任务：先走 `lixian.115.com`，405/签名类失败回退 `/web/lixian` sign/time 链。
    public func fetchOfflineTasks(page: Int = 1, pageSize: Int = 0, accountID: String = "") async throws -> Peach115OfflinePage {
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        let cookie = Peach115AccountStore.shared.cookie(for: target)
        guard !cookie.isEmpty else { throw PeachError.auth("请先登录 115，再读取云下载任务") }
        let pageNumber = max(1, page)
        let size = min(1000, max(0, pageSize))

        if let legacy = try? await fetchOfflineTasksLegacy(page: pageNumber, pageSize: size, cookie: cookie) {
            return legacy
        }
        return try await fetchOfflineTasksWithToken(page: pageNumber, pageSize: size, cookie: cookie)
    }

    private func fetchOfflineTasksLegacy(page: Int, pageSize: Int, cookie: String) async throws -> Peach115OfflinePage {
        var components = URLComponents(string: "https://lixian.115.com/lixian/?ct=lixian&ac=task_lists")!
        var items = [URLQueryItem(name: "page", value: String(page))]
        if pageSize > 0 { items.append(URLQueryItem(name: "page_size", value: String(pageSize))) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://115.com/?tab=offline", forHTTPHeaderField: "Referer")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await rawSend(request)
        guard response.statusCode == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PeachError.network(response.statusCode, "115 云下载任务读取失败")
        }
        if let state = json["state"] as? NSNumber, !state.boolValue {
            let message = (json["error"] as? String) ?? (json["message"] as? String) ?? "115 云下载任务读取失败"
            throw PeachError.message(message)
        }
        return Self.parseOfflinePage(json, requestedPage: page)
    }

    private func fetchOfflineTasksWithToken(page: Int, pageSize: Int, cookie: String) async throws -> Peach115OfflinePage {
        var space = URLComponents(string: "https://115.com/")!
        space.queryItems = [
            URLQueryItem(name: "ct", value: "offline"),
            URLQueryItem(name: "ac", value: "space"),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970))),
        ]
        let (spaceData, spaceResponse) = try await rawSend(makeWebGet(url: space.url!, cookie: cookie))
        guard spaceResponse.statusCode == 200,
              let spaceJSON = try? JSONSerialization.jsonObject(with: spaceData) as? [String: Any] else {
            throw PeachError.network(spaceResponse.statusCode, "115 离线任务空间读取失败")
        }
        let payload = spaceJSON["data"] as? [String: Any] ?? spaceJSON
        let sign = Self.text(payload["sign"] ?? spaceJSON["sign"])
        let time = Self.text(payload["time"] ?? spaceJSON["time"])
        let uid = Self.cookieValue(cookie, name: "UID")
        guard !sign.isEmpty, !time.isEmpty, !uid.isEmpty else {
            throw PeachError.message("115 未返回完整的离线任务签名")
        }
        var listRequest = makeWebGet(url: URL(string: "https://115.com/web/lixian/?ct=lixian&ac=task_lists")!, cookie: cookie)
        listRequest.httpMethod = "POST"
        listRequest.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        listRequest.setValue("https://115.com/?tab=offline", forHTTPHeaderField: "Referer")
        var bodyFields = "page=\(page)&uid=\(uid)&sign=\(sign)&time=\(time)"
        if pageSize > 0 { bodyFields += "&page_size=\(pageSize)" }
        listRequest.httpBody = Data(bodyFields.utf8)
        let (listData, listResponse) = try await rawSend(listRequest)
        guard listResponse.statusCode == 200,
              let listJSON = try? JSONSerialization.jsonObject(with: listData) as? [String: Any] else {
            throw PeachError.network(listResponse.statusCode, "115 云下载任务读取失败")
        }
        if let state = listJSON["state"] as? NSNumber, !state.boolValue {
            let message = (listJSON["error"] as? String) ?? (listJSON["message"] as? String) ?? "115 云下载任务读取失败"
            throw PeachError.message(message)
        }
        return Self.parseOfflinePage(listJSON, requestedPage: page)
    }

    private func makeWebGet(url: URL, cookie: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://115.com/?tab=offline", forHTTPHeaderField: "Referer")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        return request
    }

    private func rawSend(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw PeachError.message("115 响应格式异常") }
            return (data, http)
        } catch let error as PeachError {
            throw error
        } catch {
            throw PeachError.message("115 网络请求失败：\(error.localizedDescription)")
        }
    }

    private static func parseOfflinePage(_ json: [String: Any], requestedPage: Int) -> Peach115OfflinePage {
        let payload = json["data"] as? [String: Any] ?? json
        let rows = (payload["tasks"] as? [[String: Any]]) ?? (payload["list"] as? [[String: Any]]) ?? []
        let tasks: [Peach115OfflineTask] = rows.enumerated().map { index, row in
            let hash = text(row["info_hash"] ?? row["infohash"] ?? row["hash"]).lowercased()
            let name = text(row["name"] ?? row["file_name"] ?? row["n"])
            let size = int64(row["size"])
            let statusNumber = row["status"] as? NSNumber
            let percentNumber = (row["percentDone"] ?? row["percent"] ?? row["progress"]) as? NSNumber
            let percent = min(100, max(0, percentNumber?.doubleValue ?? 0))
            let reason = text(row["fail_reason"] ?? row["error_msg"] ?? row["message"] ?? row["msg"])
            let fileIdentifier = text(row["file_id"] ?? row["fileId"])
            let pickCode = text(row["pick_code"] ?? row["pickcode"] ?? row["pc"])
            let directoryIdentifier = text(row["wp_path_id"] ?? row["dir_id"])
            let sourceURL = text(row["url"] ?? row["source_url"])
            let identifier = text(fileIdentifier.isEmpty ? (row["info_hash"] ?? row["name"]) : fileIdentifier)
            return Peach115OfflineTask(
                id: identifier.isEmpty ? "\(index)-\(hash)" : identifier,
                infoHash: hash,
                name: name.isEmpty ? "未命名任务" : name,
                bytes: size,
                status: statusNumber?.intValue ?? 0,
                hasStatus: statusNumber != nil,
                percent: percent,
                hasPercent: percentNumber != nil,
                failureReason: reason,
                fileIdentifier: fileIdentifier,
                pickCode: pickCode,
                directoryIdentifier: directoryIdentifier,
                sourceURL: sourceURL
            )
        }
        let page = int(payload["page_index"] ?? payload["page"]) ?? requestedPage
        let pageCount = max(1, int(payload["page_count"] ?? payload["pageCount"]) ?? 1)
        let total = int(payload["task_count"] ?? payload["count"] ?? payload["total"]) ?? tasks.count
        return Peach115OfflinePage(tasks: tasks, page: page, pageCount: pageCount, totalCount: total)
    }

    private static func text(_ any: Any?) -> String {
        guard let any else { return "" }
        if let value = any as? String { return value }
        if let value = any as? NSNumber { return value.stringValue }
        return ""
    }

    private static func int(_ any: Any?) -> Int? {
        guard let any else { return nil }
        if let value = any as? NSNumber { return value.intValue }
        if let value = any as? String { return Int(value) }
        return nil
    }

    private static func int64(_ any: Any?) -> Int64 {
        guard let any else { return 0 }
        if let value = any as? NSNumber { return value.int64Value }
        if let value = any as? String { return Int64(value) ?? 0 }
        return 0
    }

    private static func cookieValue(_ cookie: String, name: String) -> String {
        for part in cookie.split(separator: ";") {
            let pieces = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if pieces.count == 2, pieces[0].caseInsensitiveCompare(name) == .orderedSame { return pieces[1] }
        }
        return ""
    }

    // MARK: - 云下载磁力 / eD2k 提交（对齐 5.1 Cloud115Service submitOfflineMagnet / submitOfflineED2K / OfflineSubmit）

    /// 将磁力或 ed2k 提交到 115 云下载：主链走 clouddownload.115.com/web/，端点不可用时回退 lixianssp m115 旧链。
    public func submitOfflineMagnet(
        magnet: String,
        infoHash: String,
        displayName: String,
        directoryID: String = "",
        accountID: String = ""
    ) async throws -> Peach115OfflineTask {
        let target = Peach115AccountStore.shared.validateAccountID(accountID)
        let cookie = Peach115AccountStore.shared.cookie(for: target)
        guard !cookie.isEmpty else { throw PeachError.auth("请先登录 115 网盘，再提交云下载") }
        let hash = infoHash.lowercased()
        guard !hash.isEmpty else { throw PeachError.message("链接缺少有效的哈希标识") }
        let dir = directoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dir.isEmpty, dir.rangeOfCharacter(from: CharacterSet.decimalDigits.inverted) != nil {
            throw PeachError.message("云下载保存目录标识无效，请在设置中重新选择")
        }
        var name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count > 300 { name = String(name.prefix(300)) }

        var fields: [(String, String)] = [("ac", "add_task_urls"), ("url[0]", magnet)]
        if !dir.isEmpty { fields.append(("wp_path_id", dir)) }
        var request = URLRequest(url: URL(string: "https://clouddownload.115.com/web/")!)
        request.httpMethod = "POST"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://115.com/?tab=offline", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formBodyData(fields)

        var sawBusinessJSON = false
        do {
            let (data, response) = try await rawSend(request)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                sawBusinessJSON = true
                if let state = Self.boolValue(json["state"]), !state {
                    let message = Self.responseErrorText(json, fallback: "115 拒绝了云下载任务")
                    if let duplicate = Self.duplicateOfflineMessage(json, expectedHash: hash) {
                        throw Peach115OfflineTaskExistsError(message: duplicate, infoHash: hash, displayName: name, sourceURL: magnet)
                    }
                    throw PeachError.message(message)
                }
                guard (200..<300).contains(response.statusCode) else {
                    throw PeachError.network(response.statusCode, "115 云下载提交失败")
                }
                return try Self.finishOfflineSubmission(
                    json,
                    normalized: magnet,
                    infoHash: hash,
                    displayName: name,
                    directoryID: dir
                )
            }
            guard [404, 405, 410, 500, 502, 503, 504].contains(response.statusCode) else {
                throw PeachError.network(response.statusCode, "115 云下载提交失败")
            }
        } catch let error as PeachError {
            if error.isCancellation { throw error }
            if sawBusinessJSON { throw error }
            guard case .message(let message) = error, message.contains("网络请求失败") else { throw error }
            PeachLog("115 Web 云下载协议不可用，受控回退旧提交链：\(message)")
        } catch {
            if sawBusinessJSON { throw error }
            PeachLog("115 Web 云下载协议异常，回退旧提交链：\(error.localizedDescription)")
        }
        return try await submitOfflineMagnetLegacy(
            magnet: magnet,
            infoHash: hash,
            displayName: name,
            directoryID: dir,
            cookie: cookie
        )
    }

    private func submitOfflineMagnetLegacy(
        magnet: String,
        infoHash: String,
        displayName: String,
        directoryID: String,
        cookie: String
    ) async throws -> Peach115OfflineTask {
        let uid = Self.cookieValue(cookie, name: "UID")
        guard !uid.isEmpty else {
            throw PeachError.auth("115 Cookie 缺少 UID，请重新登录后再提交云下载")
        }
        var payload: [String: String] = [
            "app_ver": "36.0.1",
            "uid": uid,
            "ac": "add_task_urls",
            "url[0]": magnet,
        ]
        if !directoryID.isEmpty { payload["wp_path_id"] = directoryID }
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let encoded = Peach115Signer.encodeM115Payload(payloadData) else {
            throw PeachError.message("115 云下载请求编码失败，未提交")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let formValue = encoded.encoded.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var request = URLRequest(url: URL(string: "https://lixian.115.com/lixianssp/?ac=add_task_urls")!)
        request.httpMethod = "POST"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("Mozilla/5.0 115Browser/36.0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://115.com/?tab=offline", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.httpBody = Data("data=\(formValue)".utf8)
        let (data, response) = try await rawSend(request)
        guard let outer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PeachError.network(response.statusCode, "115 云下载响应无法解析")
        }
        if let state = Self.boolValue(outer["state"]), !state {
            let message = Self.responseErrorText(outer, fallback: "115 拒绝了云下载任务")
            if let duplicate = Self.duplicateOfflineMessage(outer, expectedHash: infoHash) {
                throw Peach115OfflineTaskExistsError(message: duplicate, infoHash: infoHash, displayName: displayName, sourceURL: magnet)
            }
            throw PeachError.message(message)
        }
        var finalJSON = outer
        if let dataText = outer["data"] as? String, !dataText.isEmpty {
            if let decoded = Peach115Signer.decodeM115Payload(dataText, sessionKey: encoded.sessionKey),
               let object = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] {
                finalJSON = object
            } else {
                throw PeachError.message("115 云下载响应无法解码，请在任务中心核实后再决定是否重试")
            }
        } else if let dataDict = outer["data"] as? [String: Any] {
            finalJSON = dataDict
        }
        if let state = Self.boolValue(finalJSON["state"]), !state {
            let message = Self.responseErrorText(finalJSON, fallback: "115 拒绝了云下载任务")
            if let duplicate = Self.duplicateOfflineMessage(finalJSON, expectedHash: infoHash) {
                throw Peach115OfflineTaskExistsError(message: duplicate, infoHash: infoHash, displayName: displayName, sourceURL: magnet)
            }
            throw PeachError.message(message)
        }
        return try Self.finishOfflineSubmission(
            finalJSON,
            normalized: magnet,
            infoHash: infoHash,
            displayName: displayName,
            directoryID: directoryID
        )
    }

    private static func finishOfflineSubmission(
        _ json: [String: Any],
        normalized: String,
        infoHash: String,
        displayName: String,
        directoryID: String
    ) throws -> Peach115OfflineTask {
        var receipt: [String: Any]?
        if let rows = json["result"] as? [[String: Any]] {
            receipt = rows.first
        } else if let row = json["result"] as? [String: Any] {
            receipt = row
        }
        guard let receipt else {
            throw PeachError.message("115 未返回这条链接的提交回执，请在任务中心核实")
        }
        let code = int(receipt["errcode"] ?? receipt["errno"]) ?? 0
        let hasExplicitState = receipt["state"] != nil && !(receipt["state"] is NSNull)
        let explicitAccepted = boolValue(receipt["state"]) ?? false
        let rawHash = text(receipt["info_hash"] ?? receipt["infohash"] ?? receipt["hash"])
        let receiptHash = Peach115CloudMagnet.normalizedInfoHash(rawHash) ?? rawHash.lowercased()
        let receiptURL = text(receipt["url"] ?? receipt["source_url"])
        let matched = (!receiptHash.isEmpty && receiptHash == infoHash.lowercased()) || receiptURL == normalized
        let adopted = (code == 10008 || duplicateOfflineMessage(json, expectedHash: infoHash) != nil) && matched
        let accepted = code == 0 && matched && (!hasExplicitState || explicitAccepted)
        if adopted {
            let reason = responseErrorText(receipt, fallback: "")
            let message = reason.isEmpty ? (duplicateOfflineMessage(json, expectedHash: infoHash) ?? "任务已存在，请勿输入重复的链接地址") : reason
            throw Peach115OfflineTaskExistsError(
                message: message,
                infoHash: infoHash,
                displayName: displayName,
                sourceURL: normalized
            )
        }
        guard accepted else {
            let reason = responseErrorText(receipt, fallback: "")
            if !reason.isEmpty { throw PeachError.message(reason) }
            let fallback = matched
                ? "115 未接受该链接，请检查链接、配额或账号权限"
                : "115 提交回执与当前链接的 InfoHash/MD4/URL 不匹配，未记为成功"
            throw PeachError.message(fallback)
        }
        let resolvedHash: String = {
            let receiptHashNormalized = Peach115CloudMagnet.normalizedInfoHash(rawHash)
            if let receiptHashNormalized, !receiptHashNormalized.isEmpty { return receiptHashNormalized }
            return infoHash.lowercased()
        }()
        let receiptName = text(receipt["name"] ?? receipt["file_name"] ?? receipt["n"])
        let fileIdentifier = text(receipt["file_id"] ?? receipt["fileId"])
        let pickCode = text(receipt["pick_code"] ?? receipt["pickcode"] ?? receipt["pc"])
        let receiptDir = text(receipt["wp_path_id"] ?? receipt["dir_id"])
        let statusNumber = receipt["status"] as? NSNumber
        let percentNumber = (receipt["percentDone"] ?? receipt["percent"] ?? receipt["progress"]) as? NSNumber
        let identifier = fileIdentifier.isEmpty ? resolvedHash : fileIdentifier
        PeachLog("115 云下载提交回执 accepted=\(accepted) adopted=\(adopted) code=\(code)")
        return Peach115OfflineTask(
            id: identifier,
            infoHash: resolvedHash,
            name: receiptName.isEmpty ? (displayName.isEmpty ? resolvedHash : displayName) : receiptName,
            bytes: int64(receipt["size"]),
            status: statusNumber?.intValue ?? 0,
            hasStatus: statusNumber != nil,
            percent: min(100, max(0, percentNumber?.doubleValue ?? 0)),
            hasPercent: percentNumber != nil,
            failureReason: text(receipt["fail_reason"] ?? receipt["error_msg"] ?? receipt["message"] ?? receipt["msg"]),
            fileIdentifier: fileIdentifier,
            pickCode: pickCode,
            directoryIdentifier: receiptDir.isEmpty ? directoryID : receiptDir,
            sourceURL: normalized
        )
    }

    private static func formBodyData(_ fields: [(String, String)]) -> Data {
        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    private static func boolValue(_ any: Any?) -> Bool? {
        if let number = any as? NSNumber { return number.boolValue }
        if let value = any as? String {
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "ok", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }

    /// 115 重复提交响应识别：顶层 state=false + error_msg=任务已存在，或回执 errcode=10008。
    /// 有些旧链/代理会把重复响应包在 state=true 的 result[0] 里，因此同时检查顶层与 result 回执。
    private static func duplicateOfflineMessage(_ json: [String: Any], expectedHash: String) -> String? {
        let message = responseErrorText(json, fallback: "")
        let lower = message.lowercased()
        let textMatched = lower.contains("任务已存在")
            || lower.contains("重复的链接")
            || lower.contains("请勿输入重复")
            || lower.contains("duplicate")
        let resultRows = json["result"] as? [[String: Any]]
        let resultRow = resultRows?.first ?? (json["result"] as? [String: Any])
        let resultCode = int(resultRow?["errcode"] ?? resultRow?["errno"])
        let topCode = int(json["errcode"] ?? json["errno"])
        let rawResultHash = text(resultRow?["info_hash"] ?? resultRow?["infohash"] ?? resultRow?["hash"])
        let resultHash = Peach115CloudMagnet.normalizedInfoHash(rawResultHash) ?? rawResultHash.lowercased()
        let hashMatched = !expectedHash.isEmpty && resultHash == expectedHash.lowercased()
        let receiptTextMatched = {
            guard let resultRow else { return false }
            let receiptMessage = responseErrorText(resultRow, fallback: "").lowercased()
            return receiptMessage.contains("任务已存在") || receiptMessage.contains("重复的链接") || receiptMessage.contains("请勿输入重复")
        }()
        if textMatched || receiptTextMatched {
            return message.isEmpty ? (responseErrorText(resultRow ?? [:], fallback: "任务已存在，请勿输入重复的链接地址")) : message
        }
        if topCode == 10008 || resultCode == 10008 {
            if expectedHash.isEmpty || hashMatched || resultHash.isEmpty {
                return "任务已存在，请勿输入重复的链接地址"
            }
        }
        return nil
    }

    private static func responseErrorText(_ json: [String: Any], fallback: String) -> String {
        let candidates: [Any?] = [
            json["error"], json["error_msg"], json["message"], json["msg"], json["errmsg"],
            (json["data"] as? [String: Any])?["error"],
            (json["data"] as? [String: Any])?["message"],
        ]
        for candidate in candidates {
            let value = text(candidate).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return fallback
    }
}

// MARK: - 115 云下载保存目录（持久化，对齐 5.1 Cloud115Store offlineDirectory）
public enum Peach115OfflineDirectoryStore {
    private static let directoryKey = "MOMPeach.offline.directoryID"
    private static let pathKey = "MOMPeach.offline.directoryPath"
    private static let accountKey = "MOMPeach.offline.accountID"

    public static var directoryID: String {
        get { UserDefaults.standard.string(forKey: directoryKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: directoryKey) }
    }

    public static var directoryPath: String {
        get { UserDefaults.standard.string(forKey: pathKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: pathKey) }
    }

    public static var accountID: String {
        get { UserDefaults.standard.string(forKey: accountKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: accountKey) }
    }

    public static func save(accountID: String, directoryID: String, path: String) {
        self.accountID = accountID
        self.directoryID = directoryID
        self.directoryPath = path
    }

    public static func reset() {
        directoryID = ""
        directoryPath = ""
        accountID = ""
    }

    public static var summaryText: String {
        let accounts = Peach115AccountStore.shared.accounts
        guard let account = accounts.first(where: { $0.id == accountID }) ?? accounts.first else {
            return "未登录 115"
        }
        if directoryID.isEmpty { return "\(account.nickname) · 115 默认目录" }
        return "\(account.nickname) · \(directoryPath.isEmpty ? "目录 \(directoryID)" : directoryPath)"
    }
}

// MARK: - 扫描流量计量（真实字节统计，按月落盘）
public final class PeachTrafficMeter: @unchecked Sendable {
    public static let shared = PeachTrafficMeter()

    private let lock = NSLock()
    private let defaults = UserDefaults.standard
    private let storageKey = "MOMPeach.traffic.monthly.v1"
    private let flushQueue = DispatchQueue(label: "com.hzs.mom.mompeach.traffic.flush", qos: .utility)
    private var loaded = false
    private var allMonths: [String: Any] = [:]
    private var cachedMonth: String = ""
    private var cachedRecords: [String: Any] = [:]
    private var flushScheduled = false

    private init() {}

    private func monthKey(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: date)
    }

    private func loadAllLocked() -> [String: Any] {
        if !loaded {
            allMonths = defaults.dictionary(forKey: storageKey) ?? [:]
            loaded = true
        }
        return allMonths
    }

    private func loadLocked(month: String) -> [String: Any] {
        let all = loadAllLocked()
        if cachedMonth == month { return cachedRecords }
        let record = all[month] as? [String: Any] ?? [:]
        cachedMonth = month
        cachedRecords = record
        return record
    }

    private func scheduleFlushLocked() {
        guard !flushScheduled else { return }
        flushScheduled = true
        flushQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.flushToDefaults()
        }
    }

    private func flushToDefaults() {
        lock.lock()
        flushScheduled = false
        var all = allMonths
        lock.unlock()
        // 只保留最近 12 个月，避免 UserDefaults 无限增长。
        if all.count > 12 {
            let keys = all.keys.sorted()
            for key in keys.prefix(all.count - 12) { all.removeValue(forKey: key) }
        }
        defaults.set(all, forKey: storageKey)
    }

    /// 只更新内存并合并 2.5s 写一次 UserDefaults；绝不在每次 115 响应回调里同步读写默认值。
    public func record(bytes: Int, category: String, directoryID: String = "", directoryName: String = "") {
        guard bytes > 0 else { return }
        lock.lock()
        let month = monthKey()
        var record = loadLocked(month: month)
        var categories = record["categories"] as? [String: Int] ?? [:]
        categories[category, default: 0] += bytes
        record["categories"] = categories
        record["total"] = (record["total"] as? Int ?? 0) + bytes
        if !directoryID.isEmpty {
            var directories = record["directories"] as? [String: Int] ?? [:]
            let key = directoryName.isEmpty ? directoryID : "\(directoryID)·\(directoryName)"
            directories[key, default: 0] += bytes
            record["directories"] = directories
        }
        allMonths[month] = record
        cachedMonth = month
        cachedRecords = record
        scheduleFlushLocked()
        lock.unlock()
    }

    public struct Snapshot: Sendable {
        public let month: String
        public let total: Int
        public let categories: [(name: String, bytes: Int)]
        public let directories: [(name: String, bytes: Int)]
    }

    public func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        let month = monthKey()
        let record = loadLocked(month: month)
        let categories = (record["categories"] as? [String: Int] ?? [:])
            .map { (name: $0.key, bytes: $0.value) }
            .sorted { $0.bytes > $1.bytes }
        let directories = (record["directories"] as? [String: Int] ?? [:])
            .map { (name: $0.key, bytes: $0.value) }
            .sorted { $0.bytes > $1.bytes }
        return Snapshot(month: month, total: record["total"] as? Int ?? 0, categories: categories, directories: directories)
    }

    public var totalBytesThisMonth: Int {
        snapshot().total
    }

    public func resetCurrentMonth() {
        lock.lock()
        let month = monthKey()
        _ = loadAllLocked()
        allMonths.removeValue(forKey: month)
        cachedMonth = month
        cachedRecords = [:]
        scheduleFlushLocked()
        lock.unlock()
    }

    public static func formatBytes(_ bytes: Int) -> String {
        let value = Double(max(0, bytes))
        if value >= 1024 * 1024 * 1024 { return String(format: "%.2f GB", value / 1024 / 1024 / 1024) }
        if value >= 1024 * 1024 { return String(format: "%.2f MB", value / 1024 / 1024) }
        if value >= 1024 { return String(format: "%.1f KB", value / 1024) }
        return "\(Int(value)) B"
    }
}