import Foundation
import Security

/// 115 m115 签名与 Cookie 归一（对齐 5.1 MOM115Signer，RSA-1024 公钥运算 + XOR 派生）。
public enum Peach115Signer {
    private static let rsaSize = 128
    private static let limbCount = 16

    private static let xorKeySeed: [UInt8] = [
        0xf0, 0xe5, 0x69, 0xae, 0xbf, 0xdc, 0xbf, 0x8a, 0x1a, 0x45, 0xe8, 0xbe, 0x7d, 0xa6, 0x73, 0xb8,
        0xde, 0x8f, 0xe7, 0xc4, 0x45, 0xda, 0x86, 0xc4, 0x9b, 0x64, 0x8b, 0x14, 0x6a, 0xb4, 0xf1, 0xaa,
        0x38, 0x01, 0x35, 0x9e, 0x26, 0x69, 0x2c, 0x86, 0x00, 0x6b, 0x4f, 0xa5, 0x36, 0x34, 0x62, 0xa6,
        0x2a, 0x96, 0x68, 0x18, 0xf2, 0x4a, 0xfd, 0xbd, 0x6b, 0x97, 0x8f, 0x4d, 0x8f, 0x89, 0x13, 0xb7,
        0x6c, 0x8e, 0x93, 0xed, 0x0e, 0x0d, 0x48, 0x3e, 0xd7, 0x2f, 0x88, 0xd8, 0xfe, 0xfe, 0x7e, 0x86,
        0x50, 0x95, 0x4f, 0xd1, 0xeb, 0x83, 0x26, 0x34, 0xdb, 0x66, 0x7b, 0x9c, 0x7e, 0x9d, 0x7a, 0x81,
        0x32, 0xea, 0xb6, 0x33, 0xde, 0x3a, 0xa9, 0x59, 0x34, 0x66, 0x3b, 0xaa, 0xba, 0x81, 0x60, 0x48,
        0xb9, 0xd5, 0x81, 0x9c, 0xf8, 0x6c, 0x84, 0x77, 0xff, 0x54, 0x78, 0x26, 0x5f, 0xbe, 0xe8, 0x1e,
        0x36, 0x9f, 0x34, 0x80, 0x5c, 0x45, 0x2c, 0x9b, 0x76, 0xd5, 0x1b, 0x8f, 0xcc, 0xc3, 0xb8, 0xf5,
    ]

    private static let xorClientKey: [UInt8] = [0x78, 0x06, 0xad, 0x4c, 0x33, 0x86, 0x5d, 0x18, 0x4c, 0x01, 0x3f, 0x46]

    private static let modulusHex =
        "8686980c0f5a24c4b9d43020cd2c22703ff3f450756529058b1cf88f09b86021" +
        "36477198a6e2683149659bd122c33592fdb5ad47944ad1ea4d36c6b172aad633" +
        "8c3bb6ac6227502d010993ac967d1aef00f0c8e038de2e4d3bc2ec368af2e9f1" +
        "0a6f1eda4f7262f136420c07c331b871bf139f74f3010e3c4fe57df3afb71683"

    private struct Big {
        var limb = [UInt64](repeating: 0, count: limbCount)
    }

    private static func compare(_ left: Big, _ right: Big) -> Int {
        for index in stride(from: limbCount - 1, through: 0, by: -1) {
            if left.limb[index] > right.limb[index] { return 1 }
            if left.limb[index] < right.limb[index] { return -1 }
        }
        return 0
    }

    private static func add(_ left: Big, _ right: Big) -> Big {
        var result = Big()
        var carry: UInt64 = 0
        for index in 0..<limbCount {
            let (s1, o1) = left.limb[index].addingReportingOverflow(right.limb[index])
            let (s2, o2) = s1.addingReportingOverflow(carry)
            result.limb[index] = s2
            carry = (o1 || o2) ? 1 : 0
        }
        return result
    }

    private static func subtract(_ left: Big, _ right: Big) -> Big {
        var result = Big()
        var borrow: UInt64 = 0
        for index in 0..<limbCount {
            let (d1, o1) = left.limb[index].subtractingReportingOverflow(right.limb[index])
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            result.limb[index] = d2
            borrow = (o1 || o2) ? 1 : 0
        }
        return result
    }

    private static func modulus() -> Big {
        var result = Big()
        let bytes = hexBytes(modulusHex)
        for index in 0..<rsaSize {
            result.limb[index / 8] |= UInt64(bytes[rsaSize - 1 - index]) << UInt64((index % 8) * 8)
        }
        return result
    }

    private static func hexBytes(_ hex: String) -> [UInt8] {
        var bytes = [UInt8]()
        let chars = Array(hex.utf8)
        var index = 0
        while index + 1 < chars.count {
            let hi = hexValue(chars[index])
            let lo = hexValue(chars[index + 1])
            bytes.append((hi << 4) | lo)
            index += 2
        }
        return bytes
    }

    private static func hexValue(_ c: UInt8) -> UInt8 {
        if c >= 48 && c <= 57 { return c - 48 }
        if c >= 97 && c <= 102 { return c - 97 + 10 }
        if c >= 65 && c <= 70 { return c - 65 + 10 }
        return 0
    }

    private static func addModulo(_ left: Big, _ right: Big, _ mod: Big) -> Big {
        let threshold = subtract(mod, right)
        return compare(left, threshold) >= 0 ? subtract(left, threshold) : add(left, right)
    }

    private static func multiplyModulo(_ left: Big, _ right: Big, _ mod: Big) -> Big {
        var result = Big()
        var addend = left
        for bit in 0..<(rsaSize * 8) {
            if ((right.limb[bit / 64] >> UInt64(bit % 64)) & 1) != 0 {
                result = addModulo(result, addend, mod)
            }
            if bit + 1 < rsaSize * 8 {
                addend = addModulo(addend, addend, mod)
            }
        }
        return result
    }

    private static func fromBigEndian(_ bytes: [UInt8]) -> Big {
        var value = Big()
        for index in 0..<rsaSize {
            value.limb[index / 8] |= UInt64(bytes[rsaSize - 1 - index]) << UInt64((index % 8) * 8)
        }
        return value
    }

    private static func rsaPublicBlock(_ input: [UInt8]) -> [UInt8] {
        let mod = modulus()
        var base = fromBigEndian(input)
        var result = Big()
        result.limb[0] = 1
        var exponent: UInt32 = 0x10001
        while exponent > 0 {
            if exponent & 1 != 0 { result = multiplyModulo(result, base, mod) }
            exponent >>= 1
            if exponent > 0 { base = multiplyModulo(base, base, mod) }
        }
        var output = [UInt8](repeating: 0, count: rsaSize)
        for index in 0..<rsaSize {
            output[rsaSize - 1 - index] = UInt8((result.limb[index / 8] >> UInt64((index % 8) * 8)) & 0xff)
        }
        return output
    }

    private static func rsaTransform(_ input: Data, encrypt: Bool) -> Data? {
        guard !input.isEmpty else { return nil }
        if !encrypt && input.count % rsaSize != 0 { return nil }
        let inputBytes = [UInt8](input)
        var output = Data()
        var offset = 0
        while offset < inputBytes.count {
            let blockLength = encrypt ? min(117, inputBytes.count - offset) : rsaSize
            var block = [UInt8](repeating: 0, count: rsaSize)
            if encrypt {
                block[1] = 2
                let paddingLength = rsaSize - blockLength - 3
                if paddingLength > 0 {
                    var random = [UInt8](repeating: 0, count: paddingLength)
                    if SecRandomCopyBytes(kSecRandomDefault, paddingLength, &random) != errSecSuccess {
                        random = (0..<paddingLength).map { _ in UInt8.random(in: 1...255) }
                    }
                    for index in 0..<paddingLength { block[2 + index] = UInt8(Int(random[index]) % 255 + 1) }
                }
                block.replaceSubrange((paddingLength + 3)..<rsaSize, with: inputBytes[offset..<(offset + blockLength)])
            } else {
                block.replaceSubrange(0..<blockLength, with: inputBytes[offset..<(offset + blockLength)])
            }
            let transformed = rsaPublicBlock(block)
            if encrypt {
                output.append(contentsOf: transformed)
            } else {
                var found = false
                for index in 1..<rsaSize where transformed[index] == 0 {
                    output.append(contentsOf: transformed[(index + 1)..<rsaSize])
                    found = true
                    break
                }
                if !found { return nil }
            }
            offset += blockLength
        }
        return output
    }

    private static func xorDeriveKey(seed: [UInt8], size: Int) -> [UInt8] {
        var key = [UInt8](repeating: 0, count: size)
        for index in 0..<size {
            var value = (Int(seed[index]) + Int(xorKeySeed[size * index])) & 0xff
            value ^= Int(xorKeySeed[size * (size - index - 1)])
            key[index] = UInt8(value)
        }
        return key
    }

    private static func xorTransform(_ data: inout [UInt8], key: [UInt8]) {
        guard !data.isEmpty, !key.isEmpty else { return }
        let mod = data.count % 4
        if mod > 0 {
            for index in 0..<mod { data[index] ^= key[index % key.count] }
        }
        if mod < data.count {
            for index in mod..<data.count { data[index] ^= key[(index - mod) % key.count] }
        }
    }

    private static func reverseBytes(_ data: inout [UInt8]) {
        guard data.count >= 2 else { return }
        data.reverse()
    }

    public static func encodeM115Payload(_ payload: Data) -> (encoded: String, sessionKey: Data)? {
        guard !payload.isEmpty else { return nil }
        var key = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, key.count, &key) != errSecSuccess {
            key = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        var buffer = key + [UInt8](payload)
        var body = Array(buffer[16...])
        let derived = xorDeriveKey(seed: Array(key[0..<4]), size: 4)
        xorTransform(&body, key: derived)
        reverseBytes(&body)
        xorTransform(&body, key: xorClientKey)
        buffer = key + body
        guard let encrypted = rsaTransform(Data(buffer), encrypt: true) else { return nil }
        return (encrypted.base64EncodedString(), Data(key))
    }

    public static func decodeM115Payload(_ encoded: String, sessionKey: Data) -> Data? {
        guard let encrypted = Data(base64Encoded: encoded), sessionKey.count == 16 else { return nil }
        guard let decrypted = rsaTransform(encrypted, encrypt: false), decrypted.count >= 16 else { return nil }
        let decryptedBytes = [UInt8](decrypted)
        var body = Array(decryptedBytes[16...])
        let firstDerived = xorDeriveKey(seed: Array(decryptedBytes[0..<12]), size: 12)
        xorTransform(&body, key: firstDerived)
        reverseBytes(&body)
        let secondDerived = xorDeriveKey(seed: Array(sessionKey), size: 4)
        xorTransform(&body, key: secondDerived)
        return Data(body)
    }

    public static func normalizedCookie(_ input: String) throws -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("Cookie:") { text = String(text.dropFirst(7)) }
        if text.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n\0")) != nil {
            throw PeachError.auth("Cookie 不能包含换行，请粘贴单行 Cookie")
        }
        var values: [String: String] = [:]
        for part in text.components(separatedBy: ";") {
            guard let separator = part.firstIndex(of: "=") else { continue }
            let name = String(part[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(part[part.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if ["UID", "CID", "SEID", "KID"].contains(name), !value.isEmpty { values[name] = value }
        }
        guard values["UID"] != nil, values["CID"] != nil, values["SEID"] != nil else {
            throw PeachError.auth("Cookie 必须同时包含有效的 UID、CID 和 SEID")
        }
        let order = ["UID", "CID", "SEID", "KID"]
        return order.compactMap { name in values[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
    }

    public static func playbackCookie(baseCookie: String?, response: HTTPURLResponse, authCookies: [String: String] = [:]) -> String {
        let base = baseCookie ?? ""
        var values: [String: String] = [:]
        var order: [String] = []
        func merge(_ name: String, _ value: String) {
            guard !name.isEmpty, !value.isEmpty else { return }
            if values[name] == nil { order.append(name) }
            values[name] = value
        }
        for part in base.components(separatedBy: ";") {
            guard let separator = part.firstIndex(of: "=") else { continue }
            let name = String(part[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(part[part.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if values[name] != nil { continue }
            merge(name, value)
        }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers["\(key)"] = "\(value)"
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: response.url ?? URL(string: "https://115.com")!)
        for cookie in cookies {
            merge(cookie.name, cookie.value)
        }
        // iOS 27 上 HTTPCookie 可能无法从 allHeaderFields 解析 Set-Cookie（尤其多值/特殊属性）；
        // 再按原始 Set-Cookie 文本兜底解析一遍。
        let ignored: Set<String> = ["expires", "max-age", "path", "domain", "secure", "httponly", "samesite", "priority", "version", "comment"]
        for (key, value) in response.allHeaderFields where "\(key)".lowercased() == "set-cookie" {
            let text = "\(value)"
            for component in text.components(separatedBy: ",") {
                guard let first = component.components(separatedBy: ";").first,
                      let eq = first.firstIndex(of: "=") else { continue }
                let name = String(first[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let cookieValue = String(first[first.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !ignored.contains(name.lowercased()) else { continue }
                merge(name, cookieValue)
            }
        }
        // downurl 解码响应内 `auth_cookie` 是 CDN 鉴权的权威来源，必须覆盖进播放 Cookie。
        for name in authCookies.keys.sorted() {
            if let value = authCookies[name], !value.isEmpty { merge(name, value) }
        }
        return order.compactMap { name in values[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
    }
}
