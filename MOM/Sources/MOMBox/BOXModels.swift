import Foundation
import MOMSecurity

// MARK: - BOX（WeBox 0.2.4）独立模块数据模型

public enum BOXModuleInfo {
    public static let name = "BOX"
    public static let format = "box"
    public static let runtime = "jsc-webox-0.2.4"
    public static let maxTextBytes = 2 * 1024 * 1024
    public static let maxSourceBytes = 3 * 1024 * 1024
}

public enum BOXError: LocalizedError, Equatable {
    case empty
    case tooLarge(String)
    case unsupported(String)
    case invalidFormat(String)
    case invalidSource(String)
    case invalidManifest(String)
    case decryptFailed(String)
    case noSources
    case network(String)
    case runtime(String)

    public var errorDescription: String? {
        switch self {
        case .empty: return "订阅内容为空"
        case .tooLarge(let text): return text
        case .unsupported(let text): return text
        case .invalidFormat(let text): return text
        case .invalidSource(let text): return text
        case .invalidManifest(let text): return text
        case .decryptFailed(let text): return "BOX 加密脚本解密失败：\(text)"
        case .noSources: return "没有可安装的 BOX 内容源"
        case .network(let text): return "网络请求失败：\(text)"
        case .runtime(let text): return "BOX 运行时失败：\(text)"
        }
    }
}

/// WeBox 订阅合集（version 1）里的一个来源条目。
public struct BOXSourceEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String { url }
    public var name: String
    public var url: String
    public var type: String
    public var logo: String?
    public var enabled: Bool?
    public var userAgent: String?

    public init(name: String, url: String, type: String = "js", logo: String? = nil, enabled: Bool? = true, userAgent: String? = nil) {
        self.name = name
        self.url = url
        self.type = type
        self.logo = logo
        self.enabled = enabled
        self.userAgent = userAgent
    }
}

/// WeBox 订阅合集解析结果。
public struct BOXSourceCollection: Codable, Sendable {
    public var version: Int?
    public var name: String?
    public var sources: [BOXSourceEntry]
    public var warnings: [String]?

    public init(version: Int? = 1, name: String? = nil, sources: [BOXSourceEntry], warnings: [String]? = nil) {
        self.version = version
        self.name = name
        self.sources = sources
        self.warnings = warnings
    }
}

/// 从 `WeBox.define` / `__wbMetadata()` 得到的模块清单。
public struct BOXModuleManifest: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var version: String
    public var apiVersion: String
    public var requires: [String]
    public var category: String
    public var icon: String?
    public var allowHttp: Bool?
    public var hasSearch: Bool?
    public var supportsLogin: Bool?

    public init(id: String, title: String, version: String, apiVersion: String, requires: [String] = [], category: String = "js", icon: String? = nil, allowHttp: Bool? = nil, hasSearch: Bool? = nil, supportsLogin: Bool? = nil) {
        self.id = id
        self.title = title
        self.version = version
        self.apiVersion = apiVersion
        self.requires = requires
        self.category = category
        self.icon = icon
        self.allowHttp = allowHttp
        self.hasSearch = hasSearch
        self.supportsLogin = supportsLogin
    }

    public var categoryLabel: String {
        switch category.lowercased() {
        case "js": return "JS 内容源"
        case "live": return "直播"
        case "podcast": return "播客"
        case "radio": return "电台"
        default: return category.uppercased()
        }
    }
}

/// 已安装的 BOX 内容源（对应 WeBox `modules.json` 中的一条）。
public struct BOXInstalledModule: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var version: String
    public var apiVersion: String
    public var category: String
    public var requires: [String]
    public var icon: String?
    public var fileName: String
    public var subscriptionID: String
    public var sourceURL: String
    public var installedAt: Date
    public var enabled: Bool

    public init(manifest: BOXModuleManifest, fileName: String, subscriptionID: String, sourceURL: String, installedAt: Date = Date()) {
        self.id = manifest.id
        self.title = manifest.title
        self.version = manifest.version
        self.apiVersion = manifest.apiVersion
        self.category = manifest.category
        self.requires = manifest.requires
        self.icon = manifest.icon
        self.fileName = fileName
        self.subscriptionID = subscriptionID
        self.sourceURL = sourceURL
        self.installedAt = installedAt
        self.enabled = true
    }

    public var categoryLabel: String { BOXModuleManifest(id: id, title: title, version: version, apiVersion: apiVersion, requires: requires, category: category, icon: icon).categoryLabel }
}

/// 发现-订阅中的一个 BOX 订阅（独立于 Hub JSON 订阅的索引与目录）。
public struct BOXSubscription: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var summary: String
    public var moduleIDs: [String]
    public var sourceCount: Int
    public var importedAt: Date
    public var rawFileName: String?
    public var format: String

    public init(id: String, name: String, version: String = "1", summary: String, moduleIDs: [String], sourceCount: Int, importedAt: Date = Date(), rawFileName: String? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.summary = summary
        self.moduleIDs = moduleIDs
        self.sourceCount = sourceCount
        self.importedAt = importedAt
        self.rawFileName = rawFileName
        self.format = BOXModuleInfo.format
    }

    public var formatLabel: String { "BOX" }
}

public struct BOXImportResult: Sendable {
    public let subscription: BOXSubscription
    public let installed: [BOXInstalledModule]
    public let skipped: [String]

    public init(subscription: BOXSubscription, installed: [BOXInstalledModule], skipped: [String]) {
        self.subscription = subscription
        self.installed = installed
        self.skipped = skipped
    }
}

// MARK: - WBXJS1 加密容器

public enum BOXDecryptor {
    /// 与 WeBox `j43.c` 一致：忽略首尾 BOM 与空白后，前缀为不区分大小写的 `WBXJS` 且第 6 个字符为数字。
    public static func encryptedVersion(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r\n"))
        let scalars = Array(trimmed.unicodeScalars)
        guard scalars.count >= 6 else { return nil }
        let head = String(String.UnicodeScalarView(scalars[0..<5])).uppercased()
        guard head == "WBXJS" else { return nil }
        let digit = scalars[5].value
        guard digit >= 48, digit <= 57 else { return nil }
        return String(Character(scalars[5]))
    }

    public static func isEncryptedScript(_ text: String) -> Bool {
        encryptedVersion(text) != nil
    }

    public static func resourceURL(_ name: String, _ ext: String) -> URL? {
        // SwiftPM `.process("Resources")` 会把 BOXRuntime 下的文件扁平化到 bundle 根目录；
        // 同时保留旧布局的 BOXRuntime 子目录回退，兼容不同构建方式。
        if let url = Bundle.module.url(forResource: name, withExtension: ext) { return url }
        return Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "BOXRuntime")
    }

    public static func resourceData(_ name: String, _ ext: String) -> Data? {
        if let secure = MOMResourceVault.data("box/\(name).\(ext)"), !secure.isEmpty {
            return secure
        }
        guard let url = resourceURL(name, ext) else { return nil }
        return try? Data(contentsOf: url)
    }

    public static func keyTable() -> [String: String] {
        guard let data = resourceData("webox-script-keys", "json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return object
    }

    public static func decryptScriptSource(_ source: String) throws -> String {
        let trimmed = source.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r\n"))
        let scalars = Array(trimmed.unicodeScalars)
        guard scalars.count >= 7 else { throw BOXError.invalidSource("不是 WeBox 加密脚本容器") }
        let head = String(String.UnicodeScalarView(scalars[0..<5])).uppercased()
        guard head == "WBXJS", scalars[5].value >= 48, scalars[5].value <= 57, scalars[6].value == 46 else {
            throw BOXError.invalidSource("不是 WeBox 加密脚本容器")
        }
        let version = String(Character(scalars[5]))
        guard version == "1" else { throw BOXError.unsupported("此 WeBox 版本不支持 WBXJS\(version) 加密脚本") }
        // WeBox `j43.b` 会移除容器正文中的空白后再做 Base64URL 严格校验。
        let container = String(String.UnicodeScalarView(scalars[7...])).filter { !$0.isWhitespace }
        let validBase64URL = container.unicodeScalars.allSatisfy { value in
            (value.value >= 65 && value.value <= 90)
                || (value.value >= 97 && value.value <= 122)
                || (value.value >= 48 && value.value <= 57)
                || value.value == 45 || value.value == 95
        }
        guard !container.isEmpty, validBase64URL, let raw = decodeBase64URL(container) else {
            throw BOXError.decryptFailed("Base64URL 结构无效")
        }
        // 与 WeBox 保持同一容器边界：原始字节 30 B ≤ len < 2,097,182 B。
        guard raw.count >= 30, raw.count < 2_097_182 else {
            throw BOXError.decryptFailed("容器长度不在 30 B–2 MB 范围内")
        }
        let bytes = [UInt8](raw)
        let keyID = bytes[0]
        guard let keyBase64 = keyTable()[String(keyID)],
              let keyData = Data(base64Encoded: keyBase64), keyData.count == 32 else {
            throw BOXError.decryptFailed("不支持的密钥编号或密钥无效")
        }
        let nonce = Data(bytes[1..<13])
        let tag = Data(bytes[(bytes.count - 16)..<bytes.count])
        let cipher = Data(bytes[13..<(bytes.count - 16)])
        guard !cipher.isEmpty, cipher.count <= BOXModuleInfo.maxTextBytes else {
            throw BOXError.decryptFailed("密文长度不在有效范围内")
        }
        var aad = Data("WBXJS1.".utf8)
        aad.append(keyID)
        do {
            let key = AESGCMKey(data: keyData)
            let plain = try AESGCMOpen(key: key, nonce: nonce, cipher: cipher, tag: tag, aad: aad)
            guard !plain.isEmpty, plain.count <= BOXModuleInfo.maxTextBytes else {
                throw BOXError.decryptFailed("明文长度不在有效范围内")
            }
            guard let text = String(data: plain, encoding: .utf8) else { throw BOXError.decryptFailed("明文不是合法 UTF-8") }
            return text
        } catch let error as BOXError {
            throw error
        } catch {
            throw BOXError.decryptFailed("GCM 认证失败：密文损坏或密钥不匹配")
        }
    }

    private static func decodeBase64URL(_ text: String) -> Data? {
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 2 { standard += "==" }
        else if remainder == 3 { standard += "=" }
        else if remainder != 0 { return nil }
        return Data(base64Encoded: standard)
    }
}

// CryptoKit wrapper kept behind conditional import so parse-only builds on Linux remain valid.
#if canImport(CryptoKit)
import CryptoKit
private typealias AESGCMKey = SymmetricKey
private func AESGCMOpen(key: SymmetricKey, nonce: Data, cipher: Data, tag: Data, aad: Data) throws -> Data {
    let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: cipher, tag: tag)
    return try AES.GCM.open(box, using: key, authenticating: aad)
}
#else
private struct AESGCMKey { let data: Data; init(data: Data) { self.data = data } }
private func AESGCMOpen(key: AESGCMKey, nonce: Data, cipher: Data, tag: Data, aad: Data) throws -> Data { throw BOXError.decryptFailed("平台缺少 CryptoKit") }
#endif