import Foundation
import CryptoKit
import CommonCrypto

/// hub JSON 源宿主加密桥。所有状态都保存在 hub 自己的密钥表里，不与其他模块共享。
enum HubCrypto {
    private static let lock = NSLock()
    private static var keys: [String: P256.KeyAgreement.PrivateKey] = [:]

    static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func base64Encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    static func base64Decode(_ text: String) -> String {
        guard let data = decodeFlexibleBase64(text) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func base64DecodeBytes(_ text: String) -> [UInt8] {
        guard let data = decodeFlexibleBase64(text) else { return [] }
        return [UInt8](data)
    }

    static func bytesToUtf8(_ bytes: [UInt8]) -> String {
        String(data: Data(bytes), encoding: .utf8) ?? ""
    }

    static func ecdhP256Create() -> [String: String] {
        let key = P256.KeyAgreement.PrivateKey()
        let handle = UUID().uuidString
        lock.lock()
        keys[handle] = key
        if keys.count > 32 {
            keys.removeAll()
            keys[handle] = key
        }
        lock.unlock()
        return [
            "handle": handle,
            "publicKeyB64Url": base64URL(key.publicKey.x963Representation),
            "publicKeyB64": key.publicKey.x963Representation.base64EncodedString(),
        ]
    }

    static func ecdhP256Derive(handle: String, serverPub: String, salt: String, infos: [String]) -> [String] {
        lock.lock()
        let key = keys[handle]
        lock.unlock()
        guard let key,
              let serverData = decodeFlexibleBase64(serverPub), serverData.count == 65,
              let serverPublic = try? P256.KeyAgreement.PublicKey(x963Representation: serverData),
              let shared = try? key.sharedSecretFromKeyAgreement(with: serverPublic) else { return [] }
        let sharedData = shared.withUnsafeBytes { Data($0) }
        let saltData = decodeFlexibleBase64(salt) ?? Data()
        let prk = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: sharedData), salt: saltData)
        return infos.map { info in
            let expanded = HKDF<SHA256>.expand(
                pseudoRandomKey: prk,
                info: Data(info.utf8),
                outputByteCount: 32
            )
            let data = expanded.withUnsafeBytes { Data($0) }
            return base64URL(data)
        }
    }

    static func aes256GcmEncrypt(_ args: [String: Any]) -> [String: Any] {
        guard let keyText = args["keyB64"] as? String,
              let keyData = decodeFlexibleBase64(keyText), keyData.count == 32,
              let nonceText = args["nonceB64"] as? String,
              let nonceData = decodeFlexibleBase64(nonceText), nonceData.count == 12,
              let plainText = args["plaintextUtf8"] as? String else { return [:] }
        let aad = Data(((args["aadUtf8"] as? String) ?? "").utf8)
        do {
            let box = try AES.GCM.seal(
                Data(plainText.utf8),
                using: SymmetricKey(data: keyData),
                nonce: try AES.GCM.Nonce(data: nonceData),
                authenticating: aad
            )
            let combined = box.ciphertext + box.tag
            return ["ciphertextB64Url": base64URL(combined), "ciphertextB64": combined.base64EncodedString()]
        } catch {
            return [:]
        }
    }

    static func aes256GcmDecrypt(_ args: [String: Any]) -> [String: Any] {
        guard let keyText = args["keyB64"] as? String,
              let keyData = decodeFlexibleBase64(keyText), keyData.count == 32,
              let nonceText = args["nonceB64"] as? String,
              let nonceData = decodeFlexibleBase64(nonceText), nonceData.count == 12,
              let cipherText = (args["ciphertextB64Url"] as? String) ?? (args["ciphertextB64"] as? String),
              let sealed = decodeFlexibleBase64(cipherText), sealed.count >= 16 else { return [:] }
        let aad = Data(((args["aadUtf8"] as? String) ?? "").utf8)
        let ciphertext = sealed.prefix(sealed.count - 16)
        let tag = sealed.suffix(16)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonceData),
                ciphertext: Data(ciphertext),
                tag: Data(tag)
            )
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad)
            return ["plaintextUtf8": String(data: plain, encoding: .utf8) ?? ""]
        } catch {
            return [:]
        }
    }

    static func aesCbcDecrypt(_ args: [String: Any]) -> [String: Any] {
        guard let key = dataFrom(args, hexKey: "keyHex", textKey: "keyUtf8", base64Key: "keyB64"),
              let iv = dataFrom(args, hexKey: "ivHex", textKey: "ivUtf8", base64Key: "ivB64") ?? dataFrom(args, hexKey: "ivHex", textKey: "ivUtf8", base64Key: "ivB64"),
              let cipher = cipherFrom(args) else { return [:] }
        let ivData = iv.isEmpty ? Data(repeating: 0, count: 16) : iv
        var out = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        var moved = 0
        let status = key.withUnsafeBytes { keyBytes in
            ivData.withUnsafeBytes { ivBytes in
                cipher.withUnsafeBytes { cipherBytes in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress,
                        key.count,
                        ivBytes.baseAddress,
                        cipherBytes.baseAddress,
                        cipher.count,
                        &out,
                        out.count,
                        &moved
                    )
                }
            }
        }
        guard status == kCCSuccess else { return [:] }
        let plain = Data(out.prefix(moved))
        return [
            "plaintextUtf8": String(data: plain, encoding: .utf8) ?? "",
            "plaintextHex": plain.map { String(format: "%02x", $0) }.joined(),
        ]
    }


    /// 封面解密（manifest.media.imageDecrypt）：支持整段/局部 XOR 混淆。
    /// 部分源只对前 N 字节做循环密钥异或，offset/limit 之外保持原字节。
    static func decryptXorImage(_ data: Data, key: String, keyEncoding: String?, offset: Int?, limit: Int?) -> Data? {
        guard !data.isEmpty, !key.isEmpty else { return nil }
        let encoding = (keyEncoding ?? "").lowercased()
        var keyData: Data?
        if encoding.contains("hex") || (encoding.isEmpty && key.count % 2 == 0 && key.allSatisfy({ $0.isHexDigit }) && key.count >= 16) {
            keyData = hexData(key)
        } else if encoding.contains("base64") || encoding.contains("b64") {
            keyData = decodeFlexibleBase64(key)
        }
        if keyData == nil || keyData?.isEmpty == true { keyData = Data(key.utf8) }
        guard let keyBytes = keyData, !keyBytes.isEmpty else { return nil }
        let start = max(0, min(data.count, offset ?? 0))
        let requested = limit ?? data.count
        let end = requested <= 0 ? start : max(start, min(data.count, start + requested))
        guard end > start else { return nil }
        var out = Data(data)
        let keyArray = [UInt8](keyBytes)
        out.withUnsafeMutableBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for index in start..<end {
                ptr[index] = ptr[index] ^ keyArray[index % keyArray.count]
            }
        }
        return out
    }

    /// 封面解密（manifest.media.imageDecrypt）：AES-128-CBC 无填充，兼容尾部 PKCS7。
    static func decryptImage(_ data: Data, key: String, iv: String) -> Data? {
        guard !data.isEmpty, data.count % kCCBlockSizeAES128 == 0 else { return nil }
        guard let keyData = decodeKeyMaterial(key), keyData.count == 16 || keyData.count == 24 || keyData.count == 32 else { return nil }
        let ivData = decodeKeyMaterial(iv) ?? Data(repeating: 0, count: 16)
        var cryptor: CCCryptorRef?
        let create = keyData.withUnsafeBytes { keyBuffer in
            ivData.withUnsafeBytes { ivBuffer in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt), CCMode(kCCModeCBC), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), ivBuffer.baseAddress, keyBuffer.baseAddress, keyData.count,
                    nil, 0, 0, CCModeOptions(), &cryptor
                )
            }
        }
        guard create == kCCSuccess, let cryptor else { return nil }
        defer { CCCryptorRelease(cryptor) }
        let capacity = data.count + kCCBlockSizeAES128
        let output = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<UInt8>.alignment)
        defer { output.deallocate() }
        var moved = 0
        var status = data.withUnsafeBytes { input in
            CCCryptorUpdate(cryptor, input.baseAddress, data.count, output, capacity, &moved)
        }
        var finalMoved = 0
        if status == kCCSuccess {
            status = CCCryptorFinal(cryptor, output.advanced(by: moved), capacity - moved, &finalMoved)
            moved += finalMoved
        }
        guard status == kCCSuccess, moved > 0 else { return nil }
        var plain = Data(bytes: output, count: moved)
        if let pad = plain.last, pad > 0, pad <= 16, plain.count >= Int(pad) {
            let tail = plain.suffix(Int(pad))
            if tail.allSatisfy({ $0 == pad }) { plain.removeLast(Int(pad)) }
        }
        return plain.isEmpty ? nil : plain
    }

    private static func decodeKeyMaterial(_ text: String) -> Data? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.count == 32, clean.allSatisfy({ $0.isHexDigit }), let hex = hexData(clean) { return hex }
        return Data(clean.utf8)
    }

    // MARK: - 编解码

    static func decodeFlexibleBase64(_ text: String) -> Data? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if candidate.hasPrefix("data:"), let comma = candidate.firstIndex(of: ",") {
            candidate = String(candidate[candidate.index(after: comma)...])
        }
        while candidate.count % 4 != 0 { candidate += "=" }
        if let data = Data(base64Encoded: candidate, options: [.ignoreUnknownCharacters]) { return data }
        value = value.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        while value.count % 4 != 0 { value += "=" }
        return Data(base64Encoded: value, options: [.ignoreUnknownCharacters])
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func dataFrom(_ args: [String: Any], hexKey: String, textKey: String, base64Key: String) -> Data? {
        if let hex = args[hexKey] as? String, !hex.isEmpty, let data = hexData(hex) { return data }
        if let text = args[textKey] as? String, !text.isEmpty { return Data(text.utf8) }
        if let b64 = args[base64Key] as? String, !b64.isEmpty { return decodeFlexibleBase64(b64) }
        return nil
    }

    private static func cipherFrom(_ args: [String: Any]) -> Data? {
        if let hex = args["ciphertextHex"] as? String, !hex.isEmpty { return hexData(hex) }
        if let b64 = (args["ciphertextB64"] as? String) ?? (args["ciphertextB64Url"] as? String), !b64.isEmpty {
            return decodeFlexibleBase64(b64)
        }
        if let text = args["ciphertextUtf8"] as? String, !text.isEmpty { return Data(text.utf8) }
        return nil
    }

    private static func hexData(_ text: String) -> Data? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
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
}
