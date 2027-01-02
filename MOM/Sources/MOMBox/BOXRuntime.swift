import Foundation
import MOMSecurity
import JavaScriptCore
import CryptoKit
import Security
import Compression
#if canImport(CommonCrypto)
import CommonCrypto
#endif

// MARK: - WeBox 0.2.4 官方 JS 运行时宿主（JavaScriptCore）

/// 宿主原生桥：同步处理官方 runtime/widget 发来的 method 调用。
private final class BOXNativeBridge {
    let moduleID: String
    let storagePrefix: String
    private let session: URLSession
    private var chains: [String: [String: Any]] = [:]
    private var binaries: [String: Data] = [:]
    private var binaryCounter = 0
    private var cacheGeneration = 1
    private(set) var cancelled = false

    init(moduleID: String) {
        self.moduleID = moduleID
        self.storagePrefix = "mom.box.runtime.\(moduleID)."
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 65
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        self.session = URLSession(configuration: configuration)
    }

    func markCancelled() { cancelled = true }

    func handle(method: String, params: [String: Any]) -> Any {
        switch method {
        case "runtime.capabilities":
            return [
                "protocol": "0.0.9",
                "memoryHls": true,
                "mediaProcessor": true,
                "livePlaylist": true,
                "binary": true,
                "compute": false,
                "browserSession": false,
                "browserInteractive": false,
                "browserMedia": false,
                "browserTap": false,
                "browserHeaders": false,
                "browserHtmlCheck": false,
                "browserFailureDetails": false,
                "dom": false,
                "domBlobImages": false,
                "cencDash": false,
                "cencMp4": false,
                "imageDecoder": true,
                "language": "zh-CN"
            ]
        case "url.resolve":
            let raw = string(params["url"])
            let base = string(params["base"])
            if let baseURL = URL(string: base), let url = URL(string: raw, relativeTo: baseURL) {
                return url.absoluteURL.absoluteString
            }
            return URL(string: raw)?.absoluteString ?? raw
        case "url.origin":
            guard let url = URL(string: string(params["url"])), let scheme = url.scheme?.lowercased(), let host = url.host else { return "" }
            var origin = "\(scheme)://\(host)"
            if let port = url.port { origin += ":\(port)" }
            return origin
        case "url.validate":
            return validateURL(params)
        case "image.validateIcon":
            return true
        case "image.validateData":
            let value = string(params["value"])
            guard value.lowercased().hasPrefix("data:image/"), value.utf8.count <= 4 * 1024 * 1024 + 128 else {
                return ["error": "内嵌图片格式无效或超过 4 MB"]
            }
            return true
        case "native.cache.generation":
            return cacheGeneration
        case "native.cache.seconds":
            return number(params["seconds"])
        case "native.cancelled":
            return cancelled
        case "native.catalog.progress":
            return true
        case "native.chain.clear":
            chains.removeAll()
            return true
        case "native.chain.get":
            return chains[string(params["key"])] ?? [:]
        case "native.chain.put":
            let key = string(params["key"])
            let page = Int(number(params["page"]))
            if bool(params["reset"]) { chains[key] = [:] }
            var map = chains[key] ?? [:]
            if let cursor = params["cursor"], !(cursor is NSNull) {
                map[String(page)] = cursor
            } else {
                map[String(page)] = NSNull()
            }
            chains[key] = map
            return true
        case "native.store.get", "storage.getItem", "native.session.get":
            let key = storageKey(method: method, params: params)
            if let value = UserDefaults.standard.object(forKey: key) { return value }
            return NSNull()
        case "native.store.set", "storage.setItem", "native.session.set":
            let key = storageKey(method: method, params: params)
            let value = params["value"]
            if value is NSNull || value == nil {
                UserDefaults.standard.set("", forKey: key)
            } else if let text = value as? String {
                UserDefaults.standard.set(text, forKey: key)
            } else if let data = try? JSONSerialization.data(withJSONObject: value!, options: [.fragmentsAllowed]), let text = String(data: data, encoding: .utf8) {
                UserDefaults.standard.set(text, forKey: key)
            } else {
                UserDefaults.standard.set(String(describing: value!), forKey: key)
            }
            return true
        case "native.store.remove", "storage.removeItem", "native.session.remove":
            UserDefaults.standard.removeObject(forKey: storageKey(method: method, params: params))
            return true
        case "storage.clear":
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(storagePrefix) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return true
        case "storage.keys":
            let result = UserDefaults.standard.dictionaryRepresentation().keys
                .filter { $0.hasPrefix(storagePrefix) }
                .map { String($0.dropFirst(storagePrefix.count)) }
            return result
        case "sharedCache.getItem":
            return UserDefaults.standard.object(forKey: "mom.box.shared.\(string(params["key"]))") ?? NSNull()
        case "sharedCache.setItem":
            UserDefaults.standard.set(params["value"] as? String ?? "", forKey: "mom.box.shared.\(string(params["key"]))")
            return true
        case "sharedCache.removeItem":
            UserDefaults.standard.removeObject(forKey: "mom.box.shared.\(string(params["key"]))")
            return true
        case "sharedCache.keys":
            let prefix = "mom.box.shared."
            return UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        case "request":
            return performHTTP(params)
        case "crypto.random":
            return randomBytes(params)
        case "crypto.encode":
            return cryptoEncode(params)
        case "crypto.hash":
            return cryptoHash(params)
        case "crypto.hmac":
            return cryptoHMAC(params)
        case "crypto.aes":
            return cryptoAES(params)
        case "crypto.gzip":
            return cryptoGzip(params)
        case "crypto.rsa":
            return cryptoRSA(params)
        case "binary.size":
            let data = binaries[string(params["handle"])] ?? Data()
            return data.count
        case "binary.read":
            guard let data = binaries[string(params["handle"])] else { return "" }
            let offset = max(0, Int(number(params["offset"])))
            let length = max(0, Int(number(params["length"])))
            let start = min(offset, data.count)
            let end = min(data.count, start + length)
            return data.subdata(in: start..<end).base64EncodedString()
        case "binary.slice":
            let source = binaries[string(params["handle"])] ?? Data()
            let offset = max(0, Int(number(params["offset"])))
            let start = min(offset, source.count)
            let end = params["length"] == nil ? source.count : min(source.count, start + max(0, Int(number(params["length"]))))
            let slice = source.subdata(in: start..<end)
            return storeBinary(slice)
        case "binary.write":
            guard let handle = params["handle"] as? String, let raw = Data(base64Encoded: string(params["data"])) else { return false }
            var data = binaries[handle] ?? Data()
            let offset = max(0, Int(number(params["offset"])))
            if offset > data.count { data.append(Data(count: offset - data.count)) }
            data.replaceSubrange(offset..<min(data.count, offset + raw.count), with: raw)
            binaries[handle] = data
            return true
        case "binary.patch":
            guard let handle = params["handle"] as? String, let patches = params["patches"] as? [[String: Any]] else { return false }
            var data = binaries[handle] ?? Data()
            for patch in patches {
                guard let raw = Data(base64Encoded: string(patch["data"])) else { continue }
                let offset = max(0, Int(number(patch["offset"])))
                if offset > data.count { data.append(Data(count: offset - data.count)) }
                data.replaceSubrange(offset..<min(data.count, offset + raw.count), with: raw)
            }
            binaries[handle] = data
            return true
        case "binary.concat":
            var result = Data()
            if let handles = params["handles"] as? [String] {
                for handle in handles { result.append(binaries[handle] ?? Data()) }
            }
            return storeBinary(result)
        case "i18n":
            return string(params["value"])
        case "compute":
            return ["error": "当前宿主未启用 compute"]
        case "browser", "dom", "dom.userAgent":
            return ["error": "当前 BOX 宿主未启用网页会话/DOM"]
        default:
            return ["error": "未实现的宿主方法: \(method)"]
        }
    }

    // MARK: 工具

    private func storageKey(method: String, params: [String: Any]) -> String {
        let key = string(params["key"])
        if method == "native.session.get" || method == "native.session.set" || method == "native.session.remove" {
            return storagePrefix + "session." + key
        }
        return storagePrefix + key
    }

    private func storeBinary(_ data: Data) -> String {
        binaryCounter += 1
        let handle = "b\(binaryCounter)"
        binaries[handle] = data
        return handle
    }

    private func validateURL(_ params: [String: Any]) -> Any {
        var raw = string(params["url"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 8192, raw.rangeOfCharacter(from: .controlCharacters) == nil,
              !raw.contains("\\"), let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
              scheme == "http" || scheme == "https" else {
            return ["error": "URL 无效"]
        }
        if components.user != nil || components.password != nil { return ["error": "URL 不能内嵌账号密码"] }
        let allowHttp = params["allowHttp"] == nil ? true : bool(params["allowHttp"])
        if !allowHttp && scheme != "https" { return ["error": "该插件只允许 HTTPS"] }
        if raw.hasPrefix("http://") && allowHttp == false { raw = "https://" + raw.dropFirst(7) }
        return components.url?.absoluteString ?? raw
    }

    private func performHTTP(_ request: [String: Any]) -> [String: Any] {
        var urlString = string(request["url"])
        urlString = appendQuery(urlString, query: request["params"])
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return ["statusCode": 0, "url": urlString, "headers": [String: String](), "data": "", "error": "URL 无效"]
        }
        if bool(request["httpsOnly"]) && scheme != "https" {
            return ["statusCode": 0, "url": urlString, "headers": [String: String](), "data": "", "error": "该插件只允许 HTTPS"]
        }
        var urlRequest = URLRequest(url: url)
        let method = string(request["method"]).isEmpty ? "GET" : string(request["method"]).uppercased()
        urlRequest.httpMethod = method
        let timeout = max(1.0, min(60.0, request["timeout"] == nil ? 18.0 : number(request["timeout"])))
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        if let headers = request["headers"] as? [String: Any] {
            for (key, value) in headers {
                if let text = value as? String { urlRequest.setValue(text, forHTTPHeaderField: key) }
            }
        }
        if let data = request["data"] as? String {
            urlRequest.httpBody = data.data(using: .utf8)
        } else if let base64 = request["bodyBase64"] as? String {
            urlRequest.httpBody = Data(base64Encoded: base64)
        }
        let maxBytes = max(65536, min(16 * 1024 * 1024, Int(request["maxResponseBytes"] == nil ? 4 * 1024 * 1024 : number(request["maxResponseBytes"]))))

        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var data: Data?
            var response: HTTPURLResponse?
            var error: Error?
        }
        let box = Box()
        let task = session.dataTask(with: urlRequest) { data, response, error in
            box.data = data
            box.response = response as? HTTPURLResponse
            box.error = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 2.0) == .timedOut {
            task.cancel()
            return ["statusCode": 0, "url": urlString, "headers": [String: String](), "data": "", "error": "HTTP 请求超时"]
        }
        if let error = box.error {
            return ["statusCode": 0, "url": urlString, "headers": [String: String](), "data": "", "error": error.localizedDescription]
        }
        let body = box.data ?? Data()
        if body.count > maxBytes {
            return ["statusCode": 413, "url": urlString, "headers": [String: String](), "data": "", "error": "响应超过大小上限 \(maxBytes) 字节"]
        }
        var headerMap: [String: String] = [:]
        if let http = box.response {
            for (key, value) in http.allHeaderFields {
                headerMap[String(describing: key)] = String(describing: value)
            }
        }
        let contentType = headerMap.first { $0.key.lowercased() == "content-type" }?.value.lowercased() ?? ""
        let dataString: String
        if bool(request["base64Data"]) {
            dataString = body.base64EncodedString()
        } else {
            dataString = decodeText(body, contentType: contentType)
        }
        return [
            "statusCode": box.response?.statusCode ?? (body.isEmpty ? 0 : 200),
            "url": box.response?.url?.absoluteString ?? urlString,
            "headers": headerMap,
            "data": dataString,
            "size": body.count
        ]
    }

    private func cryptoGzip(_ params: [String: Any]) -> Any {
        let text = string(params["text"])
        guard !text.isEmpty, let raw = text.data(using: .utf8), raw.count <= 4 * 1024 * 1024 else {
            return ["error": "压缩内容为空或超过 4 MB"]
        }
        let capacity = raw.count + raw.count / 100 + 128
        var output = [UInt8](repeating: 0, count: capacity)
        let written = compression_encode_buffer(&output, capacity, [UInt8](raw), raw.count, nil, COMPRESSION_ZLIB)
        guard written > 0 else { return ["error": "gzip 压缩失败"] }
        return Data(output.prefix(written)).base64EncodedString()
    }

    /// WeBox 的 JSEncrypt 兼容层通过 crypto.rsa 做 PKCS#1 v1.5 加解密；
    /// 支持 PEM（PUBLIC/PRIVATE KEY）或裸 DER 的 RSA 公钥/私钥。
    private func cryptoRSA(_ params: [String: Any]) -> Any {
        let keyString = string(params["key"])
        let text = string(params["text"])
        let decrypt = bool(params["decrypt"])
        let inputData = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) ?? text.data(using: .utf8) ?? Data()
        guard !keyString.isEmpty, !inputData.isEmpty else { return ["error": "RSA 参数无效"] }
        var pem = keyString
        let privateKey = pem.contains("PRIVATE KEY")
        if let begin = pem.range(of: "-----BEGIN "), let end = pem.range(of: "-----END "), begin.upperBound < end.lowerBound {
            var body = String(pem[begin.upperBound..<end.lowerBound])
            if let newline = body.firstIndex(of: "\n") { body = String(body[body.index(after: newline)...]) }
            pem = body.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        } else {
            pem = pem.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        }
        guard let der = Data(base64Encoded: pem, options: [.ignoreUnknownCharacters]), !der.isEmpty else {
            return ["error": "RSA 密钥不是有效 PEM"]
        }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: privateKey ? kSecAttrKeyClassPrivate : kSecAttrKeyClassPublic
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            return ["error": "RSA 密钥解析失败"]
        }
        let algorithm = SecKeyAlgorithm.rsaEncryptionPKCS1
        let output = decrypt
            ? SecKeyCreateDecryptedData(key, algorithm, inputData as CFData, &error)
            : SecKeyCreateEncryptedData(key, algorithm, inputData as CFData, &error)
        if let output {
            return (output as Data).base64EncodedString()
        }
        return ["error": decrypt ? "RSA 解密失败" : "RSA 加密失败"]
    }

    private func decodeText(_ data: Data, contentType: String) -> String {
        guard !data.isEmpty else { return "" }
        if contentType.contains("gbk") || contentType.contains("gb2312") || contentType.contains("gb18030") {
            let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            if let text = String(data: data, encoding: String.Encoding(rawValue: encoding)) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private func appendQuery(_ url: String, query: Any?) -> String {
        guard let query = query as? [String: Any], !query.isEmpty else { return url }
        var pairs: [String] = []
        for (key, value) in query {
            if value is NSNull { continue }
            let items: [Any] = (value as? [Any]) ?? [value]
            for item in items where !(item is NSNull) {
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
                let encodedValue = String(describing: item).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                pairs.append("\(encodedKey)=\(encodedValue)")
            }
        }
        guard !pairs.isEmpty else { return url }
        let separator = url.contains("?") ? "&" : "?"
        return url + separator + pairs.joined(separator: "&")
    }

    // MARK: crypto

    private func randomBytes(_ params: [String: Any]) -> [Int] {
        let count = max(1, min(65536, Int(number(params["size"]))))
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return bytes.map { Int($0) }
    }

    private func decodeCryptoData(_ text: String, encoding: String) -> Data? {
        let lower = encoding.lowercased()
        if lower == "base64" { return Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) }
        if lower == "hex" { return hexToData(text) }
        if lower == "latin1" || lower == "binary" { return text.data(using: .isoLatin1) }
        return text.data(using: .utf8)
    }

    private func encodeCryptoData(_ data: Data, encoding: String) -> String {
        let lower = encoding.lowercased()
        if lower == "base64" { return data.base64EncodedString() }
        if lower == "hex" { return hexHex(data) }
        if lower == "latin1" || lower == "binary" { return String(data: data, encoding: .isoLatin1) ?? "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func cryptoEncode(_ params: [String: Any]) -> String {
        let text = string(params["text"])
        let from = string(params["from"]).isEmpty ? "utf8" : string(params["from"]).lowercased()
        let to = string(params["to"]).isEmpty ? "base64" : string(params["to"]).lowercased()
        guard let data = decodeCryptoData(text, encoding: from) else { return "" }
        return encodeCryptoData(data, encoding: to)
    }

    private func cryptoHash(_ params: [String: Any]) -> String {
        let algorithm = (string(params["algorithm"]).isEmpty ? "MD5" : string(params["algorithm"])).uppercased()
        let data = (string(params["text"])).data(using: .utf8) ?? Data()
        if algorithm == "MD5" {
            return hexHex(Data(Insecure.MD5.hash(data: data)))
        }
        #if canImport(CommonCrypto)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
        let length: Int
        switch algorithm {
        case "SHA1", "SHA-1": CC_SHA1(data.withUnsafeBytes { $0.baseAddress }, CC_LONG(data.count), &digest); length = Int(CC_SHA1_DIGEST_LENGTH)
        case "SHA256", "SHA-256": CC_SHA256(data.withUnsafeBytes { $0.baseAddress }, CC_LONG(data.count), &digest); length = Int(CC_SHA256_DIGEST_LENGTH)
        case "SHA384", "SHA-384": CC_SHA384(data.withUnsafeBytes { $0.baseAddress }, CC_LONG(data.count), &digest); length = Int(CC_SHA384_DIGEST_LENGTH)
        case "SHA512", "SHA-512": CC_SHA512(data.withUnsafeBytes { $0.baseAddress }, CC_LONG(data.count), &digest); length = Int(CC_SHA512_DIGEST_LENGTH)
        default: return ""
        }
        return hexHex(Data(digest.prefix(length)))
        #else
        return ""
        #endif
    }

    private func cryptoHMAC(_ params: [String: Any]) -> String {
        let algorithm = (string(params["algorithm"]).isEmpty ? "SHA256" : string(params["algorithm"])).uppercased()
        let data = (string(params["text"])).data(using: .utf8) ?? Data()
        let key = (string(params["key"])).data(using: .utf8) ?? Data()
        if algorithm == "MD5" {
            return hmacMD5(key: key, data: data)
        }
        #if canImport(CommonCrypto)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
        let ccAlgorithm: CCHmacAlgorithm
        let length: Int
        switch algorithm {
        case "SHA1", "SHA-1": ccAlgorithm = CCHmacAlgorithm(kCCHmacAlgSHA1); length = Int(CC_SHA1_DIGEST_LENGTH)
        case "SHA384", "SHA-384": ccAlgorithm = CCHmacAlgorithm(kCCHmacAlgSHA384); length = Int(CC_SHA384_DIGEST_LENGTH)
        case "SHA512", "SHA-512": ccAlgorithm = CCHmacAlgorithm(kCCHmacAlgSHA512); length = Int(CC_SHA512_DIGEST_LENGTH)
        default: ccAlgorithm = CCHmacAlgorithm(kCCHmacAlgSHA256); length = Int(CC_SHA256_DIGEST_LENGTH)
        }
        CCHmac(ccAlgorithm, key.withUnsafeBytes { $0.baseAddress }, key.count, data.withUnsafeBytes { $0.baseAddress }, data.count, &digest)
        return hexHex(Data(digest.prefix(length)))
        #else
        return ""
        #endif
    }

    /// WeBox 老插件偶发使用 HMAC-MD5 做签名；CryptoKit 不直接提供 HMAC-MD5，按 RFC 2104 组合 Insecure.MD5。
    private func hmacMD5(key: Data, data: Data) -> String {
        var normalized = [UInt8](key)
        if normalized.count > 64 {
            normalized = Array(Insecure.MD5.hash(data: Data(normalized)))
        }
        normalized.append(contentsOf: [UInt8](repeating: 0, count: 64 - normalized.count))
        let ipad = Data(normalized.map { $0 ^ 0x36 })
        let opad = Data(normalized.map { $0 ^ 0x5c })
        let inner = Data(Insecure.MD5.hash(data: ipad + data))
        let outer = Data(Insecure.MD5.hash(data: opad + inner))
        return hexHex(outer)
    }

    private func cryptoAES(_ params: [String: Any]) -> String {
        let text = string(params["text"])
        let keyText = string(params["key"])
        let ivText = string(params["iv"])
        let decrypt = bool(params["decrypt"])
        let inputEncoding = string(params["inputEncoding"]).isEmpty ? "hex" : string(params["inputEncoding"])
        let keyEncoding = string(params["keyEncoding"]).isEmpty ? inputEncoding : string(params["keyEncoding"])
        let ivEncoding = string(params["ivEncoding"]).isEmpty ? inputEncoding : string(params["ivEncoding"])
        let outputEncoding = string(params["outputEncoding"]).isEmpty ? "utf8" : string(params["outputEncoding"])
        let mode = string(params["mode"]).isEmpty ? "CBC" : string(params["mode"]).uppercased()
        guard let input = decodeCryptoData(text, encoding: inputEncoding),
              let key = decodeCryptoData(keyText, encoding: keyEncoding),
              let ivData = decodeCryptoData(ivText, encoding: ivEncoding), ivData.count >= 16 else {
            return ""
        }
        // CryptoJS 传入的 key/iv 通常按 hex/base64 编码；密钥非法时回退为 UTF-8 文本。
        let finalKey = key.count == 16 || key.count == 24 || key.count == 32 ? key : (keyText.data(using: .utf8) ?? key)
        guard finalKey.count == 16 || finalKey.count == 24 || finalKey.count == 32 else { return "" }
        #if canImport(CommonCrypto)
        let operation = CCOperation(decrypt ? kCCDecrypt : kCCEncrypt)
        let options = mode == "ECB" ? CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding) : CCOptions(kCCOptionPKCS7Padding)
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            let outPtr = outBytes.bindMemory(to: UInt8.self).baseAddress
            return input.withUnsafeBytes { inBytes -> CCCryptorStatus in
                finalKey.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                    ivData.withUnsafeBytes { ivBytes -> CCCryptorStatus in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), options,
                                keyBytes.baseAddress, finalKey.count,
                                mode == "ECB" ? nil : ivBytes.baseAddress,
                                inBytes.baseAddress, input.count,
                                outPtr, outputCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return "" }
        output.removeSubrange(moved..<output.count)
        return encodeCryptoData(output, encoding: outputEncoding)
        #else
        return ""
        #endif
    }

    private func hexToData(_ text: String) -> Data? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    private func hexHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private func string(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private func number(_ value: Any?) -> Double {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String, let parsed = Double(text) { return parsed }
        return 0
    }

    private func bool(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return text == "true" || text == "1" }
        return false
    }
}

// MARK: - Runtime

public final class BOXRuntime: @unchecked Sendable {
    public let module: BOXInstalledModule
    private let queue: DispatchQueue
    private var context: JSContext?
    private var bridge: BOXNativeBridge?
    private var source: String
    private var cryptoSource: String
    private var loaded = false

    public init(module: BOXInstalledModule, source: String) throws {
        self.module = module
        self.source = source
        self.queue = DispatchQueue(label: "mom.box.runtime.\(module.id)", qos: .userInitiated)
        self.cryptoSource = Self.resourceText("cryptojs", "js") ?? ""
        self.bridge = BOXNativeBridge(moduleID: module.id)
        try setupContext()
    }

    deinit {
        bridge?.markCancelled()
    }

    /// 供导入流程在不下载网络资源的情况下校验脚本并读取 manifest。
    public static func inspect(source: String, moduleID: String) throws -> BOXModuleManifest {
        let temp = BOXInstalledModule(
            manifest: BOXModuleManifest(id: moduleID, title: moduleID, version: "0", apiVersion: "1.0"),
            fileName: "inspect.js", subscriptionID: "inspect", sourceURL: ""
        )
        let runtime = try BOXRuntime(module: temp, source: source)
        return try runtime.manifest()
    }

    private static func resourceText(_ name: String, _ ext: String) -> String? {
        // 正式包通过资源保险库读取改名+加密+JS 混淆后的运行时脚本；开发态回退旧资源布局。
        guard let data = BOXDecryptor.resourceData(name, ext) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func setupContext() throws {
        guard let runtimeSource = Self.resourceText("webox", "js"),
              let widgetSource = Self.resourceText("widget", "js"),
              let cheerioSource = Self.resourceText("cheerio", "js"),
              let cryptoSource = Self.resourceText("cryptojs", "js") else {
            throw BOXError.runtime("缺少 BOXRuntime 资源（webox/widget/cheerio/cryptojs）")
        }
        self.cryptoSource = cryptoSource
        guard let ctx = JSContext() else { throw BOXError.runtime("JavaScriptCore 初始化失败") }
        ctx.exceptionHandler = { _, value in
            if let text = value?.toString(), !text.isEmpty { BOXLog.write("JS exception: \(text)") }
        }
        self.context = ctx
        let bridge = self.bridge ?? BOXNativeBridge(moduleID: module.id)
        self.bridge = bridge
        weak let weakContext = ctx
        let nativeSync: @convention(block) (NSString) -> NSString = { json in
            let payload = String(describing: json)
            return NSString(string: BOXRuntime.nativeCallJSON(payload, bridge: bridge))
        }
        let nativeAsync: @convention(block) (NSString) -> JSValue = { json in
            guard let ctx = weakContext else { return JSValue(undefinedIn: nil)! }
            let payload = BOXRuntime.nativeCallJSON(String(describing: json), bridge: bridge)
            let resolver = ctx.evaluateScript("(function(v){return Promise.resolve(v);})")
            return resolver?.call(withArguments: [payload]) ?? JSValue(undefinedIn: ctx)!
        }
        let nativeLog: @convention(block) (NSString) -> Void = { text in
            BOXLog.write(String(describing: text))
        }
        let cryptoResource: @convention(block) (NSString) -> NSString = { [weak self] _ in
            NSString(string: self?.cryptoSource ?? "")
        }
        ctx.setObject(nativeSync, forKeyedSubscript: "__nativeSync" as NSString)
        ctx.setObject(nativeAsync, forKeyedSubscript: "__nativeAsync" as NSString)
        ctx.setObject(nativeLog, forKeyedSubscript: "__nativeLog" as NSString)
        ctx.setObject(cryptoResource, forKeyedSubscript: "__nativeCryptoResource" as NSString)
        // 兼容旧 shim 桥名。
        ctx.setObject(nativeSync, forKeyedSubscript: "__wbx_http" as NSString)
        ctx.setObject(nativeLog, forKeyedSubscript: "__wbx_log" as NSString)

        _ = ctx.evaluateScript(cheerioSource)
        _ = ctx.evaluateScript(widgetSource)
        _ = ctx.evaluateScript(runtimeSource)
        if let exception = ctx.exception {
            ctx.exception = nil
            throw BOXError.runtime("官方 runtime 初始化失败：\(exception.toString() ?? "")")
        }
        let settings: [String: Any] = BOXSettingsStore.load(moduleID: module.id)
        ctx.setObject(settings, forKeyedSubscript: "__wbx_host_settings" as NSString)
        _ = ctx.evaluateScript("__wbSetSettings(JSON.stringify(__wbx_host_settings));")
        _ = ctx.evaluateScript(source, withSourceURL: URL(string: "box://\(module.id)/source.js"))
        if let exception = ctx.exception {
            ctx.exception = nil
            throw BOXError.invalidManifest("脚本装载失败：\(exception.toString() ?? "")")
        }
        let hasSource = ctx.evaluateScript("(typeof __wbHasSource==='function' && __wbHasSource()) || (typeof WidgetMetadata==='object' && WidgetMetadata!==null && Array.isArray(WidgetMetadata.modules))")
        guard hasSource?.toBool() == true else {
            throw BOXError.invalidManifest("脚本未调用 WeBox.define 注册内容源")
        }
        loaded = true
    }

    private static func nativeCallJSON(_ payload: String, bridge: BOXNativeBridge) -> String {
        guard let data = payload.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "{\"error\":\"native call 参数无效\"}"
        }
        let method = request["method"] as? String ?? ""
        let params = request["params"] as? [String: Any] ?? [:]
        let result = bridge.handle(method: method, params: params)
        guard JSONSerialization.isValidJSONObject(result) || result is String || result is NSNumber || result is Bool || result is NSNull else {
            return "{}"
        }
        guard let out = try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed]),
              let text = String(data: out, encoding: .utf8) else { return "{}" }
        return text
    }

    public func manifest() throws -> BOXModuleManifest {
        guard let ctx = context else { throw BOXError.runtime("运行时未初始化") }
        guard let raw = ctx.evaluateScript("__wbMetadata()")?.toString(),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BOXError.invalidManifest("无法读取 WeBox 清单")
        }
        let id = dict["id"] as? String ?? module.id
        let title = dict["title"] as? String ?? id
        let version = dict["version"] as? String ?? "0"
        let api = dict["nativeApi"] as? String ?? "1.0"
        let requires = dict["requires"] as? [String] ?? []
        let category = dict["sourceCategory"] as? String ?? "js"
        let icon = dict["icon"] as? String
        let allowHttp = dict["allowHttp"] as? Bool
        let supportsLogin = dict["supportsLogin"] as? Bool
        let hasSearch = (dict["search"] as? [String: Any]) != nil
        return BOXModuleManifest(id: id, title: title, version: version, apiVersion: api, requires: requires, category: category, icon: icon, allowHttp: allowHttp, hasSearch: hasSearch, supportsLogin: supportsLogin)
    }

    // MARK: 对外调用

    public func filters() async throws -> Any {
        try await call(function: "__wbx_momo_filters", input: [:], timeout: 30)
    }

    public func list(cursor: String?, filters: [String: Any], refresh: Bool = false) async throws -> Any {
        var input: [String: Any] = ["filters": filters, "refresh": refresh]
        if let cursor { input["cursor"] = cursor }
        return try await call(function: "__wbx_momo_list", input: input, timeout: 45)
    }

    public func search(query: String, cursor: String?, filters: [String: Any]) async throws -> Any {
        var input: [String: Any] = ["filters": filters, "query": query]
        if let cursor { input["cursor"] = cursor }
        return try await call(function: "__wbx_momo_search", input: input, timeout: 45)
    }

    public func detail(id: String) async throws -> Any {
        try await call(function: "__wbx_momo_detail", input: ["id": id], timeout: 35)
    }

    public func play(contentId: String, groupId: String, episodeId: String, refresh: Bool = false) async throws -> Any {
        try await call(function: "__wbx_momo_play", input: ["contentId": contentId, "groupId": groupId, "episodeId": episodeId, "purpose": "playback", "refresh": refresh], timeout: 35)
    }

    public func call(function: String, input: [String: Any], timeout: TimeInterval = 30) async throws -> Any {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: BOXError.runtime("运行时已释放"))
                    return
                }
                do {
                    let value = try self.callSync(function: function, input: input, timeout: timeout)
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func callSync(function: String, input: [String: Any], timeout: TimeInterval) throws -> Any {
        guard loaded, let ctx = context else { throw BOXError.runtime("运行时未加载") }
        guard let inputData = try? JSONSerialization.data(withJSONObject: input, options: []) else { throw BOXError.invalidSource("调用参数不是有效 JSON") }
        let inputJSON = String(data: inputData, encoding: .utf8) ?? "{}"
        let functionLiteral = Self.jsStringLiteral(function)
        let inputLiteral = Self.jsStringLiteral(inputJSON)
        let script = "(function(){var fn=globalThis[\(functionLiteral)];if(typeof fn!=='function')return Promise.reject(new Error('未实现方法: \(function)'));var a=JSON.parse(\(inputLiteral));return fn(a);})()"
        let promise = ctx.evaluateScript(script, withSourceURL: URL(string: "box://\(module.id)/call.js"))
        if let exception = ctx.exception {
            ctx.exception = nil
            throw BOXError.runtime(exception.toString() ?? "BOXRuntime 调用异常")
        }
        guard let promise, !promise.isUndefined, !promise.isNull else {
            throw BOXError.runtime("BOXRuntime 未返回 Promise")
        }
        return try waitForPromise(promise, context: ctx, timeout: timeout)
    }

    private func waitForPromise(_ promise: JSValue, context: JSContext, timeout: TimeInterval) throws -> Any {
        final class SettledBox: @unchecked Sendable {
            var value: Any?
            var error: String?
            var done = false
        }
        let box = SettledBox()
        context.setObject(promise, forKeyedSubscript: "__wbx_pending" as NSString)
        let settle: @convention(block) (JSValue, JSValue) -> Void = { value, error in
            if box.done { return }
            box.done = true
            if !error.isUndefined && !error.isNull {
                let message = error.objectForKeyedSubscript("message")?.toString() ?? error.toString() ?? "插件执行失败"
                box.error = message
                return
            }
            if value.isUndefined {
                box.value = [String: Any]()
            } else if value.isNull {
                box.value = [String: Any]()
            } else if let object = value.toObject() {
                box.value = object
            } else {
                box.value = value.toString() ?? ""
            }
        }
        context.setObject(settle, forKeyedSubscript: "__wbx_settle" as NSString)
        _ = context.evaluateScript("""
        (function(settle){
          var p = __wbx_pending;
          if (!p || typeof p.then !== 'function') { settle(null, {message:'插件未返回 Promise'}); return; }
          p.then(function(v){ settle(v, null); }, function(e){ settle(null, e); });
        })(__wbx_settle)
        """)
        let deadline = Date().addingTimeInterval(timeout)
        while !box.done && Date() < deadline {
            _ = context.evaluateScript("void 0")
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        if !box.done { throw BOXError.runtime("BOX 调用超时（\(Int(timeout))s）") }
        if let error = box.error { throw BOXError.runtime(error) }
        return box.value ?? [String: Any]()
    }

    private static func jsStringLiteral(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: []),
              let wrapped = String(data: data, encoding: .utf8), wrapped.count >= 2 else { return "\"\"" }
        return String(wrapped.dropFirst().dropLast())
    }
}

public enum BOXLog {
    public static func write(_ message: String) {
        // 轻量日志，避免生产环境刷屏。
        #if DEBUG
        NSLog("[BOX] %@", message)
        #endif
    }
}

public enum BOXSettingsStore {
    public static func load(moduleID: String) -> [String: Any] {
        guard let data = UserDefaults.standard.data(forKey: "mom.box.settings.\(moduleID)"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    public static func save(_ settings: [String: Any], moduleID: String) {
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: []) {
            UserDefaults.standard.set(data, forKey: "mom.box.settings.\(moduleID)")
        }
    }
}