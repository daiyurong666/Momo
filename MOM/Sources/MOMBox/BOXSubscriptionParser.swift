import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - 订阅类型识别与解析（hub 与 BOX 严格隔离）

public enum BOXParsedInput: Sendable {
    case collection(BOXSourceCollection)
    case singleScript(source: String, sourceURL: String?, name: String?)
}

public enum BOXSubscriptionParser {
    /// 返回非 nil 表示这是一份 BOX / WeBox 输入，必须交给 MOMBox 导入，不能走 Hub JSON。
    public static func detect(_ data: Data, sourceHint: String = "") -> String? {
        guard !data.isEmpty else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r\n"))
        guard !trimmed.isEmpty else { return nil }
        if BOXDecryptor.isEncryptedScript(trimmed) { return "box" }
        if trimmed.contains("WeBox.define") || trimmed.contains("WeBox . define") || trimmed.contains("WidgetMetadata") {
            return "box"
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            guard let object = try? JSONSerialization.jsonObject(with: data), let dict = object as? [String: Any] else { return nil }
            // hub JSON 单源包有 manifest / schemaVersion / code，优先判定为 hub，避免误判成 BOX。
            if dict["manifest"] != nil || dict["schemaVersion"] != nil {
                return nil
            }
            if dict["sources"] != nil || dict["vods"] != nil || dict["widgets"] != nil {
                return "box"
            }
            if dict["vod_node"] != nil || dict["category"] != nil {
                return "box"
            }
        }
        return nil
    }

    public static func parse(_ data: Data, baseURL: URL? = nil, sourceHint: String = "") throws -> BOXParsedInput {
        guard !data.isEmpty else { throw BOXError.empty }
        if data.count > BOXModuleInfo.maxSourceBytes, !(String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") ?? false) {
            throw BOXError.tooLarge("文件超过 3 MB 限制")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw BOXError.invalidFormat("订阅文件不是 UTF-8 文本")
        }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r\n"))
        guard !trimmed.isEmpty else { throw BOXError.empty }
        if BOXDecryptor.isEncryptedScript(trimmed) || trimmed.contains("WeBox.define") || trimmed.contains("WeBox . define") || trimmed.contains("WidgetMetadata") {
            let name = sourceHint.isEmpty ? nil : ((sourceHint as NSString).lastPathComponent as NSString).deletingPathExtension
            return .singleScript(source: trimmed, sourceURL: baseURL?.absoluteString, name: name)
        }
        if trimmed.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: data), let dict = object as? [String: Any] {
            if dict["vod_node"] != nil && dict["category"] != nil {
                throw BOXError.unsupported("JSON 网页规则（vod_node/category）已停用，请导入 JS 内容源或 WeBox 来源合集")
            }
            if let rawSources = dict["sources"] as? [[String: Any]] {
                if let version = dict["version"] as? NSNumber, version.doubleValue != 1.0 {
                    throw BOXError.unsupported("该来源清单版本暂不支持（仅支持 version 1），请更新来源")
                }
                var entries: [BOXSourceEntry] = []
                var warnings: [String] = []
                for item in rawSources {
                    let rawType = ((item["type"] as? String) ?? "js").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let rawURL = (item["url"] as? String) ?? ""
                    guard let resolved = resolveURL(rawURL, base: baseURL), !resolved.isEmpty else {
                        warnings.append("跳过无效地址来源：\(item["name"] as? String ?? "未命名来源")")
                        continue
                    }
                    let rawLogo = (item["logo"] as? String) ?? ""
                    let logo = resolveURL(rawLogo, base: baseURL)
                    let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let enabled = (item["enabled"] as? Bool) ?? true
                    let entry = BOXSourceEntry(name: (name?.isEmpty == false ? name! : "未命名来源"), url: resolved, type: rawType, logo: logo, enabled: enabled)
                    entries.append(entry)
                }
                guard entries.count <= 100 else { throw BOXError.unsupported("来源合集最多支持 100 项") }
                let name = (dict["name"] as? String) ?? collectionName(from: baseURL, fallback: sourceHint)
                return .collection(BOXSourceCollection(version: 1, name: name, sources: entries, warnings: warnings.isEmpty ? nil : warnings))
            }
            if let rawVods = dict["vods"] as? [[String: Any]] {
                var entries: [BOXSourceEntry] = []
                var warnings: [String] = []
                for item in rawVods {
                    let title = (item["title"] as? String) ?? "未命名来源"
                    let rawURL = (item["url"] as? String) ?? ""
                    guard let resolved = resolveURL(rawURL, base: baseURL), !resolved.isEmpty else {
                        warnings.append("跳过无效地址来源：\(title)")
                        continue
                    }
                    if item["userAgent"] != nil {
                        warnings.append("\(title)：旧版合集暂不支持自定义 User-Agent")
                        continue
                    }
                    let type = (item["type"] as? NSNumber)?.intValue ?? -1
                    if type == 8 {
                        warnings.append("\(title)：JSON 网页规则已停用，请使用 JS 内容源")
                        continue
                    }
                    let mapped: String
                    switch type {
                    case 0, 1: mapped = "js"
                    case 11: mapped = "m3u"
                    default:
                        warnings.append("\(title)：不支持的旧版类型 \(type)")
                        continue
                    }
                    entries.append(BOXSourceEntry(name: title, url: resolved, type: mapped, enabled: true))
                }
                let name = (dict["name"] as? String) ?? collectionName(from: baseURL, fallback: sourceHint)
                return .collection(BOXSourceCollection(version: 1, name: name, sources: entries, warnings: warnings.isEmpty ? nil : warnings))
            }
            if let rawWidgets = dict["widgets"] as? [[String: Any]] {
                var entries: [BOXSourceEntry] = []
                for item in rawWidgets {
                    let rawURL = (item["url"] as? String) ?? ""
                    guard let resolved = resolveURL(rawURL, base: baseURL), !resolved.isEmpty else { continue }
                    let title = (item["title"] as? String) ?? (item["id"] as? String) ?? "未命名模块"
                    entries.append(BOXSourceEntry(name: title, url: resolved, type: "js", enabled: true))
                }
                let name = (dict["name"] as? String) ?? collectionName(from: baseURL, fallback: sourceHint)
                return .collection(BOXSourceCollection(version: 1, name: name, sources: entries))
            }
        }
        throw BOXError.invalidFormat("未识别的 BOX 内容：需要 WeBox 来源合集 JSON、WeBox.define JS 或 WBXJS1 加密脚本（.enc）")
    }

    private static func resolveURL(_ raw: String, base: URL?) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed), direct.scheme != nil { return direct.absoluteString }
        if let base, let relative = URL(string: trimmed, relativeTo: base)?.absoluteURL.absoluteString { return relative }
        return nil
    }

    private static func collectionName(from base: URL?, fallback: String) -> String {
        if let base, !base.lastPathComponent.isEmpty {
            let ns = (base.lastPathComponent as NSString).deletingPathExtension
            if !ns.isEmpty && ns != "source" { return ns }
        }
        if !fallback.isEmpty {
            if let url = URL(string: fallback), let host = url.host { return host }
            let ns = (fallback as NSString).lastPathComponent as NSString
            let base = ns.deletingPathExtension
            if !base.isEmpty { return base }
        }
        return "WeBox 来源合集"
    }
}

public enum BOXHash {
    public static func stable(_ text: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(hash, radix: 16)
        #endif
    }

    public static func short(_ text: String, length: Int = 16) -> String {
        String(stable(text).prefix(length))
    }
}