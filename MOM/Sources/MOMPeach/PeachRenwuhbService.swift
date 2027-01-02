import Foundation
import MOMSecurity

/// 人物汇女优资料库（对齐 5.1 PeachRenwuhbService）：
/// 随包 7,055 条索引定位 slug，再抓取资料页解析生日/身高/三围/简介/别名。
public final class PeachRenwuhbService {
    public static let shared = PeachRenwuhbService()

    public struct Entry: Sendable {
        public var slug: String
        public var name: String
        public var alt: String
        public var englishName: String
        public var imageURL: String
    }

    private let lock = PeachLock()
    private var entries: [Entry] = []
    private var entriesByKey: [String: Entry] = [:]
    private var profileCache: [String: PeachActressProfile] = [:]
    private var loaded = false

    private init() {}

    private func key(_ value: String) -> String {
        let lower = value.lowercased()
        let drop = CharacterSet(charactersIn: " \t\r\n-_.·・/／|()（）[]【】,，.。:：;；'\"“”‘’")
        return lower.unicodeScalars.filter { !drop.contains($0) }.map(String.init).joined()
    }

    private func ensureLoaded() {
        lock.lock()
        if loaded { lock.unlock(); return }
        loaded = true
        lock.unlock()

        var found: [Entry] = []
        var byKey: [String: Entry] = [:]
        let candidates: [URL] = [
            Bundle.main.url(forResource: "renwuhb-index", withExtension: "json"),
            Bundle.main.resourceURL?.appendingPathComponent("renwuhb-index.json"),
        ].compactMap { $0 }
        var data: Data? = MOMResourceVault.data("data/renwuhb-index")
        if data?.isEmpty != false {
            data = nil
            for url in candidates {
                if let d = try? Data(contentsOf: url), !d.isEmpty { data = d; break }
            }
        }
        guard let data, let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            PeachLog("人物汇索引读取失败（随包资源缺失）")
            return
        }
        for item in raw {
            guard let slug = item["slug"] as? String, !slug.isEmpty else { continue }
            let entry = Entry(
                slug: slug,
                name: item["name"] as? String ?? "",
                alt: (item["jp"] as? String) ?? (item["alt"] as? String) ?? "",
                englishName: item["en"] as? String ?? "",
                imageURL: (item["image"] as? String) ?? (item["img"] as? String) ?? ""
            )
            found.append(entry)
            for candidate in [entry.name, entry.alt, entry.englishName, entry.slug] {
                let k = key(candidate)
                if !k.isEmpty && byKey[k] == nil { byKey[k] = entry }
            }
        }
        lock.lock()
        entries = found
        entriesByKey = byKey
        lock.unlock()
        PeachLog("人物汇索引就绪 entries=\(found.count)")
    }

    public func entry(forName name: String) -> Entry? {
        ensureLoaded()
        let k = key(name)
        guard !k.isEmpty else { return nil }
        lock.lock()
        let direct = entriesByKey[k]
        let all = entries
        lock.unlock()
        if let direct { return direct }
        for segment in PeachPerformerRules.nameSegments(name) {
            let sk = key(segment)
            if !sk.isEmpty {
                lock.lock()
                let hit = entriesByKey[sk]
                lock.unlock()
                if let hit { return hit }
            }
        }
        var best: Entry?
        var bestDistance = Int.max
        for entry in all {
            for candidate in [entry.name, entry.alt, entry.englishName] {
                let ck = key(candidate)
                guard !ck.isEmpty else { continue }
                guard ck.contains(k) || k.contains(ck) else { continue }
                let distance = abs(ck.count - k.count)
                if distance < bestDistance { best = entry; bestDistance = distance }
            }
        }
        return bestDistance <= 6 ? best : nil
    }

    private func preview(for entry: Entry, query: String) -> PeachActressProfile {
        let display = entry.alt.isEmpty ? (entry.name.isEmpty ? query : entry.name) : entry.alt
        var aliases: [String] = []
        for value in [query, entry.name, entry.englishName] where !value.isEmpty && value != display && !aliases.contains(value) {
            aliases.append(value)
        }
        return PeachActressProfile(
            slug: entry.slug,
            name: display,
            aliases: aliases,
            avatarURL: entry.imageURL,
            source: "renwuhb"
        )
    }

    private static func plainText(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "<br", with: "\n<br", options: [.caseInsensitive])
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        text = PeachText.decodeHTMLEntities(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstGroup(_ pattern: String, in text: String, group: Int = 1) -> String {
        guard !text.isEmpty, let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return "" }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > group, match.range(at: group).location != NSNotFound else { return "" }
        return ns.substring(with: match.range(at: group))
    }

    private static func firstInteger(_ text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: "[0-9]+", options: []) else { return 0 }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return 0 }
        return Int(ns.substring(with: match.range)) ?? 0
    }

    public func profile(forName rawName: String) async -> PeachActressProfile? {
        let name = PeachPerformerRules.trimmedName(rawName) ?? rawName
        guard !name.isEmpty, let entry = entry(forName: name) else { return nil }
        lock.lock()
        if let cached = profileCache[entry.slug] { lock.unlock(); return cached }
        lock.unlock()
        let seed = preview(for: entry, query: name)
        let detailURL = "https://www.renwuhb.com/person/\(entry.slug)"
        guard let response = try? await PeachHTTPClient.shared.fetch(
            urlString: detailURL,
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                "Accept": "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8",
                "Referer": "https://www.renwuhb.com/",
            ],
            timeout: 8
        ), response.statusCode == 200, response.text.count >= 500 else {
            return seed
        }
        let parsed = parseProfile(html: response.text, fallback: seed)
        if let parsed, !parsed.name.isEmpty {
            lock.lock(); profileCache[entry.slug] = parsed; lock.unlock()
            return parsed
        }
        return seed
    }

    public func parseProfile(html: String, fallback: PeachActressProfile) -> PeachActressProfile? {
        guard !html.isEmpty else { return nil }
        var block = Self.firstGroup("<div class=\"profile\">([\\s\\S]*?)<div class=\"tabs\">", in: html)
        if block.isEmpty { block = html }
        let portrait = Self.firstGroup("<div class=\"portrait\">\\s*<img[^>]+src=\"([^\"]+)\"", in: block)
        let english = Self.plainText(Self.firstGroup("<span class=\"name-en\">([\\s\\S]*?)</span>", in: block))
        let chinese = Self.plainText(Self.firstGroup("<span class=\"name-chinese\">([\\s\\S]*?)</span>", in: block))
        let real = Self.plainText(Self.firstGroup("<span class=\"name-real\">([\\s\\S]*?)</span>", in: block))
        let aliasLine = Self.plainText(Self.firstGroup("<div class=\"en\">([\\s\\S]*?)</div>", in: block))
        let bio = Self.plainText(Self.firstGroup("<p class=\"bio\">([\\s\\S]*?)</p>", in: block))

        var facts: [String: String] = [:]
        if let regex = try? NSRegularExpression(pattern: "<div class=\"fact\"><b>([\\s\\S]*?)</b>([\\s\\S]*?)</div>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = block as NSString
            for match in regex.matches(in: block, options: [], range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges >= 3 {
                let label = Self.plainText(ns.substring(with: match.range(at: 1)))
                let value = Self.plainText(ns.substring(with: match.range(at: 2)))
                if !label.isEmpty && !value.isEmpty && facts[label] == nil { facts[label] = value }
            }
        }

        var jsonName = "", jsonImage = "", jsonBirthday = "", jsonJob = ""
        var jsonAliases: [String] = []
        if let regex = try? NSRegularExpression(pattern: "<script type=\"application/ld\\+json\">([\\s\\S]*?)</script>", options: [.caseInsensitive]) {
            let ns = html as NSString
            for match in regex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges >= 2 {
                let jsonText = ns.substring(with: match.range(at: 1))
                guard let data = jsonText.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (obj["@type"] as? String) == "Person" else { continue }
                if let value = obj["name"] as? String { jsonName = value }
                if let value = obj["image"] as? String { jsonImage = value }
                if let value = obj["birthDate"] as? String { jsonBirthday = value }
                if let value = obj["jobTitle"] as? String { jsonJob = value }
                if let list = obj["alternateName"] as? [String] { jsonAliases.append(contentsOf: list.filter { !$0.isEmpty }) }
            }
        }

        let japaneseName = !real.isEmpty ? real : (!jsonName.isEmpty ? jsonName : fallback.name)
        var finalChinese = !chinese.isEmpty ? chinese : ""
        if finalChinese.isEmpty {
            for alias in jsonAliases where alias != japaneseName {
                let hasHan = alias.range(of: "[\\u4e00-\\u9fff]", options: .regularExpression) != nil
                let hasKana = alias.range(of: "[ぁ-んァ-ヶ]", options: .regularExpression) != nil
                if hasHan && !hasKana { finalChinese = alias; break }
            }
        }
        var finalEnglish = !english.isEmpty ? english : ""
        if finalEnglish.isEmpty { finalEnglish = jsonAliases.first { $0.range(of: "^[A-Za-z .'-]+$", options: .regularExpression) != nil } ?? "" }
        let displayName = !japaneseName.isEmpty ? japaneseName : (!finalChinese.isEmpty ? finalChinese : fallback.name)
        guard !displayName.isEmpty else { return nil }

        var aliases = fallback.aliases
        for value in [finalChinese, finalEnglish] + jsonAliases where !value.isEmpty && value != displayName && !aliases.contains(value) {
            aliases.append(value)
        }
        let measurements = facts["三围"] ?? ""
        let height = facts["身高"] ?? ""
        var profile = fallback
        profile.name = displayName
        profile.aliases = aliases
        profile.avatarURL = !portrait.isEmpty ? portrait : (!jsonImage.isEmpty ? jsonImage : fallback.avatarURL)
        profile.bio = !bio.isEmpty ? bio : fallback.bio
        profile.birthday = !(facts["生日"] ?? "").isEmpty ? (facts["生日"] ?? "") : jsonBirthday
        profile.height = height
        profile.measurements = measurements
        profile.country = facts["出生地"] ?? fallback.country
        profile.debut = ""
        profile.source = "renwuhb"
        if profile.slug.isEmpty { profile.slug = fallback.slug }
        _ = jsonJob
        _ = aliasLine
        return profile
    }
}