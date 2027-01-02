import Foundation
import MOMSecurity

/// 体裁标签投影（加载随包的 PeachGenreTaxonomy.json，生成 NFO <tag> 与筛选标签）。
public final class PeachGenreTaxonomy {
    public static let shared = PeachGenreTaxonomy()

    private var content: [String: String] = [:]
    private var nonContent = Set<String>()
    private var nonContentPatterns: [NSRegularExpression] = []
    private var dropped = Set<String>()
    private var aliases: [String: String] = [:]
    private var loaded = false

    private init() {
        load()
    }

    private func load() {
        let secureData = MOMResourceVault.data("data/PeachGenreTaxonomy")
        let legacyData: Data? = Bundle.main.url(forResource: "PeachGenreTaxonomy", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
        guard let data = secureData ?? legacyData,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            PeachLog("流派映射表缺失：PeachGenreTaxonomy.json（NFO 标签将按原串写出）")
            return
        }
        if let rawContent = root["content"] as? [String: Any] {
            for (key, value) in rawContent {
                if let text = value as? String, !text.isEmpty {
                    content[normalize(key)] = clean(text)
                }
            }
        }
        if let rawAliases = root["aliases"] as? [String: Any] {
            for (key, value) in rawAliases {
                if let text = value as? String, !text.isEmpty { aliases[normalize(key)] = text }
            }
        }
        if let rawDropped = root["dropped"] as? [String] {
            dropped = Set(rawDropped.map { normalize($0) })
        }
        if let rawNonContent = root["nonContent"] as? [String] {
            nonContent = Set(rawNonContent.map { normalize($0) })
        }
        if let patterns = root["nonContentPatterns"] as? [String] {
            nonContentPatterns = patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        }
        loaded = true
    }

    private func normalize(_ raw: String) -> String {
        let text = raw.precomposedStringWithCompatibilityMapping
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").lowercased()
    }

    private func clean(_ raw: String) -> String {
        let text = raw.precomposedStringWithCompatibilityMapping
        var result = ""
        for scalar in text.unicodeScalars {
            if scalar.value == 0x200B || scalar.value == 0x200C || scalar.value == 0x200D || scalar.value == 0xFEFF { continue }
            result.unicodeScalars.append(scalar)
        }
        return result.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func isNonContent(_ raw: String) -> Bool {
        let key = normalize(raw)
        if key.isEmpty { return false }
        if nonContent.contains(key) { return true }
        let ns = key as NSString
        return nonContentPatterns.contains { $0.firstMatch(in: key, range: NSRange(location: 0, length: ns.length)) != nil }
    }

    public func displayTags(for genreString: String) -> [String] {
        guard !genreString.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: ",，、·/／|；;\n")
        let parts = genreString.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "未分类" && $0 != "待刮削" }
        var result: [String] = []
        for part in parts {
            if isNonContent(part) { continue }
            let key = normalize(part)
            if dropped.contains(key) { continue }
            var tag: String
            if let mapped = content[key] {
                tag = mapped
            } else if let alias = aliases[key] {
                tag = alias
            } else {
                tag = clean(part)
            }
            if tag.isEmpty { continue }
            if isNonContent(tag) || dropped.contains(normalize(tag)) { continue }
            if !result.contains(tag) { result.append(tag) }
        }
        return result
    }

    public var isLoaded: Bool { loaded }
}