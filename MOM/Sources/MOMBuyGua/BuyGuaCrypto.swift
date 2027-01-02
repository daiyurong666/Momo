import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// 买瓜图片与 HLS AES-128-CBC 解密。
/// - iOS：CommonCrypto（硬件加速，5.1 `PeachBuyGuaService` 同实现）
/// - Linux harness：纯 Swift AES-128 回退，用于在本机跑真实站点样本验证
public enum BuyGuaCrypto {
    private static let imageKey = Data("f5d965df75336270".utf8)
    private static let imageIV = Data("97b60394abc2fbe1".utf8)

    // MARK: - 图片解密

    /// 5.1 `+decryptedImageData:`：明文图片直返；否则按封面同款 AES-128-CBC 无填充解密并去 PKCS7。
    public static func decryptedImageData(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let prefix = [UInt8](data.prefix(12))
        if prefix.count >= 4 {
            if prefix[0] == 0xFF, prefix[1] == 0xD8 { return data }
            if prefix[0] == 0x89, prefix[1] == 0x50, prefix[2] == 0x4E, prefix[3] == 0x47 { return data }
            if prefix[0] == 0x47, prefix[1] == 0x49, prefix[2] == 0x46 { return data }
            if prefix[0] == 0x52, prefix[1] == 0x49, prefix[2] == 0x46, prefix[3] == 0x46,
               prefix.count >= 12, prefix[8] == 0x57, prefix[9] == 0x45, prefix[10] == 0x42, prefix[11] == 0x50 {
                return data
            }
        }
        guard data.count % 16 == 0 else { return nil }
        guard let plain = aes128CBCDecrypt(data: data, key: imageKey, iv: imageIV) else { return nil }
        return plain.isEmpty ? nil : plain
    }

    // MARK: - AES-128-CBC

    /// 返回去 PKCS7 填充后的明文。`data.count` 必须为 16 的倍数。
    public static func aes128CBCDecrypt(data: Data, key: Data, iv: Data) -> Data? {
        guard data.count > 0, data.count % 16 == 0, key.count == 16, iv.count == 16 else { return nil }
#if canImport(CommonCrypto)
        var cryptor: CCCryptorRef?
        let createStatus = key.withUnsafeBytes { keyBuffer in
            iv.withUnsafeBytes { ivBuffer in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt),
                    CCMode(kCCModeCBC),
                    CCAlgorithm(kCCAlgorithmAES128),
                    CCPadding(ccNoPadding),
                    ivBuffer.baseAddress,
                    keyBuffer.baseAddress,
                    kCCKeySizeAES128,
                    nil,
                    0,
                    0,
                    CCModeOptions(),
                    &cryptor
                )
            }
        }
        guard createStatus == kCCSuccess, let cryptor else { return nil }
        defer { CCCryptorRelease(cryptor) }
        let capacity = data.count + kCCBlockSizeAES128
        let output = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<UInt8>.alignment)
        defer { output.deallocate() }
        var moved = 0
        var status = data.withUnsafeBytes { buffer in
            CCCryptorUpdate(cryptor, buffer.baseAddress, data.count, output, capacity, &moved)
        }
        var total = moved
        if status == kCCSuccess {
            var finalMoved = 0
            status = CCCryptorFinal(cryptor, output.advanced(by: total), capacity - total, &finalMoved)
            total += finalMoved
        }
        guard status == kCCSuccess, total > 0 else { return nil }
        var plain = Data(bytes: output, count: total)
        stripPKCS7(&plain)
        return plain
#else
        let cipher = [UInt8](data)
        let keyBytes = [UInt8](key)
        let ivBytes = [UInt8](iv)
        guard let decrypted = PureAES128.decryptCBC(cipher: cipher, key: keyBytes, iv: ivBytes) else { return nil }
        var plain = Data(decrypted)
        stripPKCS7(&plain)
        return plain
#endif
    }

    private static func stripPKCS7(_ data: inout Data) {
        guard let pad = data.last else { return }
        let count = Int(pad)
        guard count > 0, count <= 16, data.count >= count else { return }
        let tail = data.suffix(count)
        guard tail.allSatisfy({ $0 == pad }) else { return }
        data.removeLast(count)
    }
}

// MARK: - Linux 纯 Swift AES-128 回退
#if !canImport(CommonCrypto)
private enum PureAES128 {
    private static let sbox: [UInt8] = {
        var box = [UInt8](repeating: 0, count: 256)
        var p: UInt8 = 1
        var q: UInt8 = 1
        repeat {
            p = p ^ (p << 1) ^ ((p & 0x80) != 0 ? 0x1B : 0)
            q ^= q << 1
            q ^= q << 2
            q ^= q << 4
            if (q & 0x80) != 0 { q ^= 0x09 }
            func rotl(_ value: UInt8, _ shift: UInt8) -> UInt8 {
                (value << shift) | (value >> (8 - shift))
            }
            box[Int(p)] = q ^ rotl(q, 1) ^ rotl(q, 2) ^ rotl(q, 3) ^ rotl(q, 4) ^ 0x63
        } while p != 1
        box[0] = 0x63
        return box
    }()

    private static let invSbox: [UInt8] = {
        var box = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { box[Int(sbox[i])] = UInt8(i) }
        return box
    }()

    private static let rcon: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36]

    private static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var x = a
        var y = b
        var result: UInt8 = 0
        for _ in 0..<8 {
            if (y & 1) != 0 { result ^= x }
            let high = (x & 0x80) != 0
            x <<= 1
            if high { x ^= 0x1B }
            y >>= 1
        }
        return result
    }

    private static func subWord(_ word: UInt32) -> UInt32 {
        let b0 = UInt32(sbox[Int((word >> 24) & 0xFF)]) << 24
        let b1 = UInt32(sbox[Int((word >> 16) & 0xFF)]) << 16
        let b2 = UInt32(sbox[Int((word >> 8) & 0xFF)]) << 8
        let b3 = UInt32(sbox[Int(word & 0xFF)])
        return b0 | b1 | b2 | b3
    }

    private static func rotWord(_ word: UInt32) -> UInt32 {
        (word << 8) | (word >> 24)
    }

    private static func expandKey(_ key: [UInt8]) -> [[UInt8]] {
        var words = [UInt32](repeating: 0, count: 44)
        for i in 0..<4 {
            words[i] = (UInt32(key[i * 4]) << 24) | (UInt32(key[i * 4 + 1]) << 16) |
                       (UInt32(key[i * 4 + 2]) << 8) | UInt32(key[i * 4 + 3])
        }
        for i in 4..<44 {
            var temp = words[i - 1]
            if i % 4 == 0 {
                temp = subWord(rotWord(temp)) ^ (UInt32(rcon[i / 4 - 1]) << 24)
            }
            words[i] = words[i - 4] ^ temp
        }
        var roundKeys: [[UInt8]] = []
        for round in 0..<11 {
            var bytes = [UInt8](repeating: 0, count: 16)
            for c in 0..<4 {
                let w = words[round * 4 + c]
                bytes[c * 4] = UInt8((w >> 24) & 0xFF)
                bytes[c * 4 + 1] = UInt8((w >> 16) & 0xFF)
                bytes[c * 4 + 2] = UInt8((w >> 8) & 0xFF)
                bytes[c * 4 + 3] = UInt8(w & 0xFF)
            }
            roundKeys.append(bytes)
        }
        return roundKeys
    }

    private static func addRoundKey(_ state: inout [UInt8], _ key: [UInt8]) {
        for i in 0..<16 { state[i] ^= key[i] }
    }

    private static func invShiftRows(_ state: inout [UInt8]) {
        let copy = state
        for r in 1..<4 {
            for c in 0..<4 {
                state[c * 4 + r] = copy[((c - r + 4) % 4) * 4 + r]
            }
        }
    }

    private static func invSubBytes(_ state: inout [UInt8]) {
        for i in 0..<16 { state[i] = invSbox[Int(state[i])] }
    }

    private static func invMixColumns(_ state: inout [UInt8]) {
        for c in 0..<4 {
            let i = c * 4
            let a0 = state[i], a1 = state[i + 1], a2 = state[i + 2], a3 = state[i + 3]
            state[i] = mul(a0, 14) ^ mul(a1, 11) ^ mul(a2, 13) ^ mul(a3, 9)
            state[i + 1] = mul(a0, 9) ^ mul(a1, 14) ^ mul(a2, 11) ^ mul(a3, 13)
            state[i + 2] = mul(a0, 13) ^ mul(a1, 9) ^ mul(a2, 14) ^ mul(a3, 11)
            state[i + 3] = mul(a0, 11) ^ mul(a1, 13) ^ mul(a2, 9) ^ mul(a3, 14)
        }
    }

    private static func decryptBlock(_ block: [UInt8], roundKeys: [[UInt8]]) -> [UInt8] {
        var state = block
        addRoundKey(&state, roundKeys[10])
        for round in stride(from: 9, through: 1, by: -1) {
            invShiftRows(&state)
            invSubBytes(&state)
            addRoundKey(&state, roundKeys[round])
            invMixColumns(&state)
        }
        invShiftRows(&state)
        invSubBytes(&state)
        addRoundKey(&state, roundKeys[0])
        return state
    }

    static func decryptCBC(cipher: [UInt8], key: [UInt8], iv: [UInt8]) -> [UInt8]? {
        guard cipher.count % 16 == 0, key.count == 16, iv.count == 16 else { return nil }
        let roundKeys = expandKey(key)
        var output = [UInt8](repeating: 0, count: cipher.count)
        var previous = iv
        for offset in stride(from: 0, to: cipher.count, by: 16) {
            let block = Array(cipher[offset..<(offset + 16)])
            let decrypted = decryptBlock(block, roundKeys: roundKeys)
            for i in 0..<16 { output[offset + i] = decrypted[i] ^ previous[i] }
            previous = block
        }
        return output
    }
}
#endif