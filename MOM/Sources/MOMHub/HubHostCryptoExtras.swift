import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto
import zlib

/// 订阅广场部分 JSON 源依赖的扩展宿主加密与兼容接口。
/// 保持与 HubCrypto 现有方法相同的字段命名与返回结构，避免改变旧源行为。
enum HubHostCryptoExtras {
    private final class ContextBox {
        weak var context: JSContext?
    }

    static func install(on crypto: JSValue, context: JSContext) {
        let box = ContextBox()
        box.context = context

        func emit(_ object: Any) -> JSValue {
            guard let ctx = box.context else { return JSValue(undefinedIn: nil)! }
            return JSValue(object: object, in: ctx) ?? JSValue(undefinedIn: ctx)!
        }

        let randomBytes: @convention(block) (JSValue) -> JSValue = { value in
            let count = max(0, min(4096, Int(value.toInt32())))
            var bytes = [UInt8](repeating: 0, count: count)
            if count > 0 {
                var generator = SystemRandomNumberGenerator()
                for index in bytes.indices {
                    bytes[index] = UInt8.random(in: 0...255, using: &generator)
                }
            }
            return emit(randomPayload(Data(bytes)))
        }

        let md5Hex: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            return emit(hashData(alg: "md5", data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined())
        }

        let base64EncodeBytes: @convention(block) (JSValue) -> JSValue = { value in
            let raw = rawArray(value)
            let bytes = raw.compactMap { ($0 as? NSNumber)?.uint8Value }
            let data = Data(bytes)
            return emit(["b64": data.base64EncodedString(), "b64url": HubCrypto.base64URL(data)])
        }

        let utf8ToBytes: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            return emit(Array(text.utf8).map { Int($0) })
        }

        let hexEncodeBytes: @convention(block) (JSValue) -> JSValue = { value in
            let raw = rawArray(value)
            let bytes = raw.compactMap { ($0 as? NSNumber)?.uint8Value }
            return emit(bytes.map { String(format: "%02x", $0) }.joined())
        }

        let hexDecodeBytes: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            return emit((hexData(text) ?? Data()).map { Int($0) })
        }

        let hash: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            let alg = string(args, "alg") ?? "sha256"
            guard let data = dataFrom(args, textKey: "dataUtf8", hexKey: "dataHex", b64Key: "dataB64") else {
                return emit([String: Any]())
            }
            return emit(hashPayload(hashData(alg: alg, data: data)))
        }

        let hashHex: @convention(block) (JSValue, JSValue) -> JSValue = { algValue, value in
            let alg = algValue.toString() ?? "sha256"
            let args = dictionary(value)
            guard let data = dataFrom(args, textKey: "dataUtf8", hexKey: "dataHex", b64Key: "dataB64") else {
                return emit("")
            }
            return emit(hashData(alg: alg, data: data).map { String(format: "%02x", $0) }.joined())
        }

        let hmac: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            let alg = string(args, "alg") ?? "sha256"
            guard let key = dataFrom(args, textKey: "keyUtf8", hexKey: "keyHex", b64Key: "keyB64", extraB64: "keyB64Url"),
                  let data = dataFrom(args, textKey: "dataUtf8", hexKey: "dataHex", b64Key: "dataB64") else {
                return emit([String: Any]())
            }
            return emit(hashPayload(hmacData(alg: alg, key: key, data: data)))
        }

        let hmacSha256: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            guard let key = dataFrom(args, textKey: "keyUtf8", hexKey: "keyHex", b64Key: "keyB64", extraB64: "keyB64Url"),
                  let data = dataFrom(args, textKey: "dataUtf8", hexKey: "dataHex", b64Key: "dataB64") else {
                return emit([String: Any]())
            }
            return emit(hashPayload(hmacData(alg: "sha256", key: key, data: data)))
        }

        let gzipCompress: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            if args.isEmpty, let text = value.toString() {
                guard let compressed = gzipEncode(Data(text.utf8), level: 6) else { return emit([String: Any]()) }
                return emit(["b64": compressed.base64EncodedString(), "b64url": HubCrypto.base64URL(compressed)])
            }
            let data = dataFrom(args, textKey: "dataUtf8", hexKey: "dataHex", b64Key: "dataB64") ?? Data()
            let level = Int32(string(args, "level") ?? "") ?? Int32((args["level"] as? NSNumber)?.intValue ?? 6)
            guard let compressed = gzipEncode(data, level: max(1, min(9, level))) else { return emit([String: Any]()) }
            return emit(["b64": compressed.base64EncodedString(), "b64url": HubCrypto.base64URL(compressed)])
        }

        let gzipDecompress: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            guard let data = dataFrom(args, textKey: "dataUtf8", hexKey: "dataHex", b64Key: "dataB64", extraB64: "dataB64Url"),
                  let plain = gzipDecode(data) else {
                return emit([String: Any]())
            }
            return emit([
                "text": String(data: plain, encoding: .utf8) ?? "",
                "b64": plain.base64EncodedString(),
                "b64url": HubCrypto.base64URL(plain),
            ])
        }

        let hkdf: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            let alg = (string(args, "alg") ?? "sha256").lowercased()
            guard let ikm = dataFrom(args, textKey: "ikmUtf8", hexKey: "ikmHex", b64Key: "ikmB64", extraB64: "ikmB64Url") else {
                return emit([String: Any]())
            }
            let salt = dataFrom(args, textKey: "saltUtf8", hexKey: "saltHex", b64Key: "saltB64", extraB64: "saltB64Url") ?? Data()
            let info = string(args, "infoUtf8") ?? ""
            let length = max(1, min(128, Int((args["len"] as? NSNumber)?.intValue ?? (args["length"] as? NSNumber)?.intValue ?? 32)))
            let output: Data
            if alg.contains("512") {
                let prk = HKDF<SHA512>.extract(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt)
                let expanded = HKDF<SHA512>.expand(pseudoRandomKey: prk, info: Data(info.utf8), outputByteCount: length)
                output = expanded.withUnsafeBytes { Data($0) }
            } else {
                let prk = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt)
                let expanded = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data(info.utf8), outputByteCount: length)
                output = expanded.withUnsafeBytes { Data($0) }
            }
            return emit(hashPayload(output))
        }

        let aesCbcEncrypt: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            guard let key = dataFrom(args, textKey: "keyUtf8", hexKey: "keyHex", b64Key: "keyB64"),
                  key.count == 16 || key.count == 24 || key.count == 32,
                  let iv = dataFrom(args, textKey: "ivUtf8", hexKey: "ivHex", b64Key: "ivB64"),
                  let plain = dataFrom(args, textKey: "plaintextUtf8", hexKey: "plaintextHex", b64Key: "plaintextB64") else {
                return emit([String: Any]())
            }
            let ivData = iv.isEmpty ? Data(repeating: 0, count: 16) : iv
            var out = [UInt8](repeating: 0, count: plain.count + kCCBlockSizeAES128)
            var moved = 0
            let status = key.withUnsafeBytes { keyBytes in
                ivData.withUnsafeBytes { ivBytes in
                    plain.withUnsafeBytes { plainBytes in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            plainBytes.baseAddress,
                            plain.count,
                            &out,
                            out.count,
                            &moved
                        )
                    }
                }
            }
            guard status == kCCSuccess else { return emit([String: Any]()) }
            let cipher = Data(out.prefix(moved))
            return emit(["ciphertextB64": cipher.base64EncodedString(), "ciphertextHex": hexString(cipher)])
        }

        let aesCtrEncrypt: @convention(block) (JSValue) -> JSValue = { value in
            emit(aesCTR(dictionary(value), encrypt: true))
        }
        let aesCtrDecrypt: @convention(block) (JSValue) -> JSValue = { value in
            emit(aesCTR(dictionary(value), encrypt: false))
        }

        let aesGcmEncrypt: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            guard let key = gcmKey(args), key.count == 16 || key.count == 24 || key.count == 32,
                  let nonce = gcmNonce(args), nonce.count == 12,
                  let plain = dataFrom(args, textKey: "plaintextUtf8", hexKey: "plaintextHex", b64Key: "plaintextB64") else {
                return emit([String: Any]())
            }
            let aad = Data((string(args, "aadUtf8") ?? "").utf8)
            do {
                let box = try AES.GCM.seal(
                    plain,
                    using: SymmetricKey(data: key),
                    nonce: try AES.GCM.Nonce(data: nonce),
                    authenticating: aad
                )
                let combined = box.ciphertext + box.tag
                return emit([
                    "ciphertextB64Url": HubCrypto.base64URL(combined),
                    "ciphertextB64": combined.base64EncodedString(),
                    "ciphertextHex": hexString(combined),
                ])
            } catch {
                return emit([String: Any]())
            }
        }

        let aesGcmDecrypt: @convention(block) (JSValue) -> JSValue = { value in
            let args = dictionary(value)
            guard let key = gcmKey(args), key.count == 16 || key.count == 24 || key.count == 32,
                  let nonce = gcmNonce(args), nonce.count == 12,
                  let sealed = dataFrom(args, textKey: "ciphertextUtf8", hexKey: "ciphertextHex", b64Key: "ciphertextB64", extraB64: "ciphertextB64Url"),
                  sealed.count >= 16 else {
                return emit([String: Any]())
            }
            let aad = Data((string(args, "aadUtf8") ?? "").utf8)
            do {
                let box = try AES.GCM.SealedBox(
                    nonce: try AES.GCM.Nonce(data: nonce),
                    ciphertext: sealed.prefix(sealed.count - 16),
                    tag: sealed.suffix(16)
                )
                let plain = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
                return emit(["plaintextUtf8": String(data: plain, encoding: .utf8) ?? "", "plaintextHex": hexString(plain)])
            } catch {
                return emit([String: Any]())
            }
        }

        let base64ToHex: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            guard let data = HubCrypto.decodeFlexibleBase64(text) else { return emit("") }
            return emit(hexString(data))
        }

        let hexToBase64: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            guard let data = hexData(text) else { return emit("") }
            return emit(data.base64EncodedString())
        }

        let utf8ToHex: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            return emit(hexString(Data(text.utf8)))
        }

        let hexToUtf8: @convention(block) (JSValue) -> JSValue = { value in
            let text = value.toString() ?? ""
            guard let data = hexData(text) else { return emit("") }
            return emit(String(data: data, encoding: .utf8) ?? "")
        }

        let registrations: [(String, Any)] = [
            ("randomBytes", randomBytes),
            ("md5Hex", md5Hex),
            ("base64EncodeBytes", base64EncodeBytes),
            ("utf8ToBytes", utf8ToBytes),
            ("hexEncodeBytes", hexEncodeBytes),
            ("hexDecodeBytes", hexDecodeBytes),
            ("base64ToHex", base64ToHex),
            ("hexToBase64", hexToBase64),
            ("utf8ToHex", utf8ToHex),
            ("hexToUtf8", hexToUtf8),
            ("hash", hash),
            ("hashHex", hashHex),
            ("hmac", hmac),
            ("hmacSha256", hmacSha256),
            ("gzipCompress", gzipCompress),
            ("gzipDecompress", gzipDecompress),
            ("hkdf", hkdf),
            ("aesCbcEncrypt", aesCbcEncrypt),
            ("aesCtrEncrypt", aesCtrEncrypt),
            ("aesCtrDecrypt", aesCtrDecrypt),
            ("aesGcmEncrypt", aesGcmEncrypt),
            ("aesGcmDecrypt", aesGcmDecrypt),
        ]
        for (name, block) in registrations {
            crypto.setObject(block, forKeyedSubscript: name as NSString)
        }
    }

    // MARK: - 参数与返回

    private static func rawArray(_ value: JSValue) -> [Any] {
        guard let object = value.toObject() else { return [] }
        return normalize(object) as? [Any] ?? []
    }

    private static func normalize(_ value: Any) -> Any {
        if value is NSNull { return NSNull() }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict { out[key] = normalize(item) }
            return out
        }
        if let array = value as? [Any] { return array.map { normalize($0) } }
        return value
    }

    private static func dictionary(_ value: JSValue) -> [String: Any] {
        guard let raw = value.toObject() else { return [:] }
        return normalize(raw) as? [String: Any] ?? [:]
    }

    private static func string(_ args: [String: Any], _ key: String) -> String? {
        if let text = args[key] as? String, !text.isEmpty { return text }
        if let number = args[key] as? NSNumber { return number.stringValue }
        return nil
    }

    private static func hexData(_ text: String) -> Data? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0, !clean.isEmpty else { return nil }
        var data = Data()
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func dataFrom(_ args: [String: Any], textKey: String, hexKey: String, b64Key: String, extraB64: String? = nil) -> Data? {
        if let hex = string(args, hexKey), let data = hexData(hex) { return data }
        if let text = string(args, textKey) { return Data(text.utf8) }
        if let b64 = string(args, b64Key) { return HubCrypto.decodeFlexibleBase64(b64) }
        if let extra = extraB64, let b64 = string(args, extra) { return HubCrypto.decodeFlexibleBase64(b64) }
        return nil
    }

    private static func hashPayload(_ data: Data) -> [String: Any] {
        [
            "hex": hexString(data),
            "b64": data.base64EncodedString(),
            "b64url": HubCrypto.base64URL(data),
        ]
    }

    private static func randomPayload(_ data: Data) -> [String: Any] {
        var payload = hashPayload(data)
        payload["bytes"] = data.map { Int($0) }
        return payload
    }

    private static func gcmKey(_ args: [String: Any]) -> Data? {
        if let b64 = string(args, "keyB64Url") { return HubCrypto.decodeFlexibleBase64(b64) }
        if let b64 = string(args, "keyB64") { return HubCrypto.decodeFlexibleBase64(b64) }
        if let hex = string(args, "keyHex"), let data = hexData(hex) { return data }
        if let text = string(args, "keyUtf8") { return Data(text.utf8) }
        return nil
    }

    private static func gcmNonce(_ args: [String: Any]) -> Data? {
        if let b64 = string(args, "nonceB64") ?? string(args, "ivB64") ?? string(args, "ivB64Url") {
            return HubCrypto.decodeFlexibleBase64(b64)
        }
        if let hex = string(args, "ivHex"), let data = hexData(hex) { return data }
        if let text = string(args, "ivUtf8") { return Data(text.utf8) }
        return nil
    }

    // MARK: - 哈希与 HMAC

    private static func hashData(alg: String, data: Data) -> Data {
        switch alg.lowercased() {
        case "md5":
            return Data(Insecure.MD5.hash(data: data))
        case "sha1":
            return Data(Insecure.SHA1.hash(data: data))
        case "sha512":
            return Data(SHA512.hash(data: data))
        default:
            return Data(SHA256.hash(data: data))
        }
    }

    private static func hmacData(alg: String, key: Data, data: Data) -> Data {
        let lower = alg.lowercased()
        let algorithm: CCHmacAlgorithm
        let length: Int
        switch lower {
        case "md5": algorithm = CCHmacAlgorithm(kCCHmacAlgMD5); length = 16
        case "sha1": algorithm = CCHmacAlgorithm(kCCHmacAlgSHA1); length = 20
        case "sha512": algorithm = CCHmacAlgorithm(kCCHmacAlgSHA512); length = 64
        default: algorithm = CCHmacAlgorithm(kCCHmacAlgSHA256); length = 32
        }
        var out = [UInt8](repeating: 0, count: 64)
        out.withUnsafeMutableBytes { outPtr in
            key.withUnsafeBytes { keyPtr in
                data.withUnsafeBytes { dataPtr in
                    CCHmac(algorithm, keyPtr.baseAddress, key.count, dataPtr.baseAddress, data.count, outPtr.baseAddress)
                }
            }
        }
        return Data(out.prefix(length))
    }

    // MARK: - AES-CTR

    private static func aesCTR(_ args: [String: Any], encrypt: Bool) -> [String: Any] {
        guard let key = dataFrom(args, textKey: "keyUtf8", hexKey: "keyHex", b64Key: "keyB64", extraB64: "keyB64Url"),
              key.count == 16 || key.count == 24 || key.count == 32,
              let iv = dataFrom(args, textKey: "ivUtf8", hexKey: "ivHex", b64Key: "ivB64", extraB64: "ivB64Url"),
              iv.count >= 16 else {
            return [:]
        }
        let input: Data?
        if encrypt {
            input = dataFrom(args, textKey: "plaintextUtf8", hexKey: "plaintextHex", b64Key: "plaintextB64")
        } else {
            input = dataFrom(args, textKey: "ciphertextUtf8", hexKey: "ciphertextHex", b64Key: "ciphertextB64", extraB64: "ciphertextB64Url")
        }
        guard let data = input else { return [:] }
        var counter = [UInt8](iv.prefix(16))
        while counter.count < 16 { counter.append(0) }
        let inputBytes = [UInt8](data)
        var output = [UInt8]()
        output.reserveCapacity(inputBytes.count)
        var offset = 0
        while offset < inputBytes.count {
            let block = counter
            var keystream = [UInt8](repeating: 0, count: 32)
            var moved = 0
            let status = key.withUnsafeBytes { keyBytes in
                block.withUnsafeBytes { blockBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        blockBytes.baseAddress,
                        16,
                        &keystream,
                        keystream.count,
                        &moved
                    )
                }
            }
            guard status == kCCSuccess, moved >= 16 else { return [:] }
            let chunk = min(16, inputBytes.count - offset)
            for index in 0..<chunk {
                output.append(inputBytes[offset + index] ^ keystream[index])
            }
            offset += chunk
            var position = 15
            while position >= 0 {
                counter[position] &+= 1
                if counter[position] != 0 { break }
                position -= 1
            }
        }
        let result = Data(output)
        if encrypt {
            return [
                "ciphertextB64": result.base64EncodedString(),
                "ciphertextB64Url": HubCrypto.base64URL(result),
                "ciphertextHex": hexString(result),
            ]
        }
        return [
            "plaintextUtf8": String(data: result, encoding: .utf8) ?? "",
            "plaintextHex": hexString(result),
            "b64": result.base64EncodedString(),
        ]
    }

    // MARK: - GZIP

    private static func gzipEncode(_ data: Data, level: Int32) -> Data? {
        var stream = z_stream()
        let windowBits: Int32 = 15 + 16
        let initStatus = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            windowBits,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        let input = [UInt8](data)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var rc: Int32 = Z_OK
        input.withUnsafeBufferPointer { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.baseAddress)
            stream.avail_in = uInt(inBuf.count)
            repeat {
                let produced: Int = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    rc = deflate(&stream, Z_FINISH)
                    return outBuf.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer.prefix(produced))
                }
            } while rc == Z_OK
        }
        return rc == Z_STREAM_END ? output : nil
    }

    private static func gzipDecode(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        let windowBits: Int32 = 15 + 32
        let initStatus = inflateInit2_(
            &stream,
            windowBits,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        let input = [UInt8](data)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var rc: Int32 = Z_OK
        input.withUnsafeBufferPointer { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.baseAddress)
            stream.avail_in = uInt(inBuf.count)
            repeat {
                let produced: Int = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    rc = inflate(&stream, Z_NO_FLUSH)
                    return outBuf.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer.prefix(produced))
                }
            } while rc == Z_OK
        }
        return rc == Z_STREAM_END ? output : nil
    }
}