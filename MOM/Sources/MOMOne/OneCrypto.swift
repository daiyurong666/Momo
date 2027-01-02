import Foundation
import CommonCrypto
import CryptoKit

// MARK: - 签名与 AES 上下文
/// 默认参数来自实网抓包与二进制核对；远端配置里的 crypto 字段可以覆盖。
struct OneCryptoContext {
    var signKey: String
    var aesKey: Data
    var aesIV: Data

    static let builtin = OneCryptoContext(
        signKey: "m4n2hjPeYWkD6tFpqKF^3HO^h24P@idT",
        aesKey: Data("l*bv%Ziq000Biaog".utf8),
        aesIV: Data("8597506002939249".utf8)
    )

    init(signKey: String, aesKey: Data, aesIV: Data) {
        self.signKey = signKey
        self.aesKey = aesKey
        self.aesIV = aesIV
    }

    init(config: OneEffectiveConfig) {
        var result = OneCryptoContext.builtin
        if let key = config.crypto?.signKey, !key.isEmpty {
            result.signKey = key
        }
        if let key = config.crypto?.cbcKey, let data = Self.keyData(key), data.count == 16 {
            result.aesKey = data
        }
        if let iv = config.crypto?.cbcIV, let data = Self.keyData(iv), data.count == 16 {
            result.aesIV = data
        }
        self = result
    }

    private static func keyData(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 32,
           trimmed.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }) {
            var data = Data()
            var index = trimmed.startIndex
            while index < trimmed.endIndex {
                let next = trimmed.index(index, offsetBy: 2)
                guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
                data.append(byte)
                index = next
            }
            return data
        }
        return Data(trimmed.utf8)
    }
}

// MARK: - 请求签名与 AES-128-CBC
enum OneCrypto {
    static let signKey = OneCryptoContext.builtin.signKey
    static let aesKey = OneCryptoContext.builtin.aesKey
    static let aesIV = OneCryptoContext.builtin.aesIV

    // MARK: 签名

    static func sign(
        platform: String,
        timestamp: String,
        userKey: String,
        uuid: String,
        context: OneCryptoContext = .builtin
    ) -> String {
        let core = "0.0.0.0." + platform + "." + timestamp + "." + userKey + "." + uuid
        let first = md5Hex(core)
        return md5Hex(first + context.signKey)
    }

    static func md5Hex(_ value: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: AES

    static func encrypt(_ data: Data, context: OneCryptoContext = .builtin) throws -> Data {
        try aes(data, operation: CCOperation(kCCEncrypt), context: context)
    }

    static func decrypt(_ data: Data, context: OneCryptoContext = .builtin) throws -> Data {
        try aes(data, operation: CCOperation(kCCDecrypt), context: context)
    }

    private static func aes(
        _ data: Data,
        operation: CCOperation,
        context: OneCryptoContext
    ) throws -> Data {
        guard !data.isEmpty else { throw OneError.crypto("空数据") }
        guard context.aesKey.count == kCCKeySizeAES128 else {
            throw OneError.crypto("AES key 必须是 16 字节")
        }
        guard context.aesIV.count == kCCBlockSizeAES128 else {
            throw OneError.crypto("AES IV 必须是 16 字节")
        }

        var output = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outputBuffer in
            data.withUnsafeBytes { inputBuffer in
                context.aesKey.withUnsafeBytes { keyBuffer in
                    context.aesIV.withUnsafeBytes { ivBuffer in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuffer.baseAddress,
                            context.aesKey.count,
                            ivBuffer.baseAddress,
                            inputBuffer.baseAddress,
                            data.count,
                            outputBuffer.baseAddress,
                            outputBuffer.count,
                            &moved
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else {
            throw OneError.crypto("CCCrypt 状态 \(status)")
        }
        guard moved <= output.count else {
            throw OneError.crypto("输出长度异常")
        }
        output.removeSubrange(moved..<output.count)
        return output
    }

    // MARK: 编解码

    /// 表单明文 → Base64(密文)。实网请求体就是这一层。
    static func encryptedForm(_ form: String, context: OneCryptoContext = .builtin) throws -> String {
        let cipher = try encrypt(Data(form.utf8), context: context)
        return cipher.base64EncodedString()
    }

    /// 响应体可能是 JSON、Base64(密文)，也可能是抓包工具留下的两层 Base64。
    static func decodeResponse(_ text: String, context: OneCryptoContext = .builtin) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OneError.decoding("响应为空") }

        if isJSON(Data(trimmed.utf8)) {
            return Data(trimmed.utf8)
        }

        let unquoted = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !unquoted.isEmpty else {
            throw OneError.transport("站点返回空数据")
        }
        guard var payload = base64Decode(unquoted) else {
            throw OneError.decoding("响应不是合法 Base64")
        }
        guard !payload.isEmpty else {
            throw OneError.transport("站点返回空数据")
        }

        // 最多剥三层 Base64；一旦剥出 JSON 就返回。
        for _ in 0..<3 {
            if isJSON(payload) { return payload }
            guard let next = base64DecodeIfText(payload), next.count < payload.count else { break }
            payload = next
        }

        let plain = try decrypt(payload, context: context)
        if isJSON(plain) { return plain }

        // 少数响应会在解密后再套一层 Base64。
        if let nested = base64DecodeIfText(plain) {
            let second = try decrypt(nested, context: context)
            if isJSON(second) { return second }
        }
        return plain
    }

    private static func base64Decode(_ value: String) -> Data? {
        Data(base64Encoded: value, options: [.ignoreUnknownCharacters])
    }

    /// 只对“看起来确实是 Base64 文本”的数据继续解码，避免把二进制密文误判。
    private static func base64DecodeIfText(_ data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let compact = text.replacingOccurrences(
            of: "\\s+",
            with: "",
            options: .regularExpression
        )
        guard compact.count >= 8, compact.count % 4 == 0 else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard compact.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return Data(base64Encoded: compact, options: [.ignoreUnknownCharacters])
    }

    private static func isJSON(_ data: Data) -> Bool {
        guard let first = data.first else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }
}