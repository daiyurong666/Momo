import Foundation

// 构建期生成：明文在构建期加密为字节表，运行时按需解码；发布时本文件由 prepare_build.py 重写。
public enum MOMSecureConfig {
    @inline(never) public static func cloudBaseURLString() -> String {
        _decode([75,58,82,128,248,88,57,176,17,125,221,79,223,184,210,99,91,31,24,227,248,37,115,65,10,91], [121,231,222,183,29,135,34,28,171,41,215,152,190,139,25,235], 79)
    }
    @inline(never) public static func cloudFallbackURLString() -> String {
        _decode([145,141,1,174,124,95,154,18,106,174,241,219,148,151,231,59,88,151,214,253,241,69,91,89,188], [163,103,151,248,44,222,71,76,101,106,155,242,112,62,134,5], 68)
    }
    @inline(never) public static func hubBaseURL() -> String {
        _decode([237,170,43,39,236,233,209,19,234,222,175,253,33,43,21,222,150,208,28,216,27,150,173], [223,54,41,83,13,243,80,0,72,243,43,167,89,195,120,29], 142)
    }
    @inline(never) public static func updateRepository() -> String {
        _decode([223,243,106,61,48,205,121,63,203,135,157,221,28,155,232,174,36], [225,141,231,237,43,140,238,236,46,246,167,58,165,141,167,38], 197)
    }
    @inline(never) public static func hubAccessKey() -> String {
        _decode([70,27,169,137,6,15,91,218,220,146,32,53,167,170,218,90,87,37,140,176,109,59,6,210,197,195,32,71,154,130,243,93,95,25,174,163,52], [116,150,178,232,195,64,142,220,119,204,235,136,246,103,154,241], 144)
    }
    @inline(never) static func _decode(_ a: [UInt8], _ b: [UInt8], _ m: Int) -> String {
        guard !a.isEmpty, !b.isEmpty else { return "" }
        var out = [UInt8](repeating: 0, count: a.count)
        for i in 0..<a.count {
            out[i] = a[i] ^ b[i % b.count] ^ UInt8((i * m + 0x5A) & 0xFF)
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }
}
