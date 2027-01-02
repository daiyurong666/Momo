import Foundation

public struct MOMResourceEntry: Sendable {
    public let path: String
    public let sha256: String
    public let encrypted: Bool
    public init(path: String, sha256: String, encrypted: Bool) {
        self.path = path
        self.sha256 = sha256
        self.encrypted = encrypted
    }
}

// 构建期生成：资源改名路径、密文哈希与每版独立密钥。
public enum MOMResourceManifest {
    public static let vaultKeyHex = "0000000000000000000000000000000000000000000000000000000000000000"
    public static let sealPath = "MOMIntegrity.seal"
    public static let entries: [String: MOMResourceEntry] = [
    ]
}
