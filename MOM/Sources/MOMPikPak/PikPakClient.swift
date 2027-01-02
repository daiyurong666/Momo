import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// PikPak 原生协议客户端（独立 MOMPikPak 模块）。
/// 移植自 NihilDigit/piko 依赖的 pikpak-kotlin SDK：密码/设备授权登录、token 刷新、
/// captcha_sign、文件管理、磁力解析、秒传/离线回退与多清晰度播放链接。
public actor PikPakClient {
    public static let userBase = "https://user.mypikpak.com"
    public static let driveBase = "https://api-drive.mypikpak.com"
    public static let clientID = "YNxT9w7GMdWvEOKa"
    public static let clientSecret = "dbw2OtmVEeuUvIptb1Coyg"
    public static let userAgent = "ANDROID-com.pikcloud.pikpak/1.21.0"
    public static let packageName = "com.pikcloud.pikpak"
    public static let clientVersion = "1.21.0"
    public static let defaultScope = "user pan offline"
    public static let captchaSalts: [String] = [
        "",
        "E32cSkYXC2bciKJGxRsE8ZgwmH/YwkvpD6/O9guSOa2irCwciH4xPHaH",
        "QtqgfMgHP2TFl",
        "zOKgHT56L7nIzFzDpUGhpWFrgP53m3G6ML",
        "S",
        "THxpsktzfFXizUv7DK1y/N7NZ1WhayViluBEvAJJ8bA1Wr6",
        "y9PXH3xGUhG/zQI8CaapRw2LhldCaFM9CRlKpZXJvj+pifu",
        "+RaaG7T8FRTI4cP019N5y9ofLyHE9ySFUr",
        "6Pf1l8UTeuzYldGtb/d"
    ]

    public private(set) var session: PikPakSession?
    private var deviceId: String
    private var usernameHint: String = ""
    private var captchaTokens: [String: String] = [:]
    private let urlSession: URLSession
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var sessionChangeHandler: (@Sendable (PikPakSession) -> Void)?

    private let userBase: String
    private let driveBase: String

    public init(
        session: PikPakSession? = nil,
        deviceId: String? = nil,
        urlSession: URLSession? = nil,
        userBase: String = PikPakClient.userBase,
        driveBase: String = PikPakClient.driveBase
    ) {
        self.userBase = userBase.hasSuffix("/") ? String(userBase.dropLast()) : userBase
        self.driveBase = driveBase.hasSuffix("/") ? String(driveBase.dropLast()) : driveBase
        self.session = session
        let resolvedDevice = deviceId ?? session?.deviceId ?? PikPakDeviceIdentity.current()
        self.deviceId = resolvedDevice.isEmpty ? PikPakCrypto.randomHex(byteCount: 16) : resolvedDevice
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 22
            config.timeoutIntervalForResource = 60
            config.httpAdditionalHeaders = ["User-Agent": PikPakClient.userAgent]
            self.urlSession = URLSession(configuration: config)
        }
        self.usernameHint = session?.username ?? ""
    }

    // MARK: - 会话

    public func setSessionChangeHandler(_ handler: (@Sendable (PikPakSession) -> Void)?) {
        sessionChangeHandler = handler
    }

    private func notifySessionChanged(_ newSession: PikPakSession) {
        sessionChangeHandler?(newSession)
    }

    public func updateSession(_ newSession: PikPakSession?) {
        session = newSession
        if let newSession {
            deviceId = newSession.deviceId.isEmpty ? deviceId : newSession.deviceId
            if !newSession.username.isEmpty { usernameHint = newSession.username }
        }
    }

    public func signOut() {
        session = nil
        captchaTokens.removeAll()
    }

    public func hasSession() -> Bool {
        guard let session else { return false }
        return !session.accessToken.isEmpty
    }

    public func currentSession() -> PikPakSession? { session }

    // MARK: - 登录

    public func signIn(username: String, password: String) async throws -> PikPakSession {
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw PikPakError.invalidInput("请输入 PikPak 账号（邮箱或手机号）") }
        guard !password.isEmpty else { throw PikPakError.invalidInput("请输入 PikPak 密码") }
        usernameHint = account
        captchaTokens.removeAll()
        let action = "POST:https://user.mypikpak.com/v1/auth/signin"
        let captcha = try await initCaptcha(action: action, username: account)
        let body: [String: Any] = [
            "client_id": PikPakClient.clientID,
            "client_secret": PikPakClient.clientSecret,
            "grant_type": "password",
            "username": account,
            "password": password,
            "captcha_token": captcha
        ]
        let response = try await request(method: "POST", base: userBase, path: "/v1/auth/signin", body: body, auth: false, captchaAction: nil, retryOnCaptcha: false)
        let newSession = try makeSession(from: response, previous: nil, username: account)
        guard !newSession.accessToken.isEmpty else {
            throw PikPakError.invalidResponse("登录响应缺少 access_token")
        }
        session = newSession
        notifySessionChanged(newSession)
        return newSession
    }

    public func beginDeviceAuthorization(platform: String = "MOM") async throws -> PikPakDeviceAuthorization {
        captchaTokens.removeAll()
        let body: [String: Any] = [
            "client_id": PikPakClient.clientID,
            "scope": PikPakClient.defaultScope
        ]
        let response = try await request(method: "POST", base: userBase, path: "/v1/auth/device/code", body: body, auth: false, captchaAction: nil)
        let deviceCode = PikPakJSON.string(response["device_code"])
        let userCode = PikPakJSON.string(response["user_code"])
        guard !deviceCode.isEmpty, !userCode.isEmpty else {
            throw PikPakError.invalidResponse("设备授权响应缺少 device_code / user_code")
        }
        let expiresIn = max(10, PikPakJSON.double(response["expires_in"], default: 300))
        let interval = max(2, PikPakJSON.double(response["interval"], default: 5))
        let scope = PikPakClient.defaultScope
        let encodedScope = scope.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? scope
        let encodedUserCode = userCode.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? userCode
        let platformName = platform.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? platform
        let qr = "https://mypikpak.com/drive/qr-login?client_id=\(PikPakClient.clientID)&scope=\(encodedScope)&user_code=\(encodedUserCode)&platform=\(platformName)"
        let verify = PikPakJSON.string(response["verification_uri"]) + PikPakJSON.string(response["verification_uri_complete"])
        return PikPakDeviceAuthorization(
            deviceCode: deviceCode,
            userCode: userCode,
            expiresInSeconds: expiresIn,
            intervalSeconds: interval,
            verificationURLString: verify.isEmpty ? qr : (PikPakJSON.string(response["verification_uri"]).isEmpty ? qr : verify),
            issuedAt: Date().timeIntervalSince1970,
            scope: scope,
            deviceId: deviceId
        )
    }

    public func pollDeviceAuthorization(_ authorization: PikPakDeviceAuthorization) async throws -> PikPakDevicePollResult {
        if Date().timeIntervalSince1970 >= authorization.expiresAt {
            throw PikPakError.invalidInput("设备授权已过期，请重新发起登录")
        }
        let body: [String: Any] = [
            "client_id": PikPakClient.clientID,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": authorization.deviceCode
        ]
        let raw = try await rawRequest(method: "POST", base: userBase, path: "/v1/auth/token", body: body, auth: false, captchaAction: nil, extraHeaders: nil)
        let json = raw.json
        let error = PikPakJSON.string(json["error"])
        let code = PikPakJSON.int(json["error_code"], default: 0)
        if error == "authorization_pending" || code == 4050 || error == "slow_down" {
            if error == "slow_down" || code == 4051 {
                return .slowDown(intervalSeconds: authorization.intervalSeconds + 5)
            }
            return .pending
        }
        if error == "expired_token" || error == "access_denied" || code == 4052 || code == 4053 {
            throw PikPakError.server(code: code, message: PikPakJSON.string(json["error_description"]).isEmpty ? error : PikPakJSON.string(json["error_description"]))
        }
        if raw.status >= 400 && error.isEmpty && code == 0 {
            throw PikPakError.http(raw.status, "user.mypikpak.com")
        }
        if code != 0 || !error.isEmpty {
            let message = PikPakJSON.string(json["error_description"]).isEmpty ? (PikPakJSON.string(json["message"]).isEmpty ? error : PikPakJSON.string(json["message"])) : PikPakJSON.string(json["error_description"])
            throw PikPakError.server(code: code, message: message)
        }
        let newSession = try makeSession(from: json, previous: nil, username: usernameHint)
        guard !newSession.accessToken.isEmpty, !newSession.refreshToken.isEmpty else {
            throw PikPakError.invalidResponse("设备授权未返回完整 token")
        }
        session = newSession
        notifySessionChanged(newSession)
        return .authorized(newSession)
    }

    @discardableResult
    public func refreshSession(force: Bool = false) async throws -> PikPakSession {
        guard let current = session else { throw PikPakError.notLoggedIn }
        if !force && current.isUsable && !current.needsRefresh { return current }
        guard !current.refreshToken.isEmpty else {
            throw PikPakError.http(401, "user.mypikpak.com")
        }
        let body: [String: Any] = [
            "client_id": PikPakClient.clientID,
            "client_secret": PikPakClient.clientSecret,
            "grant_type": "refresh_token",
            "refresh_token": current.refreshToken
        ]
        do {
            let response = try await request(method: "POST", base: userBase, path: "/v1/auth/token", body: body, auth: false, captchaAction: nil, retryOnCaptcha: false, forceNoAuth: true)
            let refreshed = try makeSession(from: response, previous: current, username: current.username)
            guard !refreshed.accessToken.isEmpty else {
                throw PikPakError.http(401, "user.mypikpak.com")
            }
            session = refreshed
            notifySessionChanged(refreshed)
            return refreshed
        } catch let error as PikPakError {
            if case .server(let code, _) = error, code == 9 { throw error }
            if case .network = error { throw error }
            throw PikPakError.http(401, "user.mypikpak.com")
        }
    }

    private func ensureAccessToken() async throws -> String {
        guard let current = session, !current.accessToken.isEmpty else { throw PikPakError.notLoggedIn }
        if current.needsRefresh {
            if let refreshed = try? await refreshSession(force: true), !refreshed.accessToken.isEmpty {
                return refreshed.accessToken
            }
            return current.accessToken
        }
        return current.accessToken
    }

    private func makeSession(from json: [String: Any], previous: PikPakSession?, username: String) throws -> PikPakSession {
        let access = PikPakJSON.string(json["access_token"])
        let refresh = PikPakJSON.string(json["refresh_token"])
        let expiresIn = PikPakJSON.double(json["expires_in"], default: 3600)
        let subRaw = PikPakJSON.string(json["sub"])
        let sub = subRaw.isEmpty ? (previous?.sub.isEmpty == false ? previous!.sub : PikPakJSON.jwtSub(access)) : subRaw
        let scope = PikPakJSON.string(json["scope"]).isEmpty ? (previous?.scope ?? PikPakClient.defaultScope) : PikPakJSON.string(json["scope"])
        let device = deviceId.isEmpty ? (previous?.deviceId ?? PikPakDeviceIdentity.current()) : deviceId
        let expiresAt = Date().timeIntervalSince1970 + max(0, expiresIn) - 300
        return PikPakSession(
            accessToken: access,
            refreshToken: refresh.isEmpty ? (previous?.refreshToken ?? "") : refresh,
            sub: sub,
            scope: scope,
            expiresAt: expiresAt,
            deviceId: device,
            username: username.isEmpty ? (previous?.username ?? usernameHint) : username
        )
    }

    // MARK: - Captcha

    private func initCaptcha(action: String, username: String? = nil) async throws -> String {
        let body: [String: Any] = [
            "client_id": PikPakClient.clientID,
            "device_id": deviceId,
            "action": action,
            "meta": ["username": username ?? usernameHint]
        ]
        let raw = try await rawRequest(method: "POST", base: userBase, path: "/v1/shield/captcha/init", body: body, auth: false, captchaAction: nil, extraHeaders: nil)
        let json = raw.json
        let code = PikPakJSON.int(json["error_code"], default: 0)
        if code != 0 || raw.status >= 400 {
            let message = PikPakJSON.string(json["error_description"]).isEmpty ? PikPakJSON.string(json["error"]) : PikPakJSON.string(json["error_description"])
            throw PikPakError.server(code: code, message: message.isEmpty ? "captcha init HTTP \(raw.status)" : message)
        }
        let token = PikPakJSON.string(json["captcha_token"])
        guard !token.isEmpty else { throw PikPakError.invalidResponse("captcha/init 缺少 captcha_token") }
        captchaTokens[action] = token
        return token
    }

    private func refreshCaptcha(action: String, rejected: String) async throws -> String {
        guard let current = session else { throw PikPakError.notLoggedIn }
        let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        var signRaw = PikPakClient.clientID + PikPakClient.clientVersion + PikPakClient.packageName + deviceId + timestamp
        for salt in PikPakClient.captchaSalts {
            signRaw = PikPakCrypto.md5(signRaw + salt)
        }
        let body: [String: Any] = [
            "action": action,
            "captcha_token": rejected,
            "client_id": PikPakClient.clientID,
            "device_id": deviceId,
            "meta": [
                "captcha_sign": "1." + signRaw,
                "user_id": current.sub,
                "package_name": PikPakClient.packageName,
                "client_version": PikPakClient.clientVersion,
                "timestamp": timestamp
            ],
            "redirect_uri": "ttps://api.mypikpak.com/v1/auth/callback"
        ]
        let raw = try await rawRequest(method: "POST", base: userBase, path: "/v1/shield/captcha/init", query: [URLQueryItem(name: "client_id", value: PikPakClient.clientID)], body: body, auth: false, captchaAction: nil, extraHeaders: nil)
        let token = PikPakJSON.string(raw.json["captcha_token"])
        guard !token.isEmpty else {
            let code = PikPakJSON.int(raw.json["error_code"], default: raw.status)
            throw PikPakError.server(code: code, message: PikPakJSON.string(raw.json["error_description"]))
        }
        captchaTokens[action] = token
        return token
    }

    // MARK: - 底层请求

    private struct RawResponse {
        let status: Int
        let data: Data
        let json: [String: Any]
        let host: String
    }

    private func rawRequest(
        method: String,
        base: String,
        path: String,
        query: [URLQueryItem] = [],
        body: [String: Any]? = nil,
        auth: Bool = true,
        captchaAction: String? = nil,
        extraHeaders: [String: String]? = nil
    ) async throws -> RawResponse {
        guard var components = URLComponents(string: base + path) else {
            throw PikPakError.invalidInput("无效的 PikPak 接口地址")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw PikPakError.invalidInput("无效的 PikPak 接口地址") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 22
        request.setValue(PikPakClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        request.setValue(PikPakClient.clientID, forHTTPHeaderField: "X-Client-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let extraHeaders {
            for (k, v) in extraHeaders { request.setValue(v, forHTTPHeaderField: k) }
        }
        if auth {
            let token = try await ensureAccessToken()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let action = captchaAction {
            if let token = captchaTokens[action] {
                request.setValue(token, forHTTPHeaderField: "X-Captcha-Token")
            } else {
                let token = try await initCaptcha(action: action, username: usernameHint)
                request.setValue(token, forHTTPHeaderField: "X-Captcha-Token")
            }
        }
        var lastError: Error?
        var data = Data()
        var response: URLResponse?
        for attempt in 0..<2 {
            do {
                (data, response) = try await urlSession.data(for: request)
                lastError = nil
                break
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
        if let lastError { throw PikPakError.network(lastError.localizedDescription) }
        guard let http = response as? HTTPURLResponse else { throw PikPakError.invalidResponse("非 HTTP 响应") }
        let json: [String: Any]
        if data.isEmpty {
            json = [:]
        } else if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = object
        } else {
            json = [:]
        }
        return RawResponse(status: http.statusCode, data: data, json: json, host: url.host ?? "mypikpak.com")
    }

    private func request(
        method: String,
        base: String,
        path: String,
        query: [URLQueryItem] = [],
        body: [String: Any]? = nil,
        auth: Bool = true,
        captchaAction: String? = nil,
        retryOnCaptcha: Bool = true,
        forceNoAuth: Bool = false,
        extraHeaders: [String: String]? = nil
    ) async throws -> [String: Any] {
        var captchaRetried = false
        var authRetried = false
        while true {
            let raw = try await rawRequest(method: method, base: base, path: path, query: query, body: body, auth: auth && !forceNoAuth, captchaAction: captchaAction, extraHeaders: extraHeaders)
            let json = raw.json
            let code = PikPakJSON.int(json["error_code"], default: 0)
            let errorName = PikPakJSON.string(json["error"])
            let description = PikPakJSON.string(json["error_description"])
            let message = description.isEmpty ? (PikPakJSON.string(json["message"]).isEmpty ? (errorName.isEmpty ? "HTTP \(raw.status)" : errorName) : PikPakJSON.string(json["message"])) : description

            // captcha 失效：刷新 X-Captcha-Token 后重试一次
            if code == 9, retryOnCaptcha, !captchaRetried, let action = captchaAction {
                captchaRetried = true
                let rejected = captchaTokens[action] ?? ""
                do {
                    _ = try await refreshCaptcha(action: action, rejected: rejected)
                } catch {
                    _ = try? await initCaptcha(action: action, username: usernameHint)
                }
                continue
            }
            // access_token 过期：refresh_token 换新后重试一次
            if auth, !forceNoAuth, !authRetried, (raw.status == 401 || code == 16 || errorName == "invalid_token" || errorName == "unauthenticated") {
                authRetried = true
                if (try? await refreshSession(force: true)) != nil { continue }
                throw PikPakError.http(401, raw.host)
            }
            if raw.status >= 400 || code != 0 || (!errorName.isEmpty && json["error_code"] != nil) {
                if raw.status >= 400 || code != 0 {
                    throw PikPakError.server(code: code == 0 ? raw.status : code, message: message)
                }
            }
            if !(200...299).contains(raw.status) {
                throw PikPakError.http(raw.status, raw.host)
            }
            guard !raw.data.isEmpty else { return [:] }
            guard !json.isEmpty || raw.data == Data("{}".utf8) else {
                throw PikPakError.invalidResponse("响应不是 JSON 对象")
            }
            return json
        }
    }

    // MARK: - 文件管理

    public func listFiles(parentId: String = "", pageSize: Int = 100, pageToken: String = "") async throws -> PikPakFilePage {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "thumbnail_size", value: "SIZE_SMALL"),
            URLQueryItem(name: "limit", value: String(max(1, min(pageSize, 500)))),
            URLQueryItem(name: "with_audit", value: "false"),
            URLQueryItem(name: "filters", value: "{\"trashed\":{\"eq\":false}}")
        ]
        if !parentId.isEmpty { items.append(URLQueryItem(name: "parent_id", value: parentId)) }
        if !pageToken.isEmpty { items.append(URLQueryItem(name: "page_token", value: pageToken)) }
        let json = try await request(method: "GET", base: driveBase, path: "/drive/v1/files", query: items, auth: true, captchaAction: "GET:/drive/v1/files")
        let data = try JSONSerialization.data(withJSONObject: json)
        return try decoder.decode(PikPakFilePage.self, from: data)
    }

    public func listAllFiles(parentId: String = "", maxPages: Int = 20) async throws -> [PikPakFileStat] {
        var all: [PikPakFileStat] = []
        var token = ""
        var page = 0
        repeat {
            let result = try await listFiles(parentId: parentId, pageSize: 500, pageToken: token)
            all.append(contentsOf: result.files.filter { !$0.trashed })
            token = result.nextPageToken
            page += 1
        } while !token.isEmpty && page < maxPages
        return all
    }

    public func getFile(fileId: String, usage: String? = nil) async throws -> PikPakFileDetail {
        let trimmed = fileId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PikPakError.invalidInput("文件 ID 为空") }
        var items: [URLQueryItem] = [URLQueryItem(name: "thumbnail_size", value: "SIZE_SMALL")]
        if let usage, !usage.isEmpty { items.append(URLQueryItem(name: "usage", value: usage)) }
        let json = try await request(method: "GET", base: driveBase, path: "/drive/v1/files/\(trimmed)", query: items, auth: true, captchaAction: "GET:/drive/v1/files")
        let data = try JSONSerialization.data(withJSONObject: json)
        return try decoder.decode(PikPakFileDetail.self, from: data)
    }

    public func createFolder(name: String, parentId: String = "") async throws -> PikPakFileStat {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PikPakError.invalidInput("文件夹名称不能为空") }
        var body: [String: Any] = ["kind": "drive#folder", "name": trimmed]
        if !parentId.isEmpty { body["parent_id"] = parentId }
        let json = try await request(method: "POST", base: driveBase, path: "/drive/v1/files", body: body, auth: true, captchaAction: "POST:/drive/v1/files")
        if let fileObj = json["file"] as? [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: fileObj)
            return try decoder.decode(PikPakFileStat.self, from: data)
        }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try decoder.decode(PikPakFileStat.self, from: data)
    }

    public func renameFile(fileId: String, newName: String) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fileId.isEmpty else { throw PikPakError.invalidInput("文件 ID 为空") }
        guard !trimmed.isEmpty else { throw PikPakError.invalidInput("新名称不能为空") }
        _ = try await request(method: "PATCH", base: driveBase, path: "/drive/v1/files/\(fileId)", body: ["name": trimmed], auth: true, captchaAction: "PATCH:/drive/v1/files")
    }

    public func deleteFile(fileId: String) async throws {
        guard !fileId.isEmpty else { throw PikPakError.invalidInput("文件 ID 为空") }
        _ = try await request(method: "DELETE", base: driveBase, path: "/drive/v1/files/\(fileId)", auth: true, captchaAction: "DELETE:/drive/v1/files")
    }

    // MARK: - 磁力解析 / 秒传 / 离线

    public func resolveMagnet(_ magnet: String) async throws -> PikPakMagnetResource? {
        let url = magnet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw PikPakError.invalidInput("磁力链接为空") }
        let body: [String: Any] = ["urls": url, "page_size": 500, "thumbnail_type": "FROM_HASH"]
        let json = try await request(method: "POST", base: driveBase, path: "/drive/v1/resource/list", body: body, auth: true, captchaAction: "POST:/drive/v1/resource/list")
        return PikPakMagnetParser.parse(json)
    }

    /// 秒传单个文件；内容未命中（phase != COMPLETE）时删除挂起节点并返回 nil，调用方可回退离线任务。
    public func instantCreate(file: PikPakMagnetFile, parentId: String = "", name: String? = nil) async throws -> PikPakFileStat? {
        guard let gcid = file.gcid, !gcid.isEmpty else { return nil }
        let fileName = (name?.isEmpty == false ? name! : file.name)
        var body: [String: Any] = [
            "kind": "drive#file",
            "name": fileName,
            "size": String(file.size),
            "hash": gcid,
            "upload_type": "UPLOAD_TYPE_RESUMABLE",
            "body": ["duration": "", "width": "", "height": ""],
            "objProvider": ["provider": "UPLOAD_TYPE_UNKNOWN"]
        ]
        if !parentId.isEmpty { body["parent_id"] = parentId }
        let json = try await request(method: "POST", base: driveBase, path: "/drive/v1/files", body: body, auth: true, captchaAction: "POST:/drive/v1/files")
        guard let fileObj = json["file"] as? [String: Any] else {
            throw PikPakError.invalidResponse("秒传响应缺少 file 节点")
        }
        let data = try JSONSerialization.data(withJSONObject: fileObj)
        let node = try decoder.decode(PikPakFileStat.self, from: data)
        guard node.phase == "PHASE_TYPE_COMPLETE" else {
            if !node.id.isEmpty { try? await deleteFile(fileId: node.id) }
            return nil
        }
        return node
    }

    public func createUrlFile(magnet: String, parentId: String = "") async throws -> PikPakCreateUrlResult {
        var body: [String: Any] = [
            "kind": "drive#file",
            "upload_type": "UPLOAD_TYPE_URL",
            "url": ["url": magnet]
        ]
        if !parentId.isEmpty { body["parent_id"] = parentId }
        let json = try await request(method: "POST", base: driveBase, path: "/drive/v1/files", body: body, auth: true, captchaAction: "POST:/drive/v1/files")
        if let taskObj = json["task"] as? [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: taskObj)
            return PikPakCreateUrlResult(task: try decoder.decode(PikPakDriveTask.self, from: data), file: nil)
        }
        var stat: PikPakFileStat?
        if let fileObj = json["file"] as? [String: Any] {
            stat = try? decoder.decode(PikPakFileStat.self, from: JSONSerialization.data(withJSONObject: fileObj))
        }
        return PikPakCreateUrlResult(task: nil, file: stat)
    }

    public func getTask(taskId: String) async throws -> PikPakDriveTask {
        guard !taskId.isEmpty else { throw PikPakError.invalidInput("任务 ID 为空") }
        let json = try await request(method: "GET", base: driveBase, path: "/drive/v1/tasks/\(taskId)", auth: true, captchaAction: "GET:/drive/v1/tasks")
        let data = try JSONSerialization.data(withJSONObject: json)
        return try decoder.decode(PikPakDriveTask.self, from: data)
    }

    public func waitForTask(taskId: String, timeout: TimeInterval = 45, interval: TimeInterval = 1.0) async throws -> PikPakDriveTask {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            let task = try await getTask(taskId: taskId)
            if task.isComplete { return task }
            if task.isFailed {
                throw PikPakError.offlineFailed(task.message.isEmpty ? "离线任务返回 PHASE_TYPE_ERROR" : task.message)
            }
            try await Task.sleep(nanoseconds: UInt64(max(0.2, interval) * 1_000_000_000))
        }
        throw PikPakError.offlineFailed("离线任务等待超时（\(Int(timeout)) 秒）")
    }

    // MARK: - 播放

    public func playbackVariants(fileId: String) async throws -> (file: PikPakFileStat, variants: [PikPakResolvedVariant]) {
        let detail = try await getFile(fileId: fileId)
        let variants = Self.makeVariants(from: detail)
        guard !variants.isEmpty else {
            throw PikPakError.noPlayableFile("PikPak 文件「\(detail.name)」暂无可用播放链接")
        }
        return (detail.asFileStat, variants)
    }

    public func resolvePlayback(fileId: String, preferredQuality: String? = nil) async throws -> PikPakResolvedVariant {
        let result = try await playbackVariants(fileId: fileId)
        return Self.selectVariant(from: result.variants, preferredQuality: preferredQuality) ?? result.variants[0]
    }

    /// JavRanking / LTX 共用秒播链路：解析磁力 → 命中秒传直接取文件 → 未命中回退离线任务 → 取全清晰度签名链接。
    public func playableStream(
        magnet: String,
        parentId: String = "",
        preferredQuality: String? = nil,
        allowOfflineFallback: Bool = true,
        taskTimeout: TimeInterval = 45
    ) async throws -> PikPakPlaybackResult {
        guard let current = session, !current.accessToken.isEmpty else { throw PikPakError.notLoggedIn }
        let trimmed = magnet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PikPakError.noPlayableFile("当前资源缺少磁力链接") }

        var fileId = ""
        var usedOffline = false
        let isMagnet = trimmed.lowercased().hasPrefix("magnet:")
        if isMagnet {
            let resource = try await resolveMagnet(trimmed)
            if let resource, let instant = resource.primaryInstantVideo, let gcid = instant.gcid, !gcid.isEmpty {
                if let created = try await instantCreate(file: instant, parentId: parentId) {
                    fileId = created.id
                }
            }
        }
        if fileId.isEmpty {
            guard allowOfflineFallback else {
                throw PikPakError.noPlayableFile(isMagnet ? "该磁力未命中 PikPak 秒传，且已关闭离线回退" : "非磁力链接（ed2k）需通过离线任务解析，且已关闭离线回退")
            }
            usedOffline = true
            let created = try await createUrlFile(magnet: trimmed, parentId: parentId)
            if let file = created.file, !file.id.isEmpty {
                fileId = file.id
            } else if let task = created.task, !task.id.isEmpty {
                let completed = try await waitForTask(taskId: task.id, timeout: taskTimeout)
                if !completed.fileId.isEmpty {
                    fileId = completed.fileId
                } else {
                    // 极少数完成响应不带 file_id，从父目录按任务名查找最新文件。
                    let files = try await listAllFiles(parentId: parentId)
                    let expected = completed.fileName.isEmpty ? completed.name : completed.fileName
                    if let found = files.first(where: { !expected.isEmpty && $0.name == expected }) ?? files.first(where: { $0.isVideo }) {
                        fileId = found.id
                    }
                }
            }
        }
        guard !fileId.isEmpty else {
            throw PikPakError.noPlayableFile("PikPak 未返回可播放文件（磁力可能无视频或未被收录）")
        }
        let playback = try await playbackVariants(fileId: fileId)
        let selected = Self.selectVariant(from: playback.variants, preferredQuality: preferredQuality) ?? playback.variants[0]
        return PikPakPlaybackResult(file: playback.file, variants: playback.variants, selected: selected, usedOfflineFallback: usedOffline, magnet: trimmed)
    }

    public nonisolated static func makeVariants(from detail: PikPakFileDetail) -> [PikPakResolvedVariant] {
        var result: [PikPakResolvedVariant] = []
        var seenURLs: Set<String> = []
        let originMedia = detail.medias.first(where: { $0.isOrigin })
        let width = originMedia?.video?.width ?? Int(detail.params["width"] ?? "") ?? 0
        let height = originMedia?.video?.height ?? Int(detail.params["height"] ?? "") ?? 0
        let origin = detail.originalLink
        if !origin.url.isEmpty {
            let quality = height > 0 ? "\(height)P" : "原画"
            let label = height > 0 ? "原画 \(quality)" : "原画"
            result.append(PikPakResolvedVariant(
                fileId: detail.id,
                label: label,
                quality: quality,
                url: origin.url,
                width: width,
                height: height,
                isOrigin: true,
                sizeBytes: detail.sizeBytes
            ))
            seenURLs.insert(origin.url)
        }
        var transcodeSeen: Set<String> = []
        for media in detail.medias where media.isPlayableTranscode {
            guard !media.link.url.isEmpty, !seenURLs.contains(media.link.url) else { continue }
            let baseLabel = media.qualityLabel
            var label = baseLabel
            if transcodeSeen.contains(label) { label = "\(baseLabel)-\(media.mediaId.prefix(4))" }
            transcodeSeen.insert(label)
            seenURLs.insert(media.link.url)
            result.append(PikPakResolvedVariant(
                fileId: detail.id,
                label: label,
                quality: baseLabel,
                url: media.link.url,
                width: media.video?.width ?? 0,
                height: media.video?.height ?? 0,
                isOrigin: false,
                sizeBytes: 0
            ))
        }
        // 转码线路按清晰度高度降序，原画始终排第一。
        let originItems = result.filter(\.isOrigin)
        let transcodes = result.filter { !$0.isOrigin }.sorted { lhs, rhs in
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            return lhs.label < rhs.label
        }
        return originItems + transcodes
    }

    public nonisolated static func selectVariant(from variants: [PikPakResolvedVariant], preferredQuality: String?) -> PikPakResolvedVariant? {
        guard let preferredQuality, !preferredQuality.isEmpty else {
            return variants.first(where: \.isOrigin) ?? variants.first
        }
        let normalized = preferredQuality.uppercased().replacingOccurrences(of: " ", with: "")
        if normalized == "原画" || normalized == "ORIGINAL" || normalized == "AUTO" || normalized == "自动" {
            return variants.first(where: \.isOrigin) ?? variants.first
        }
        if let exact = variants.first(where: { $0.quality.uppercased() == normalized || $0.label.uppercased() == normalized }) {
            return exact
        }
        if let height = Int(normalized.replacingOccurrences(of: "P", with: "")), height > 0 {
            if let matchedHeight = variants.first(where: { $0.height == height }) { return matchedHeight }
        }
        return variants.first(where: \.isOrigin) ?? variants.first
    }
}

// MARK: - JSON 与磁力树解析

enum PikPakJSON {
    static func string(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    static func int(_ value: Any?, default def: Int = 0) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let n = Int(s) { return n }
        return def
    }

    static func double(_ value: Any?, default def: Double = 0) -> Double {
        if let n = value as? Double { return n }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String, let n = Double(s) { return n }
        return def
    }

    static func bool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s == "true" || s == "1" }
        return false
    }

    static func jwtSub(_ token: String) -> String {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return "" }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return string(object["sub"])
    }
}

enum PikPakMagnetParser {
    static func parse(_ root: [String: Any]) -> PikPakMagnetResource? {
        guard let list = root["list"] as? [String: Any],
              let top = list["resources"] as? [[String: Any]],
              !top.isEmpty else { return nil }
        let singleRootDir = top.count == 1 && isDir(top[0])
        var files: [PikPakMagnetFile] = []
        if singleRootDir {
            let children = (top[0]["dir"] as? [String: Any])?["resources"] as? [[String: Any]] ?? []
            collect(children, prefix: "", into: &files)
        } else {
            collect(top, prefix: "", into: &files)
        }
        guard !files.isEmpty else { return nil }
        guard files.contains(where: { $0.gcid != nil }) else { return nil }
        let name = PikPakJSON.string(top.first?["name"])
        let truncated = !PikPakJSON.string(list["next_page_token"]).isEmpty
        return PikPakMagnetResource(name: name, files: files, truncated: truncated)
    }

    private static func isDir(_ obj: [String: Any]) -> Bool {
        PikPakJSON.bool(obj["is_dir"]) || (obj["kind"] as? String) == "drive#folder"
    }

    private static func collect(_ entries: [[String: Any]], prefix: String, into files: inout [PikPakMagnetFile]) {
        for obj in entries {
            let name = PikPakJSON.string(obj["name"])
            guard !name.isEmpty else { continue }
            let path = prefix.isEmpty ? name : prefix + "/" + name
            if isDir(obj) {
                let children = (obj["dir"] as? [String: Any])?["resources"] as? [[String: Any]] ?? []
                collect(children, prefix: path, into: &files)
            } else {
                let meta = obj["meta"] as? [String: Any] ?? [:]
                let rawHash = PikPakJSON.string(meta["hash"]).trimmingCharacters(in: .whitespacesAndNewlines)
                let gcid = rawHash.isEmpty ? nil : rawHash.uppercased()
                let sizeText = PikPakJSON.string(obj["file_size"])
                let size = Int64(sizeText) ?? Int64(PikPakJSON.double(obj["file_size"]))
                let mime = PikPakJSON.string(meta["mime_type"])
                files.append(PikPakMagnetFile(path: path, size: size, gcid: gcid, mimeType: mime.isEmpty ? nil : mime))
            }
        }
    }
}