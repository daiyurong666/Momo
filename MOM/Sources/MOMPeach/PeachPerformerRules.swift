import Foundation

/// 番号比较与规范化（对齐上游 v0.65.0：normalise_code_key / release_identity / same_release_code）。
public enum PeachCodeMatcher {
    public static func key(_ raw: String) -> String {
        PeachCodeRules.normaliseCodeKey(raw)
    }

    public static func same(_ left: String, _ right: String) -> Bool {
        PeachCodeRules.sameReleaseCode(left, right)
    }

    public static func normalized(_ raw: String) -> String {
        PeachCodeRules.normaliseCodeKey(raw)
    }

    public static func releaseIdentity(_ raw: String) -> String {
        PeachCodeRules.releaseIdentity(raw)
    }

    public static func queryVariants(_ raw: String) -> [String] {
        PeachCodeRules.codeQueryVariants(raw)
    }
}

/// 女优姓名规则（对齐 5.1 PeachPerformerRules：零宽剥离、复合名拆分、敬称折叠、字形折叠、描述性判废）。
public enum PeachPerformerRules {
    private static let descriptiveMarkers: [String] = [
        "新人", "美少女", "素人", "学生", "女子大生", "女大生", "女子学生", "女子社員",
        "看護師", "保育士", "店員", "受付嬢", "秘書", "女医", "女教師",
        "女子アナ", "アイドル", "タレント", "モデル", "現役", "人妻", "熟女", "母",
        "姉", "妹", "彼女", "妻", "娘", "愛人", "セフレ", "ギャル", "ハーフ",
        "巨乳", "爆乳", "貧乳", "美乳", "美脚", "美尻", "痴女", "レズ", "ロリ",
        "乱交", "中出し", "寝取られ", "不倫", "浮気", "主婦", "未亡人", "帰国子女",
        "身長", "身长", "身高", "人数", "募集", "限定", "無料", "初撮", "初撮り",
    ]

    private static let planningMarkers: [String] = [
        "学生", "女子大生", "女大生", "看護師", "保育士", "店員", "受付嬢", "秘書",
        "OL", "女子社員", "主婦", "人妻", "教師", "女子アナ", "女医", "歯科衛生士",
    ]

    private static let glyphMap: [Character: Character] = [
        "並": "并", "亜": "亚", "亞": "亚", "倉": "仓", "児": "儿", "凜": "凛",
        "実": "实", "實": "实", "宮": "宫", "島": "岛", "嶋": "岛", "嵐": "岚",
        "塩": "盐", "姫": "姬", "尋": "寻", "寧": "宁", "恵": "惠", "愛": "爱",
        "斎": "斋", "齋": "斋", "斉": "齐", "齊": "齐", "桜": "樱", "櫻": "樱",
        "橋": "桥", "歩": "步", "満": "满", "沢": "泽", "澤": "泽", "沖": "冲",
        "浜": "滨", "濱": "滨", "渋": "涩", "涼": "凉", "湊": "凑", "瀬": "濑",
        "瀨": "濑", "滝": "泷", "瀧": "泷", "稲": "稻", "穂": "穗", "紀": "纪",
        "紗": "纱", "結": "结", "絵": "绘", "絢": "绚", "綾": "绫", "緒": "绪",
        "織": "织", "聖": "圣", "華": "华", "葉": "叶", "蔵": "藏", "藍": "蓝",
        "蘭": "兰", "見": "见", "遠": "远", "鈴": "铃", "鳥": "鸟", "鳩": "鸠",
        "須": "须", "優": "优", "飯": "饭", "岡": "冈", "時": "时", "場": "场",
        "圓": "圆", "廣": "广", "國": "国", "學": "学", "風": "风", "樂": "乐",
        "楽": "乐", "榮": "荣", "豊": "丰", "龍": "龙", "鶴": "鹤", "蓮": "莲",
        "東": "东", "納": "纳", "樹": "树", "麗": "丽", "靜": "静", "貴": "贵",
        "藝": "艺", "歐": "欧", "慶": "庆", "遼": "辽", "兒": "儿", "園": "园",
        "塚": "冢", "広": "广", "後": "后", "栄": "荣", "條": "条", "楓": "枫",
        "潤": "润", "無": "无", "環": "环", "糸": "丝", "紅": "红", "純": "纯",
        "繭": "茧", "詩": "诗", "達": "达", "遙": "遥", "郷": "乡", "長": "长",
        "響": "响", "馬": "马", "鳳": "凤", "黒": "黑", "辺": "边", "邊": "边",
        "嶌": "岛", "髙": "高", "﨑": "崎",
    ]

    public static func trimmedName(_ name: String?) -> String? {
        guard let name else { return nil }
        var result = ""
        for scalar in name.unicodeScalars {
            if scalar.value == 0x200B || scalar.value == 0x200C || scalar.value == 0x2060 || scalar.value == 0xFEFF { continue }
            result.unicodeScalars.append(scalar)
        }
        result = result.replacingOccurrences(of: "\u{3000}", with: " ")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    public static func canonicalNameKey(_ name: String?) -> String? {
        guard let trimmed = trimmedName(name) else { return nil }
        let folded = PeachText.fullwidthToHalfwidth(trimmed)
        return folded.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").lowercased()
    }

    public static func splitCompositeName(_ name: String) -> [String] {
        let patterns = ["^([^()（）]+)\\(([^()（）]+)\\)$", "^([^()（）]+)（([^()（）]+)）$"]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = name as NSString
            guard let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges >= 3 else { continue }
            let primary = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if primary.isEmpty { return [] }
            var parts = [primary]
            let aliasBlock = ns.substring(with: match.range(at: 2))
            for raw in aliasBlock.components(separatedBy: CharacterSet(charactersIn: ",，、/／;；")) {
                let part = raw.trimmingCharacters(in: .whitespaces)
                if !part.isEmpty && !parts.contains(part) { parts.append(part) }
            }
            return parts
        }
        return [name.trimmingCharacters(in: .whitespaces)]
    }

    public static func foldHonorificName(_ name: String?) -> String? {
        guard let trimmed = trimmedName(name) else { return nil }
        for suffix in ["ちゃん", "さん"] where trimmed.hasSuffix(suffix) && trimmed.count > suffix.count {
            return trimmedName(String(trimmed.dropLast(suffix.count)))
        }
        return nil
    }

    private static func foldGlyphs(_ text: String) -> String {
        var out = ""
        var previous: Character?
        for ch in text {
            if ch == "々" || ch == "ゝ" || ch == "ゞ" {
                if let previous { out.append(previous) }
                continue
            }
            let mapped = glyphMap[ch] ?? ch
            out.append(mapped)
            previous = mapped
        }
        return out
    }

    public static func identityKey(_ name: String?) -> String? {
        guard let trimmed = trimmedName(name) else { return nil }
        let segments = splitCompositeName(trimmed)
        var primary = segments.first ?? trimmed
        if let folded = foldHonorificName(primary) { primary = folded }
        let folded = foldGlyphs(primary)
        guard let key = canonicalNameKey(folded), !key.isEmpty else { return nil }
        return PeachPerformerAliasLedger.shared.resolvedKey(forKey: key) ?? key
    }

    public static func nameSegments(_ rawName: String?) -> [String] {
        guard let trimmed = trimmedName(rawName) else { return [] }
        var result: [String] = []
        for segment in splitCompositeName(trimmed) {
            let folded = foldHonorificName(segment) ?? segment
            if !folded.isEmpty && !result.contains(folded) { result.append(folded) }
        }
        return result
    }

    public static func isDescriptiveName(_ name: String?) -> Bool {
        guard let name, !name.isEmpty else { return true }
        if name.count > 127 { return true }
        if name.contains("!") || name.contains("！") { return true }
        if name.range(of: "(^|\\s)OL(\\s|$)", options: .regularExpression) != nil { return true }
        if descriptiveMarkers.contains(where: { name.contains($0) }) { return true }
        if name.range(of: "[0-9０-９]{2,4}\\s*(cm|CM|㎝|人|名|歳|岁)", options: .regularExpression) != nil { return true }
        return false
    }

    public static func isPlanningAlias(_ rawName: String?) -> Bool {
        guard let trimmed = trimmedName(rawName), isDescriptiveName(trimmed) else { return false }
        guard trimmed.range(of: "[0-9０-９]{1,2}\\s*(歳|岁)", options: .regularExpression) != nil else { return false }
        return planningMarkers.contains(where: { trimmed.contains($0) })
    }

    public static func stageNameFromRawName(_ rawName: String?) -> String? {
        guard var trimmed = trimmedName(rawName) else { return nil }
        if trimmed.hasSuffix("ちゃん") || trimmed.hasSuffix("さん") { return nil }
        if let slash = trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "/／")) {
            trimmed = String(trimmed[..<slash.lowerBound])
        }
        trimmed = trimmed.replacingOccurrences(of: "^[0-9０-９]{1,2}\\s*(歳|岁)[\\s　]*", with: "", options: .regularExpression)
        guard let result = trimmedName(trimmed), !isDescriptiveName(result) else { return nil }
        return result
    }

    public static func isShortSingleName(_ name: String?) -> Bool {
        guard let trimmed = trimmedName(name) else { return true }
        if trimmed.count <= 2 { return true }
        if trimmed.count <= 3 {
            return trimmed.unicodeScalars.allSatisfy { ($0.value >= 0x3040 && $0.value <= 0x30FF) || ($0.value >= 0xFF66 && $0.value <= 0xFF9F) }
        }
        return false
    }

    public static func sanitizedNames(_ names: [String]) -> [String] {
        var result: [String] = []
        var seenKeys = Set<String>()
        for raw in names {
            let cleaned = stageNameFromRawName(raw) ?? trimmedName(raw) ?? ""
            guard !cleaned.isEmpty, !isDescriptiveName(cleaned), !isPlanningAlias(cleaned) else { continue }
            let key = identityKey(cleaned) ?? cleaned.lowercased()
            if seenKeys.contains(key) { continue }
            seenKeys.insert(key)
            if !result.contains(cleaned) { result.append(cleaned) }
        }
        return result
    }

    public static func preferredDisplayName(_ aliases: [String]) -> String? {
        let names = aliases.compactMap { trimmedName($0) }
        if let first = names.first, let key = identityKey(first), let ledgerName = PeachPerformerAliasLedger.shared.preferredDisplayName(forKey: key), !ledgerName.isEmpty {
            return ledgerName
        }
        if let chinese = names.first(where: { $0.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF } }) { return chinese }
        if let kana = names.first(where: { $0.unicodeScalars.contains { ($0.value >= 0x3040 && $0.value <= 0x30FF) } }) { return kana }
        return names.first
    }
}