import Foundation
import MOMSecurity
import JavaScriptCore
import MOMGate

/// 单个 hub JSON 源的 JavaScriptCore 运行时。
/// 宿主桥与 HGhubX QuickJS 源 API 对齐：host.fetch / fetchAsync / browserFetch /
/// htmlQuery / storage / crypto / auth / info。所有调用放在独立串行队列，不占主线程。
public final class HubRuntime: @unchecked Sendable {
    public let package: SubscriptionPackage

    private let context: JSContext
    private let queue: DispatchQueue
    private let storagePrefix: String
    private let urlSession: URLSession
    private let baseOrigin: String
    private let networkMode: String
    private let cookieScope: HubCookieScope
    private var pending: PendingCall?
    private var resolvedPromiseFunction: JSValue?
    private var thenableResponseFunction: JSValue?

    private final class PendingCall {
        let semaphore = DispatchSemaphore(value: 0)
        var ok = false
        var payload = "null"
    }

    private final class ResponseBox: @unchecked Sendable {
        var data: Data?
        var response: HTTPURLResponse?
        var error: Error?
    }

    public init(package: SubscriptionPackage) throws {
        self.package = package
        guard let context = JSContext() else {
            throw SubscriptionError.runtime("JavaScriptCore 初始化失败")
        }
        self.context = context
        self.queue = DispatchQueue(label: "mom.hub.runtime.\(package.id)", qos: .userInitiated)
        self.storagePrefix = "mom.hub.runtime.\(package.id)."
        self.baseOrigin = (package.primaryOrigin ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.networkMode = (package.network?.mode ?? "").lowercased()
        self.cookieScope = HubCookieScope(package: package)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 55
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Cookie 由 HubCookieJar 按源隔离管理，绝不使用全局共享 Cookie Store。
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 6
        self.urlSession = URLSession(configuration: configuration, delegate: MOMTrustedSessionDelegate.shared, delegateQueue: nil)

        configureContext()
        try loadCode()
    }

    // MARK: - 对外调用

    public func call(_ method: String, input: [String: Any] = [:], timeout: TimeInterval = 40) async throws -> Any {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SubscriptionError.runtime("运行时已释放"))
                    return
                }
                do {
                    let result = try self.callSync(method: method, input: input, timeout: timeout)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func callPage(_ method: String, input: [String: Any], page: Int, size: Int, timeout: TimeInterval = 40, defaultKind: String? = nil) async throws -> HubPage {
        let result = try await call(method, input: input, timeout: timeout)
        return HubValueParser.page(result, requestedPage: page, size: size, defaultKind: defaultKind)
    }

    // MARK: - 上下文

    private func configureContext() {
        context.exceptionHandler = { _, value in
            if let text = value?.toString(), !text.isEmpty {
                HubLog.write("JS exception: \(text)")
            }
        }
        let host = JSValue(newObjectIn: context)!
        let info: [String: Any] = [
            "id": package.id,
            "sourceId": package.id,
            "name": package.name,
            "version": package.version ?? "1.0",
            "apiVersion": package.apiVersion ?? "1",
            "baseUrl": baseOrigin,
            "origins": package.network?.origins ?? (baseOrigin.isEmpty ? [] : [baseOrigin]),
            "mediaOrigins": package.network?.mediaOrigins ?? [],
            "publishOrigins": package.network?.publishOrigins ?? [],
            "mode": package.network?.mode ?? "http",
            "networkMode": networkMode.isEmpty ? "http" : networkMode,
            "limits": [
                "timeoutMs": 15000,
                "maxHtmlBytes": 2 * 1024 * 1024,
                "maxResponseBytes": 2 * 1024 * 1024,
            ],
        ]
        host.setObject(info, forKeyedSubscript: "info" as NSString)

        let auth = JSValue(newObjectIn: context)!
        auth.setObject(UserDefaults.standard.string(forKey: storagePrefix + "auth.token") ?? "", forKeyedSubscript: "token" as NSString)
        host.setObject(auth, forKeyedSubscript: "auth" as NSString)

        let storage = JSValue(newObjectIn: context)!
        let storageGet: @convention(block) (JSValue) -> JSValue = { [weak self] keyValue in
            guard let self else { return JSValue(nullIn: nil)! }
            let key = keyValue.toString() ?? ""
            if let value = UserDefaults.standard.string(forKey: self.storagePrefix + "storage." + key) {
                return JSValue(object: value, in: self.context)
            }
            return JSValue(nullIn: self.context)!
        }
        let storageSet: @convention(block) (JSValue, JSValue) -> Void = { [weak self] keyValue, value in
            guard let self else { return }
            let key = keyValue.toString() ?? ""
            if value.isNull || value.isUndefined {
                UserDefaults.standard.removeObject(forKey: self.storagePrefix + "storage." + key)
            } else if let text = value.toString() {
                UserDefaults.standard.set(text, forKey: self.storagePrefix + "storage." + key)
            }
        }
        let storageRemove: @convention(block) (JSValue) -> Void = { [weak self] keyValue in
            guard let self else { return }
            let key = keyValue.toString() ?? ""
            UserDefaults.standard.removeObject(forKey: self.storagePrefix + "storage." + key)
        }
        storage.setObject(storageGet, forKeyedSubscript: "get" as NSString)
        storage.setObject(storageGet, forKeyedSubscript: "getItem" as NSString)
        storage.setObject(storageSet, forKeyedSubscript: "set" as NSString)
        storage.setObject(storageSet, forKeyedSubscript: "setItem" as NSString)
        storage.setObject(storageRemove, forKeyedSubscript: "remove" as NSString)
        host.setObject(storage, forKeyedSubscript: "storage" as NSString)

        configureCrypto(on: host)
        configureFetch(on: host)
        configureHTML(on: host)
        context.setObject(host, forKeyedSubscript: "host" as NSString)

        let complete: @convention(block) (Bool, JSValue) -> Void = { [weak self] ok, payload in
            guard let self, let pending = self.pending else { return }
            pending.ok = ok
            pending.payload = payload.toString() ?? ""
            pending.semaphore.signal()
        }
        context.setObject(complete, forKeyedSubscript: "__hubComplete" as NSString)
    }

    private func configureFetch(on host: JSValue) {
        // 部分源把 host.fetch 当同步函数使用，也有源直接对它调用 .then / await。
        // 给响应对象定义不可枚举的 then，使同步读取字段和 Promise 协议同时成立。
        thenableResponseFunction = context.evaluateScript("""
        (function(response) {
          if (!response || typeof response !== "object") return response;
          var plain = {};
          for (var key in response) {
            if (Object.prototype.hasOwnProperty.call(response, key)) plain[key] = response[key];
          }
          Object.defineProperty(response, "then", {
            enumerable: false,
            configurable: true,
            value: function(resolve, reject) {
              try {
                if (typeof resolve === "function") resolve(plain);
              } catch (error) {
                if (typeof reject === "function") reject(error);
              }
            }
          });
          return response;
        })
        """)
        let fetchBlock: @convention(block) (JSValue) -> JSValue = { [weak self] request in
            guard let self else { return JSValue(undefinedIn: nil)! }
            let dict = Self.foundationObject(request) as? [String: Any] ?? [:]
            let response = self.performFetch(dict, forceBrowser: false)
            return self.wrappedFetchResponse(response)
        }
        let fetchAsyncBlock: @convention(block) (JSValue) -> JSValue = { [weak self] request in
            guard let self else { return JSValue(undefinedIn: nil)! }
            let dict = Self.foundationObject(request) as? [String: Any] ?? [:]
            let response = self.performFetch(dict, forceBrowser: false)
            let value = self.wrappedFetchResponse(response)
            return self.resolvedPromiseFunction?.call(withArguments: [value]) ?? value
        }
        let browserBlock: @convention(block) (JSValue) -> JSValue = { [weak self] request in
            guard let self else { return JSValue(undefinedIn: nil)! }
            let dict = Self.foundationObject(request) as? [String: Any] ?? [:]
            let response = self.performFetch(dict, forceBrowser: true)
            return self.wrappedFetchResponse(response)
        }
        host.setObject(fetchBlock, forKeyedSubscript: "fetch" as NSString)
        host.setObject(fetchAsyncBlock, forKeyedSubscript: "fetchAsync" as NSString)
        host.setObject(browserBlock, forKeyedSubscript: "browserFetch" as NSString)
    }

    private func wrappedFetchResponse(_ response: [String: Any]) -> JSValue {
        let value = JSValue(object: response, in: context) ?? JSValue(undefinedIn: context)!
        return thenableResponseFunction?.call(withArguments: [value]) ?? value
    }

    private func configureCrypto(on host: JSValue) {
        let crypto = JSValue(newObjectIn: context)!
        let sha: @convention(block) (JSValue) -> JSValue = { [weak self] value in
            let text = value.toString() ?? ""
            let result = HubCrypto.sha256Hex(text)
            return JSValue(object: result, in: self?.context)
        }
        let b64Encode: @convention(block) (JSValue) -> JSValue = { [weak self] value in
            let text = value.toString() ?? ""
            let result: [String: Any] = ["b64": HubCrypto.base64Encode(text)]
            return JSValue(object: result, in: self?.context)
        }
        let b64Decode: @convention(block) (JSValue) -> JSValue = { [weak self] value in
            let text = value.toString() ?? ""
            return JSValue(object: HubCrypto.base64Decode(text), in: self?.context)
        }
        let b64DecodeBytes: @convention(block) (JSValue) -> JSValue = { [weak self] value in
            let text = value.toString() ?? ""
            let bytes = HubCrypto.base64DecodeBytes(text).map { Int($0) }
            return JSValue(object: bytes, in: self?.context)
        }
        let bytesToUtf8: @convention(block) (JSValue) -> JSValue = { [weak self] value in
            let raw = Self.foundationObject(value) as? [Any] ?? []
            let bytes = raw.compactMap { ($0 as? NSNumber)?.uint8Value }
            return JSValue(object: HubCrypto.bytesToUtf8(bytes), in: self?.context)
        }
        let ecdhCreate: @convention(block) () -> JSValue = { [weak self] in
            let result = HubCrypto.ecdhP256Create()
            return JSValue(object: result, in: self?.context)
        }
        let ecdhDerive: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> JSValue = { [weak self] handle, serverPub, salt, infos in
            let list = (Self.foundationObject(infos) as? [Any])?.compactMap { $0 as? String } ?? []
            let result = HubCrypto.ecdhP256Derive(
                handle: handle.toString() ?? "",
                serverPub: serverPub.toString() ?? "",
                salt: salt.toString() ?? "",
                infos: list
            )
            return JSValue(object: result, in: self?.context)
        }
        let gcmEncrypt: @convention(block) (JSValue) -> JSValue = { [weak self] args in
            let dict = Self.foundationObject(args) as? [String: Any] ?? [:]
            let result = HubCrypto.aes256GcmEncrypt(dict)
            return JSValue(object: result, in: self?.context)
        }
        let gcmDecrypt: @convention(block) (JSValue) -> JSValue = { [weak self] args in
            let dict = Self.foundationObject(args) as? [String: Any] ?? [:]
            let result = HubCrypto.aes256GcmDecrypt(dict)
            return JSValue(object: result, in: self?.context)
        }
        let cbcDecrypt: @convention(block) (JSValue) -> JSValue = { [weak self] args in
            let dict = Self.foundationObject(args) as? [String: Any] ?? [:]
            let result = HubCrypto.aesCbcDecrypt(dict)
            return JSValue(object: result, in: self?.context)
        }
        crypto.setObject(sha, forKeyedSubscript: "sha256Hex" as NSString)
        crypto.setObject(b64Encode, forKeyedSubscript: "base64Encode" as NSString)
        crypto.setObject(b64Decode, forKeyedSubscript: "base64Decode" as NSString)
        crypto.setObject(b64DecodeBytes, forKeyedSubscript: "base64DecodeBytes" as NSString)
        crypto.setObject(bytesToUtf8, forKeyedSubscript: "bytesToUtf8" as NSString)
        crypto.setObject(ecdhCreate, forKeyedSubscript: "ecdhP256Create" as NSString)
        crypto.setObject(ecdhDerive, forKeyedSubscript: "ecdhP256Derive" as NSString)
        crypto.setObject(gcmEncrypt, forKeyedSubscript: "aes256GcmEncrypt" as NSString)
        crypto.setObject(gcmDecrypt, forKeyedSubscript: "aes256GcmDecrypt" as NSString)
        crypto.setObject(cbcDecrypt, forKeyedSubscript: "aesCbcDecrypt" as NSString)
        HubHostCryptoExtras.install(on: crypto, context: context)
        host.setObject(crypto, forKeyedSubscript: "crypto" as NSString)
    }

    private func configureHTML(on host: JSValue) {
        let query: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] html, selector in
            let nodes = HubHTMLQuery.query(html: html.toString() ?? "", selector: selector.toString() ?? "")
            return JSValue(object: nodes, in: self?.context) ?? JSValue(undefinedIn: self?.context)!
        }
        host.setObject(query, forKeyedSubscript: "htmlQuery" as NSString)
    }

    // MARK: - 加载源脚本

    private func loadCode() throws {
        guard let code = package.code, !code.isEmpty else { throw SubscriptionError.missingCode }
        let prelude = "var module={exports:{}};var exports=module.exports;\n"
        _ = context.evaluateScript(prelude + code + "\n;", withSourceURL: URL(string: "hub://\(package.id)/\(package.version ?? "1").js"))
        if let exception = context.exception {
            let message = exception.toString() ?? "脚本加载失败"
            context.exception = nil
            throw SubscriptionError.runtime(message)
        }
        resolvedPromiseFunction = context.evaluateScript("(function(v){return Promise.resolve(v);})")
        let helper = """
        globalThis.__hubInvoke = function(method, inputJSON) {
          try {
            var mod = module.exports;
            var fn = mod && mod[method];
            if (typeof fn !== "function") throw new Error("源未实现方法: " + method);
            var output = fn(JSON.parse(inputJSON), host);
            if (output && typeof output.then === "function") {
              output.then(function(value) {
                try {
                  __hubComplete(true, value === undefined ? "null" : JSON.stringify(value));
                } catch (e) {
                  __hubComplete(false, "结果序列化失败: " + String(e && e.message || e));
                }
              }, function(error) {
                __hubComplete(false, String(error && error.message || error));
              });
            } else {
              __hubComplete(true, output === undefined ? "null" : JSON.stringify(output));
            }
          } catch (error) {
            __hubComplete(false, String(error && error.message || error));
          }
        };
        """
        _ = context.evaluateScript(helper)
        if let exception = context.exception {
            let message = exception.toString() ?? "运行时初始化失败"
            context.exception = nil
            throw SubscriptionError.runtime(message)
        }
    }

    // MARK: - 同步调用与微任务泵

    private func callSync(method: String, input: [String: Any], timeout: TimeInterval) throws -> Any {
        let jsonData = try JSONSerialization.data(withJSONObject: input, options: [])
        let inputJSON = String(data: jsonData, encoding: .utf8) ?? "{}"
        let pending = PendingCall()
        self.pending = pending
        defer { self.pending = nil }

        guard let invoke = context.evaluateScript("globalThis.__hubInvoke") else {
            throw SubscriptionError.runtime("运行时入口缺失")
        }
        _ = invoke.call(withArguments: [method, inputJSON])
        if let exception = context.exception {
            let message = exception.toString() ?? "JS 调用异常"
            context.exception = nil
            throw SubscriptionError.runtime(message)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if pending.semaphore.wait(timeout: .now() + 0.04) == .success { break }
            _ = context.evaluateScript("void 0")
            if Date() >= deadline {
                throw SubscriptionError.runtime("调用 \(method) 超时")
            }
        }
        guard pending.ok else {
            let raw = pending.payload.isEmpty ? "未知错误" : pending.payload
            let parsed = HubSiteAccessSignal.parse(message: raw)
            if parsed.needsSiteAccess {
                markSiteAccessIssue(parsed.message)
                throw SubscriptionError.runtime(parsed.message)
            }
            throw SubscriptionError.runtime(raw)
        }
        if pending.payload.isEmpty || pending.payload == "null" { return NSNull() }
        guard let data = pending.payload.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return pending.payload
        }
        return value
    }

    // MARK: - fetch

    private func performFetch(_ raw: [String: Any], forceBrowser: Bool) -> [String: Any] {
        let rawURL = (raw["url"] as? String) ?? ""
        guard var url = URL(string: rawURL) else {
            return failureResponse(url: rawURL, message: "无效 URL")
        }
        if url.scheme == nil, !baseOrigin.isEmpty {
            url = URL(string: baseOrigin + (rawURL.hasPrefix("/") ? rawURL : "/" + rawURL)) ?? url
        }
        let method = ((raw["method"] as? String) ?? "GET").uppercased()
        var headers: [String: String] = [:]
        if let given = raw["headers"] as? [String: Any] {
            for (key, value) in given { headers[key] = "\(value)" }
        }
        let timeoutMs = (raw["timeoutMs"] as? NSNumber)?.doubleValue ?? 15_000
        let timeout = max(5, min(45, timeoutMs / 1000))
        let accept = headers.first(where: { $0.key.lowercased() == "accept" })?.value.lowercased() ?? ""

        // 合并显式 Cookie（字符串 / 对象 / headers.Cookie）与本源持久化 Cookie。
        var explicitHeader = headers.first(where: { $0.key.lowercased() == "cookie" })?.value ?? ""
        if let cookies = raw["cookies"] {
            if let text = cookies as? String, !text.isEmpty {
                explicitHeader = explicitHeader.isEmpty ? text : explicitHeader + "; " + text
            } else if let dict = cookies as? [String: Any] {
                let pairs = dict.compactMap { key, value -> String? in
                    if value is NSNull { return nil }
                    let text = "\(value)"
                    return text.isEmpty ? nil : "\(key)=\(text)"
                }
                if !pairs.isEmpty {
                    let joined = pairs.joined(separator: "; ")
                    explicitHeader = explicitHeader.isEmpty ? joined : explicitHeader + "; " + joined
                }
            }
        }
        let authorized = cookieScope.isAuthorized(url)
        // 与上游 Host 一致：Cookie 只向 manifest.network.origins 授权 origin 收发，未授权 host 即使显式传入也不发送。
        let finalCookie = authorized
            ? HubCookieJar.shared.cookieHeader(sourceID: package.id, url: url, explicit: explicitHeader)
            : ""
        headers = headers.filter { $0.key.lowercased() != "cookie" }

        if forceBrowser {
            var browser = browserFetchSync(url: url, timeout: timeout, responseType: raw["responseType"] as? String)
            if !finalCookie.isEmpty, browser["ok"] as? Bool == true {
                // 浏览器取页结果保持同源 Cookie 边界；仅补出响应结构，不伪造未捕获的 Cookie。
                browser["cookieHeader"] = finalCookie
            }
            return browser
        }

        let host = url.host?.lowercased() ?? ""
        let baseHost = URL(string: baseOrigin)?.host?.lowercased() ?? ""
        let looksHTML = accept.contains("text/html") || accept.isEmpty && method == "GET" && url.pathExtension.isEmpty && !rawURL.contains("rest_route")
        let preferBrowser = finalCookie.isEmpty && networkMode == "browser" && method == "GET" && looksHTML && (host == baseHost || host.hasPrefix("www.") && baseHost.hasSuffix(host.replacingOccurrences(of: "www.", with: "")))
        if preferBrowser {
            let browserResult = browserFetchSync(url: url, timeout: timeout, responseType: raw["responseType"] as? String)
            if browserResult["ok"] as? Bool == true { return browserResult }
            HubLog.write("browserFetch 失败，回退 HTTP host=\(host) err=\(browserResult["error"] as? String ?? "-")")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let defaultUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        var hasUA = false
        for (key, value) in headers {
            if key.lowercased() == "user-agent" { hasUA = true }
            request.setValue(value, forHTTPHeaderField: key)
        }
        if !hasUA {
            let storedUA = authorized ? HubCookieJar.shared.userAgent(sourceID: package.id) : nil
            request.setValue(storedUA ?? defaultUA, forHTTPHeaderField: "User-Agent")
        }
        if !finalCookie.isEmpty {
            request.setValue(finalCookie, forHTTPHeaderField: "Cookie")
        }

        // 二进制请求体 bodyB64 优先于 body，解码后的原始字节上限 256 KiB。
        let bodyLimit = 256 * 1024
        if let b64 = raw["bodyB64"] as? String, !b64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else {
                return failureResponse(url: url.absoluteString, message: "bodyB64 不是合法 Base64")
            }
            guard data.count <= bodyLimit else {
                return failureResponse(url: url.absoluteString, message: "请求体超过 256 KiB 上限")
            }
            request.httpBody = data
        } else if let body = raw["body"] {
            if let text = body as? String {
                guard text.utf8.count <= bodyLimit else {
                    return failureResponse(url: url.absoluteString, message: "请求体超过 256 KiB 上限")
                }
                request.httpBody = text.data(using: .utf8)
            } else if JSONSerialization.isValidJSONObject(body),
                      let data = try? JSONSerialization.data(withJSONObject: body) {
                guard data.count <= bodyLimit else {
                    return failureResponse(url: url.absoluteString, message: "请求体超过 256 KiB 上限")
                }
                request.httpBody = data
                if headers.keys.first(where: { $0.lowercased() == "content-type" }) == nil {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            }
        }

        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = urlSession.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response as? HTTPURLResponse
            box.error = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 3) == .timedOut {
            task.cancel()
            return failureResponse(url: url.absoluteString, message: "timeout")
        }
        if let error = box.error {
            return failureResponse(url: url.absoluteString, message: error.localizedDescription)
        }
        guard let http = box.response else {
            return failureResponse(url: url.absoluteString, message: "no response")
        }
        let data = box.data ?? Data()
        let responseType = raw["responseType"] as? String
        let text = responseType == "base64" ? "" : (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
        var response = Self.buildResponse(url: http.url ?? url, status: http.statusCode, headers: http.allHeaderFields, data: data, text: text, responseType: responseType)
        let captured = HubCookieJar.shared.mergeResponseCookies(sourceID: package.id, requestURL: http.url ?? url, scope: cookieScope, response: http)
        if !captured.cookies.isEmpty {
            var merged = (response["cookies"] as? [String: String]) ?? [:]
            for (name, value) in captured.cookies { merged[name] = value }
            response["cookies"] = merged
        }
        if !captured.cookieHeader.isEmpty {
            response["cookieHeader"] = captured.cookieHeader
        }
        if Self.looksChallenge(status: http.statusCode, text: text) {
            let browserResult = browserFetchSync(url: url, timeout: timeout, responseType: responseType)
            if browserResult["ok"] as? Bool == true, !Self.looksChallenge(status: http.statusCode, text: browserResult["text"] as? String ?? "") {
                return browserResult
            }
            markSiteAccessIssue("该站点需要完成人机验证或登录 Cookie")
        }
        return response
    }

    private func browserFetchSync(url: URL, timeout: TimeInterval, responseType: String?) -> [String: Any] {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: [String: Any]?
        Task { @MainActor in
            do {
                let html = try await MOMBrowserFetcher.shared.loadFreshHTML(url: url, timeout: max(12, min(timeout, 32)))
                let value: [String: Any] = [
                    "ok": true,
                    "status": 200,
                    "url": url.absoluteString,
                    "headers": ["content-type": "text/html; charset=utf-8"],
                    "text": html,
                    "body": html,
                    "bodyBase64": Data(html.utf8).base64EncodedString(),
                    "cookies": [:],
                    "cookieHeader": "",
                ]
                result = hubRuntimeLocked(lock) { value }
            } catch {
                let value: [String: Any] = [
                    "ok": false,
                    "status": 403,
                    "url": url.absoluteString,
                    "headers": [:],
                    "text": "",
                    "body": "",
                    "bodyBase64": "",
                    "cookies": [:],
                    "cookieHeader": "",
                    "error": error.localizedDescription,
                ]
                result = hubRuntimeLocked(lock) { value }
            }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + max(18, timeout + 12)) == .timedOut {
            return failureResponse(url: url.absoluteString, message: "browserFetch timeout")
        }
        lock.lock(); defer { lock.unlock() }
        return result ?? failureResponse(url: url.absoluteString, message: "browserFetch empty")
    }

    private func failureResponse(url: String, message: String) -> [String: Any] {
        return [
            "ok": false,
            "status": 0,
            "url": url,
            "headers": [:],
            "text": "",
            "body": "",
            "bodyBase64": "",
            "cookies": [:],
            "cookieHeader": "",
            "error": message,
        ]
    }

    private static func buildResponse(url: URL, status: Int, headers: [AnyHashable: Any], data: Data, text: String, responseType: String?) -> [String: Any] {
        var normalized: [String: String] = [:]
        for (key, value) in headers {
            let name = String(describing: key)
            let textValue = String(describing: value)
            normalized[name] = textValue
            normalized[name.lowercased()] = textValue
        }
        var cookies: [String: String] = [:]
        let headerStrings = headers.reduce(into: [String: String]()) { partial, item in
            partial[String(describing: item.key)] = String(describing: item.value)
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: headerStrings, for: url) {
            cookies[cookie.name] = cookie.value
        }
        let isBase64 = responseType == "base64"
        return [
            "ok": (200...299).contains(status),
            "status": status,
            "url": url.absoluteString,
            "headers": normalized,
            "text": isBase64 ? "" : text,
            "body": isBase64 ? "" : text,
            "bodyBase64": data.base64EncodedString(),
            "cookies": cookies,
            "cookieHeader": cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "),
        ]
    }

    private static func looksChallenge(status: Int, text: String) -> Bool {
        guard status == 401 || status == 403 || status == 503 || status == 429 else { return false }
        let lower = text.lowercased()
        if status == 401 { return true }
        return lower.contains("just a moment") || lower.contains("cf-chl") || lower.contains("cf-mitigated") || lower.contains("challenge-platform") || lower.contains("cf-chl-bypass") || lower.contains("captcha") || lower.contains("验证")
    }

    private func markSiteAccessIssue(_ reason: String) {
        let sourceID = package.id
        Task { @MainActor in
            HubSiteAccessCenter.shared.markIssue(sourceID: sourceID, reason: reason)
        }
    }

    private static func foundationObject(_ value: JSValue) -> Any? {
        guard let raw = value.toObject() else { return nil }
        return normalizeFoundation(raw)
    }

    private static func normalizeFoundation(_ value: Any) -> Any {
        if value is NSNull { return NSNull() }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict { out[key] = normalizeFoundation(item) }
            return out
        }
        if let array = value as? [Any] {
            return array.map { normalizeFoundation($0) }
        }
        return value
    }
}

private func hubRuntimeLocked<T>(_ lock: NSLock, _ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
}

enum HubLog {
    static func write(_ message: String) {
        print("[hub] \(message)")
    }
}