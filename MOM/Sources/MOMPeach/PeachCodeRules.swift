import Foundation

// MARK: - Peach 番号规则（移植自上游 peach-mitao/peach v0.65.0 src/peach/catalog_rules.py）
//
// 这一层只做纯规则，不访问网络、数据库或设置存储：
// 1. releaseCodeFromFilename / releaseCodeFromText：从文件名或文本里识别番号；
// 2. normaliseCodeKey：展示、缓存键的规范写法；
// 3. releaseIdentity / sameReleaseCode：跨来源判断两个写法是否同一部作品；
// 4. codeQueryVariants：只生成搜索词，返回结果仍必须用 sameReleaseCode 复核；
// 5. validateProviderCode / scrapesAsJav：刮削前的番号闸门。

public struct PeachCodePatternError: Error, LocalizedError, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

private func pcRegex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    do {
        return try NSRegularExpression(pattern: pattern, options: options)
    } catch {
        // 所有内置规则都在下面用字面量写出，编译失败属于开发期错误；用 fatalError 让测试立即暴露。
        fatalError("PeachCodeRules invalid regex: \(pattern) — \(error)")
    }
}

private func pcFullMatch(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
    let ns = text as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let match = regex.firstMatch(in: text, options: [], range: full), match.range == full else { return nil }
    return match
}

private func pcFirstMatch(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
    let ns = text as NSString
    return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length))
}

private func pcGroup(_ match: NSTextCheckingResult, _ group: Int, _ text: String) -> String {
    guard group >= 0, group < match.numberOfRanges else { return "" }
    let range = match.range(at: group)
    guard range.location != NSNotFound else { return "" }
    return (text as NSString).substring(with: range)
}

private func pcReplaceFirst(_ regex: NSRegularExpression, _ text: String, _ template: String = "") -> String {
    let ns = text as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let match = regex.firstMatch(in: text, options: [], range: full) else { return text }
    return ns.replacingCharacters(in: match.range, with: template)
}

private func pcReplaceAll(_ regex: NSRegularExpression, _ text: String, _ template: String = "") -> String {
    let ns = text as NSString
    return regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: template)
}

public enum PeachCodeRules {
    // MARK: 常量与正则

    private static let digitLabelPattern = "(?:CW3D2DBD|S2MBD|S2MCR|S2M|T28|T38)"
    private static let kirariBody = #"MKB?D-S\d{2,4}"#
    private static let mmddyy = #"(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{2}"#
    private static let assetExtensionPattern = #"\.(?:mp4|mkv|avi|wmv|mov|m4v|webm|ts|m2ts|mts|mpg|mpeg|flv|rm|rmvb|iso|strm|jpg|jpeg|png|webp|gif|bmp)$"#

    private static let codeStudio = pcRegex(#"^[A-Z]{2,8}-\d{2,5}(?:[A-Z]{1,2})?$"#)
    private static let codeAmateur = pcRegex(#"^\d{3}[A-Z]{2,8}-\d{2,5}(?:[A-Z]{1,2})?$"#)
    private static let codeDate = pcRegex(#"^"# + mmddyy + #"[-_]\d{2,4}$"#)
    private static let datedCompact = pcRegex(#"^"# + mmddyy + #"\d{2,4}$"#)
    private static let dateCode = pcRegex(#"(?<!\d)("# + mmddyy + #")([-_])(\d{2,4})(?!\d)"#)
    private static let codeKirari = pcRegex(#"^"# + kirariBody + #"$"#, [.caseInsensitive])
    private static let digitLabelText = pcRegex(#"^("# + digitLabelPattern + #")[-_. ]?(\d{2,5})$"#, [.caseInsensitive])
    private static let digitLabelCode = pcRegex(#"^"# + digitLabelPattern + #"-\d{2,5}$"#)

    private static let tokyoHotBody = pcRegex(#"^(?:([nk])(\d{3,5})|red[-_]?(\d{2,4}))$"#, [.caseInsensitive])
    private static let tokyoHotSitePrefix = pcRegex(#"(?i)^tokyo[-_. ]?hot[-_. ]*"#)
    private static let tokyoHotSite = pcRegex(#"(?i)(?<![a-z0-9])tokyo[-_. ]?hot(?![a-z0-9])"#)
    private static let tokyoHotHead = pcRegex(#"^(?:[nk]\d{4}|red[-_]\d{3})(?![0-9])"#, [.caseInsensitive])
    private static let tokyoHotInline = pcRegex(#"(?<![a-z0-9])((?:[nk]\d{3,5}|red[-_]?\d{2,4}))(?![a-z0-9])"#, [.caseInsensitive])

    private static let codeBody = pcRegex(#"^(?:\d{3})?[A-Za-z]{2,8}[-_. ]?\d{2,5}$"#)
    private static let qualityHead = pcRegex(#"^(?:hd|fhd|sd|uhd|4k|2160p?|1080p?|720p?)[-_. ]+"#, [.caseInsensitive])
    private static let versionTail = pcRegex(#"[-_. ]?(?:ch|sub|uc|fhd|4k|hd|c|u)$"#, [.caseInsensitive])
    private static let fileNoise = pcRegex(#"(?:[-_. ]?(?:1080p?|720p?|2160p?|4k|fhd|hd|uc|sub|ch|c|u)|[-_. ]\d{1,2}|\(\d{1,2}\)|[a-z])+$"#, [.caseInsensitive])
    private static let standsAlone = pcRegex(#"[-_ ]|\d{3}"#)
    private static let forumWrapper = pcRegex(#"^\[url\](.+)\[(?:\||/)url\]$"#, [.caseInsensitive])
    private static let remuxTail = pcRegex(#"\(([A-Za-z]{2,8}-\d{2,5})\)\[BD[ ._-]Remux\]$"#, [.caseInsensitive])
    private static let inlineStudioCode = pcRegex(#"(?<![A-Za-z0-9])(?:(?:\d{3})?[A-Za-z]{2,8}-\d{2,5}|"# + kirariBody + #"|"# + digitLabelPattern + #"-\d{2,5})(?![A-Za-z0-9])"#, [.caseInsensitive])

    private static let dmmDelivery = pcRegex(#"^\d{4}([A-Za-z]{2,8}\d{2,5})[-_](?:h264|h265|hhb|mhb|dmb|dm|hq|sd|hd|mhbw|dmbw)$"#, [.caseInsensitive])
    // 自研补充：DMM/LTX 常见紧凑发行名，如 snos00213hhb、1start00477hhb、sone00290_4K60fps。
    // 必须以厂牌字母开头（允许 DMM content_id 的前导 1），并紧跟已知交付/画质标记，避免把普通数字串误认成番号。
    private static let compactDelivery = pcRegex(
        #"^(?:1)?([A-Za-z]{2,8})[-_. ]?(\d{2,5})[-_. ]?(?:h26510bit|h265|h264|hhbw|hhb|mhbw|mhb|dmbw|dmb|4k60fps|60fps|fhd|jhd|uhd|ltx|lxt|hq|sd|hd|dm|4k)(?=$|[-_.\s])"#,
        [.caseInsensitive]
    )
    // 自研补充：部分 LTX 转存把版本号直接粘在番号末尾，如 HMN-7880.11.2LtX、IPZZ-06111.2LTX。
    // 只在“补零后粘了一位版本号”的受限形状下拆分，避免误改 HODV-21890 这类正常 4/5 位番号。
    private static let versionedLtx = pcRegex(
        #"^(?:(\d{3})?([A-Za-z]{2,8})-)(\d{4,5})(?:\.\d+)+(?:ltx|lxt)$"#,
        [.caseInsensitive]
    )
    private static let heyzoFilename = pcRegex(#"(?i)(?<![A-Z0-9])heyzo[-_ ]*(?:hd|lt|sd|fhd)?[-_ ]*(\d{3,5})(?![0-9])"#)
    private static let koreanMibFilename = pcRegex(#"^(?:\[K-?MIB\]\s*)?([A-Za-z]{2,4})[-_](\d{3,4})(?=$|[\s(\[._-])"#, [.caseInsensitive])
    private static let koreanMibCode = pcRegex(#"^([A-Z]{2,4})-\d+$"#)

    private static let stopwordHead = pcRegex(#"^(?:VIDEO|PART|VID|IMG|NO)(?![A-Za-z])"#, [.caseInsensitive])
    private static let westernDate = pcRegex(#"^([A-Za-z][A-Za-z0-9]{1,23})\.(\d{4}|\d{2})\.(0[1-9]|1[0-2])\.(0[1-9]|[12]\d|3[01])(?![0-9])"#)
    private static let westernTokenSep = pcRegex(#"[\s_@\[\]【】()（）]+"#)
    private static let uuidLike = pcRegex(#"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}"#, [.caseInsensitive])
    private static let assetExtension = pcRegex(assetExtensionPattern, [.caseInsensitive])

    // 裸域名标签不含连字符，避免把 `ABP-762-fuckbe.com` 整段当成一个域名剥掉；
    // 方括号广告域名允许连字符（对齐上游 `_PROMO_DOMAIN` / `_BARE_PROMO` 的区分）。
    private static let promoTLD = "(?:com|net|la|xyz|cc|me|top|vip|club|info|org|tv|app|co|pw|gg|cn)"
    private static let promoBareDomain = "(?:www\\.)?[a-z0-9]{2,31}\\." + promoTLD
    private static let promoBracketDomain = "[a-z0-9][a-z0-9-]{1,30}\\." + promoTLD
    // 裸域名后的分隔符允许为零：兼容 `www.98T.laSNOS-161_LTX`、`www.98T.laipx-724_LXT`。
    private static let promoPrefix = pcRegex(
        #"^\s*(?:(?:[\[【(（]\s*"# + promoBracketDomain + #"\s*[\]】)）]|"# + promoBareDomain + #")[-_@.\s]*)+"#,
        [.caseInsensitive]
    )
    private static let promoSuffix = pcRegex(
        #"(?:[-_@.\s]*(?:[\[【(（]\s*"# + promoBracketDomain + #"\s*[\]】)）]|"# + promoBareDomain + #"))+\s*$"#,
        [.caseInsensitive]
    )

    private static let fc2Id = pcRegex(#"^(?:FC2(?:[-_. ]?PPV)?[-_. ]?|FC[-_])(\d{5,})$"#, [.caseInsensitive])
    private static let fc2InTitle = pcRegex(#"(?<![A-Z0-9])FC2[-_ ]*(?:PPV[-_ ]*)?(\d{5,8})(?!\d)"#, [.caseInsensitive])

    private static let titleToken = pcRegex(#"[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?"#)
    private static let qualityToken = pcRegex(#"^(?:hd|fhd|sd|uhd|4k|2160p?|1080p?|720p?)$"#, [.caseInsensitive])
    private static let hyphenatedCode = pcRegex(#"^(?:"# + kirariBody + #"(?![0-9])|(?:(?:\d{3})?[A-Z]{2,8}|"# + digitLabelPattern + #")-\d{3,5}(?!\d|-\d{2}-\d))"#, [.caseInsensitive])
    private static let suffixedText = pcRegex(#"^(IBW)[-_. ]?(\d{2,5})(Z)(?![A-Za-z0-9])"#, [.caseInsensitive])

    // 分卷标记：只在文件名尾部 .ext 前移除，且只用于“完整文本解析失败后的回退尝试”。
    private static let partMarker = pcRegex(#"(?i)(?:^|[^a-z0-9])(?:(?:part|pt|cd|disc|disk|dvd|vol|fhd)?[-_ ]?(?:0|0?[1-9]|[1-9]\d|[a-h]))(?=\.[a-z0-9]{2,4}$)"#)

    // 刮削前安全形状（对齐 metadata.py::_SAFE_CODE）：除 Tokyo-Hot 外，所有番号必须落在这里。
    private static let safeProviderCode = pcRegex(
        #"^(?:FC2-PPV-\d{5,}|\d{3}[A-Z]{2,6}-\d{2,5}|[A-Z]{2,8}-\d{2,5}|\d{6}[-_]\d{2,4}|MKB?D-S\d{2,4}|"# + digitLabelPattern + #"-\d{2,5}|IBW-\d{2,5}Z)$"#
    )
    private static let releaseSystemShape = pcRegex(#"^(FC2|\d{3}[A-Z]+-|ST[PN]-|SIRO-|\d{6}[-_])"#)

    private static let repostSiteLabels: Set<String> = [
        "18my", "22sht", "7mmtv", "7sht", "91home", "98t", "aavv333", "bbsxv",
        "bei88", "big2048", "fuckbe", "gc2048", "hhd800", "hjd2048", "huachishe",
        "javday", "javme", "jitumi", "kfa11", "kfa33", "madoubt", "mtfdz",
        "nyap2p", "ses23", "thz", "thzu", "u3c3", "yy2048",
    ]

    // 自研补充：`98T@SPSF-93_LTX.mp4` 这类没有 TLD 的广告标签前缀（`hhd800.com@` 仍由域名前缀规则负责）。
    private static let repostAtPrefix: NSRegularExpression = {
        let labels = repostSiteLabels
            .sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        return pcRegex(
            #"^\s*(?:(?:www\.)?(?:"# + labels + #")(?:\.[a-z0-9-]{2,20})?\s*[@＠]\s*)+"#,
            [.caseInsensitive]
        )
    }()

    private static let codeBodyStopwords: Set<String> = ["IMG", "NO", "PART", "VID", "VIDEO"]

    private static let makerNumberPrefix: [String: String] = [
        "ARA": "261", "ENE": "550", "FKOS": "762", "GANA": "200", "GYAN": "278",
        "HHH": "451", "INST": "413", "JAC": "390", "JNT": "390", "KAI": "308",
        "KBI": "336", "LUXU": "259", "MAAN": "300", "MFC": "435", "MIUM": "300",
        "MLA": "476", "NTK": "300", "NTR": "348", "ORETD": "230", "OTIM": "393",
        "SIMM": "345", "SUKE": "428",
    ]

    private static let storePrefixes: Set<String> = ["107STARS", "107START", "107STZY"]

    private static let releasePrefixAliases: Set<String> = [
        "259LUXU", "7BAZX", "49HA", "230ORETD", "278GYAN", "336KBI", "345SIMM",
        "413INST", "428SUKE", "435MFC", "476MLA", "762FKOS", "107STARS", "107START", "107STZY",
    ]

    private static let shortSerialPrefixes: Set<String> = ["MCDV"]
    private static let serialWidths: [String: Int] = ["HEYZO": 4, "S2MCR": 2, "CW3D2DBD": 2, "CDRP": 2]

    public static let koreanMIBPrefixes: Set<String> = [
        "WX", "AR", "JH", "CA", "IY", "JA", "MY", "SH", "HA", "MH", "DB", "JI",
        "ES", "SR", "SY", "CD", "YH", "UY", "NN", "SA", "JE", "YR",
        "CHU", "ENS", "ERI", "HAL", "HNL", "MIJ", "MIN", "SAR", "SEY", "SIA",
        "SOY", "SRN", "SUY", "SYN",
        "CY", "DK", "JM", "JW", "RA", "RI", "SJ", "UB", "YL",
        "AIN", "GUL", "HRI", "JIE", "KJI", "MGL", "MOI", "MOR", "SEI", "SEO",
        "XIA", "YEL", "YJI", "YNS", "YWN",
        "MOSA", "MOSY", "NOAH", "SJSK",
    ]

    public static let codePatternLimit = 20
    public static let codePatternMaxLength = 200

    // MARK: 文本基础

    public static func foldWidth(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E:
                if let mapped = UnicodeScalar(scalar.value - 0xFEE0) { out.unicodeScalars.append(mapped) }
            case 0x3000:
                out.append(" ")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func stripAssetExtension(_ text: String) -> String {
        pcReplaceFirst(assetExtension, text)
    }

    private static func stripPromoMarkers(_ name: String) -> String {
        let original = name
        var text = name
        for _ in 0..<8 {
            var next = pcReplaceFirst(promoPrefix, text)
            next = pcReplaceFirst(repostAtPrefix, next)
            next = pcReplaceFirst(promoSuffix, next)
            if next == text { break }
            text = next
        }
        guard text != original else { return original }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " ._-—@"))
    }

    private static func stripPartMarker(_ name: String) -> String {
        pcReplaceAll(partMarker, name)
    }

    private static func compactLabel(_ value: String) -> String {
        let text = value.lowercased().filter { ($0.isASCII && $0.isLetter) || ($0.isASCII && $0.isNumber) }
        guard let firstDigit = text.firstIndex(where: { $0.isNumber }) else { return text }
        let letters = String(text[..<firstDigit])
        let digits = String(text[firstDigit...])
        guard !letters.isEmpty, let number = Int(digits) else { return text }
        return "\(letters)\(number)"
    }

    public static func isRepostSiteLabel(_ value: String?) -> Bool {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if pcFullMatch(promoDomainRegex(), text) != nil { return true }
        return repostSiteLabels.contains(compactLabel(text))
    }

    private static func promoDomainRegex() -> NSRegularExpression {
        pcRegex("^(?:" + promoBareDomain + ")$", [.caseInsensitive])
    }

    public static func isCodeBodyStopword(_ value: String?) -> Bool {
        let onlyLetters = (value ?? "").filter { $0.isASCII && $0.isLetter }.uppercased()
        return codeBodyStopwords.contains(onlyLetters)
    }

    // MARK: Tokyo-Hot

    public static func tokyoHotCode(_ value: String?) -> String {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let stripped = pcReplaceFirst(tokyoHotSitePrefix, text)
        guard let match = pcFullMatch(tokyoHotBody, stripped) else { return "" }
        let k = pcGroup(match, 1, stripped)
        let number = pcGroup(match, 2, stripped)
        let red = pcGroup(match, 3, stripped)
        if !red.isEmpty {
            let n = Int(red) ?? 0
            return String(format: "red-%03d", n)
        }
        guard !k.isEmpty, let n = Int(number) else { return "" }
        return k.lowercased() + String(format: "%04d", n)
    }

    public static func isTokyoHotCode(_ value: String?) -> Bool {
        !tokyoHotCode(value).isEmpty
    }

    private static func tokyoHotFromText(_ text: String) -> String {
        if let head = pcFirstMatch(tokyoHotHead, text) {
            let matched = pcGroup(head, 0, text)
            let code = tokyoHotCode(matched)
            if !code.isEmpty { return code }
        }
        guard pcFirstMatch(tokyoHotSite, text) != nil, let inline = pcFirstMatch(tokyoHotInline, text) else { return "" }
        let candidate = pcGroup(inline, 1, text)
        return tokyoHotCode(candidate)
    }

    // MARK: 西片身份

    public static func westernReleaseIdentity(_ value: String?) -> String {
        let stem = stripAssetExtension((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        let separated = pcReplaceAll(westernTokenSep, stem, " ")
        for token in separated.split(whereSeparator: { $0.isWhitespace }) {
            let text = String(token)
            guard let match = pcFirstMatch(westernDate, text), match.range.location == 0 else { continue }
            let series = pcGroup(match, 1, text)
            var year = pcGroup(match, 2, text)
            let month = pcGroup(match, 3, text)
            let day = pcGroup(match, 4, text)
            if year.count == 2, let shortYear = Int(year) {
                year = shortYear < 70 ? "20\(year)" : "19\(year)"
            }
            return "\(series.uppercased()).\(year)-\(month)-\(day)"
        }
        return ""
    }

    // MARK: 规范写法

    private static func codeSerial(letters: String, digits: String) -> String {
        let upper = letters.uppercased()
        if shortSerialPrefixes.contains(upper), digits.count < 3 { return digits }
        let width = serialWidths[upper] ?? 3
        let number = Int(digits) ?? 0
        return String(format: "%0\(width)d", number)
    }

    public static func normaliseCodeKey(_ code: String?) -> String {
        let raw = foldWidth(code ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        let tokyo = tokyoHotCode(raw)
        if !tokyo.isEmpty { return tokyo }
        if pcFullMatch(codeDate, raw) != nil { return raw }
        var value = raw.replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if isRepostSiteLabel(value) { return value }
        if value.hasPrefix("FC2") {
            if let match = pcFirstMatch(pcRegex(#"(\d{5,})"#), value) {
                return "FC2-PPV-\(pcGroup(match, 1, value))"
            }
            return value
        }
        if let short = pcFullMatch(fc2Id, value) {
            return "FC2-PPV-\(pcGroup(short, 1, value))"
        }
        if let label = pcFullMatch(digitLabelText, value) {
            let name = pcGroup(label, 1, value)
            let digits = pcGroup(label, 2, value)
            return "\(name.uppercased())-\(codeSerial(letters: name, digits: digits))"
        }
        if let shape = pcFullMatch(pcRegex(#"^(\d{3})?([A-Z]+)-?(\d+)([A-Z]{0,2})$"#), value) {
            let prefix = pcGroup(shape, 1, value)
            let letters = pcGroup(shape, 2, value)
            let digits = pcGroup(shape, 3, value)
            let suffix = pcGroup(shape, 4, value)
            return "\(prefix)\(letters)-\(codeSerial(letters: letters, digits: digits))\(suffix)"
        }
        return value
    }

    public static func isDateStyle(_ code: String?) -> Bool {
        let raw = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return pcFullMatch(codeDate, raw) != nil
    }

    public static func isFC2Code(_ code: String?) -> Bool {
        let raw = normaliseCodeKey(code)
        return raw.hasPrefix("FC2-PPV-")
    }

    public static func isAmateurCode(_ code: String?) -> Bool {
        let raw = (code ?? "").upperPart()
        return pcFullMatch(codeAmateur, raw) != nil
    }

    public static func isKoreanMibCode(_ code: String?) -> Bool {
        let value = normaliseCodeKey(code).uppercased()
        guard let match = pcFullMatch(koreanMibCode, value) else { return false }
        return koreanMIBPrefixes.contains(pcGroup(match, 1, value))
    }

    public static func isJavCode(_ code: String?) -> Bool {
        let value = (code ?? "").upperPart()
        guard !value.isEmpty else { return false }
        if isRepostSiteLabel(value) || isCodeBodyStopword(value) { return false }
        if value.hasPrefix("MKBD-") || value.hasPrefix("MKD-") {
            return pcFullMatch(codeKirari, value) != nil
        }
        if value.hasPrefix("FC2") {
            return value.range(of: #"\d{5,}"#, options: .regularExpression) != nil
        }
        if pcFullMatch(codeStudio, value) != nil { return true }
        if pcFullMatch(codeAmateur, value) != nil { return true }
        if pcFullMatch(codeDate, value) != nil { return true }
        if pcFullMatch(codeKirari, value) != nil { return true }
        if pcFullMatch(digitLabelCode, value) != nil { return true }
        return !tokyoHotCode(value).isEmpty
    }

    // MARK: 身份比较

    public static func releaseIdentity(_ code: String?) -> String {
        var raw = (code ?? "").upperPart()
        guard !raw.isEmpty else { return "" }
        if raw.hasPrefix("H_"), let third = raw.dropFirst(2).first, third.isNumber {
            raw = String(raw.dropFirst(2))
        }
        let tokyo = tokyoHotCode(raw)
        if !tokyo.isEmpty { return tokyo }
        if pcFullMatch(codeDate, raw) != nil { return raw }
        let western = westernReleaseIdentity(raw)
        if !western.isEmpty { return western }
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if scalar == "." || scalar == "_" || scalar == "-" { continue }
            scalars.append(scalar)
        }
        let value = String(scalars)
        guard !value.isEmpty else { return "" }
        if value.hasPrefix("FC2") {
            let tail = String(value.dropFirst(3))
            guard let match = pcFirstMatch(pcRegex(#"(\d{5,})"#), tail), let number = Int(pcGroup(match, 1, tail)) else { return value }
            return "FC2-\(number)"
        }
        if pcFullMatch(datedCompact, value) != nil { return value }
        if let digitLabel = pcFullMatch(pcRegex(#"^(\d{1,4})?("# + digitLabelPattern + #")(\d{2,5})$"#), value) {
            let prefix = pcGroup(digitLabel, 1, value)
            let label = pcGroup(digitLabel, 2, value)
            let number = pcGroup(digitLabel, 3, value)
            return "\(prefix)\(label.uppercased())-\(codeSerial(letters: label, digits: number))"
        }
        if let shape = pcFullMatch(pcRegex(#"^(\d{1,4})?([A-Z]{2,8})(0*\d{1,5})([A-Z]{0,2})$"#), value) {
            var prefix = pcGroup(shape, 1, value)
            let letters = pcGroup(shape, 2, value)
            let number = pcGroup(shape, 3, value)
            var suffix = pcGroup(shape, 4, value)
            if prefix == "49" && letters == "HA" && suffix == "R" { suffix = "" }
            if releasePrefixAliases.contains(prefix + letters) || (code ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("H_") {
                prefix = ""
            }
            return "\(prefix)\(letters)-\(codeSerial(letters: letters, digits: number))\(suffix)"
        }
        return value
    }

    public static func sameReleaseCode(_ left: String?, _ right: String?) -> Bool {
        let first = releaseIdentity(left)
        let second = releaseIdentity(right)
        guard !first.isEmpty, !second.isEmpty else { return false }
        if first == second { return true }
        if let compact = [first, second].first(where: { pcFullMatch(datedCompact, $0) != nil }) {
            let dated = first == compact ? second : first
            if pcFullMatch(codeDate, dated) != nil {
                let compacted = dated.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
                if compacted == compact { return true }
            }
        }
        let fc2 = [first, second].first(where: { $0.hasPrefix("FC2-") }) ?? ""
        let other = first == fc2 ? second : first
        if !fc2.isEmpty, other.allSatisfy({ $0.isNumber }), let n = Int(other) {
            return fc2 == "FC2-\(n)"
        }
        return false
    }

    public static func withoutStorePrefix(_ code: String?) -> String {
        let primary = normaliseCodeKey(code)
        guard let match = pcFullMatch(pcRegex(#"^(\d{3})([A-Z]{2,8})-(\d{2,5})$"#), primary) else { return primary }
        let prefix = pcGroup(match, 1, primary)
        let letters = pcGroup(match, 2, primary)
        let digits = pcGroup(match, 3, primary)
        if storePrefixes.contains(prefix + letters) { return "\(letters)-\(digits)" }
        return primary
    }

    // MARK: 查询词（只用于搜索，不代表身份）

    public static func codeQueryVariants(_ code: String?) -> [String] {
        let primary = normaliseCodeKey(code)
        guard !primary.isEmpty else { return [] }
        if primary.hasPrefix("FC2") { return [primary] }
        if let prefixed = pcFullMatch(pcRegex(#"^(\d{3})([A-Z]{2,8})-(\d{2,5})$"#), primary) {
            let letters = pcGroup(prefixed, 2, primary)
            let digits = pcGroup(prefixed, 3, primary)
            return [primary, "\(letters)-\(digits)"]
        }
        if let bare = pcFullMatch(pcRegex(#"^([A-Z]{2,8})-\d{2,5}(?:[A-Z]{1,2})?$"#), primary) {
            let letters = pcGroup(bare, 1, primary)
            if let prefix = makerNumberPrefix[letters] {
                return [primary, "\(prefix)\(primary)"]
            }
        }
        return [primary]
    }

    // MARK: 文件名 / 文本提取

    private static func suffixedCode(_ text: String, whole: Bool) -> String {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = pcFirstMatch(suffixedText, text) else { return "" }
        if whole, match.range != full { return "" }
        let label = pcGroup(match, 1, text).uppercased()
        let digits = pcGroup(match, 2, text)
        let suffix = pcGroup(match, 3, text).uppercased()
        guard label == "IBW", suffix == "Z" else { return "" }
        return normaliseCodeKey("\(label)-\(digits)\(suffix)")
    }

    private static func compactDeliveryCode(_ text: String) -> String? {
        guard let match = pcFirstMatch(compactDelivery, text), match.range.location == 0 else { return nil }
        let label = pcGroup(match, 1, text).uppercased()
        let digits = pcGroup(match, 2, text)
        let code = normaliseCodeKey("\(label)-\(digits)")
        return isJavCode(code) ? code : nil
    }

    private static func versionedLtxCode(_ text: String) -> String? {
        guard let match = pcFullMatch(versionedLtx, text) else { return nil }
        let prefix = pcGroup(match, 1, text)
        let letters = pcGroup(match, 2, text)
        let digits = pcGroup(match, 3, text)
        let trimmedDigits: String
        if digits.count == 5, digits.hasPrefix("0") {
            trimmedDigits = String(digits.dropLast())
        } else if digits.count == 4, digits.hasSuffix("0"),
                  let short = Int(digits.dropLast()), (100..<1000).contains(short) {
            trimmedDigits = String(digits.dropLast())
        } else {
            return nil
        }
        guard trimmedDigits.count >= 3, let number = Int(trimmedDigits), number >= 100 else { return nil }
        let code = normaliseCodeKey("\(prefix)\(letters)-\(trimmedDigits)")
        return isJavCode(code) ? code : nil
    }

    public static func releaseCodeFromText(_ value: String?) -> String? {
        let original = foldWidth(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty, pcFirstMatch(uuidLike, original) == nil else { return nil }
        var text = stripAssetExtension(original)
        if isRepostSiteLabel(text) || !westernReleaseIdentity(text).isEmpty { return nil }
        text = stripPromoMarkers(text)
        if let fc2 = pcFullMatch(fc2Id, text) {
            return normaliseCodeKey("FC2-PPV-\(pcGroup(fc2, 1, text))")
        }
        let tokyo = tokyoHotFromText(text)
        if !tokyo.isEmpty { return tokyo }
        if pcFirstMatch(stopwordHead, text) != nil { return nil }
        if let date = pcFirstMatch(dateCode, text) {
            let digits = pcGroup(date, 1, text)
            let sep = pcGroup(date, 2, text)
            let tail = pcGroup(date, 3, text)
            return "\(digits)\(sep)\(tail)"
        }
        let body = pcReplaceFirst(versionTail, pcReplaceFirst(qualityHead, text))
        if let versioned = versionedLtxCode(body) { return versioned }
        let suffixed = suffixedCode(body, whole: true)
        if !suffixed.isEmpty { return suffixed }
        let canonical = normaliseCodeKey(body)
        let shapeOK = pcFullMatch(codeBody, body) != nil
            || pcFullMatch(codeKirari, canonical) != nil
            || pcFullMatch(digitLabelText, body) != nil
        guard shapeOK, !isCodeBodyStopword(body) else { return nil }
        return isJavCode(canonical) ? canonical : nil
    }

    private static func titleReleaseCode(_ stem: String) -> String? {
        let cleaned = stripPromoMarkers(stem)
        if let fc2 = pcFirstMatch(fc2InTitle, cleaned) {
            return normaliseCodeKey("FC2-PPV-\(pcGroup(fc2, 1, cleaned))")
        }
        let ns = cleaned as NSString
        let full = NSRange(location: 0, length: ns.length)
        for match in titleToken.matches(in: cleaned, options: [], range: full) {
            let token = ns.substring(with: match.range)
            if pcFullMatch(qualityToken, token) != nil { continue }
            if let versioned = versionedLtxCode(token) { return versioned }
            guard let head = pcFirstMatch(hyphenatedCode, token) else { return nil }
            let suffixed = suffixedCode(token, whole: false)
            if !suffixed.isEmpty { return suffixed }
            return releaseCodeFromText(pcGroup(head, 0, token))
        }
        return nil
    }

    public static func releaseCodeFromProduct(_ value: String?) -> String? {
        let raw = stripAssetExtension((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        if pcFullMatch(pcRegex(#"^(?:\d{3})?[A-Za-z]{2,8}[-_]?\d{2,5}[A-Za-z]{1,2}$"#), raw) != nil {
            let code = normaliseCodeKey(raw)
            return isJavCode(code) ? code : nil
        }
        return releaseCodeFromText(raw)
    }

    public static func releaseCodeFromFilename(_ name: String?, patterns: [String] = []) -> String? {
        let rawName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawName.isEmpty else { return nil }
        let compiled = (try? compileCodePatterns(patterns)) ?? []
        if let custom = codeFromPatterns(rawName, patterns: compiled) { return custom }
        let stem: String
        var working = stripAssetExtension(rawName)
        if let wrapper = pcFullMatch(forumWrapper, working) {
            let inner = pcGroup(wrapper, 1, working)
            if let custom = codeFromPatterns(inner, patterns: compiled) { return custom }
            working = stripAssetExtension(inner)
        }
        stem = working
        if !westernReleaseIdentity(stem).isEmpty { return nil }
        let cleaned = stripPromoMarkers(stem)
        if let remux = pcFirstMatch(remuxTail, cleaned) {
            let ns = cleaned as NSString
            let full = NSRange(location: 0, length: ns.length)
            let codes = Set(inlineStudioCode.matches(in: cleaned, options: [], range: full).map {
                normaliseCodeKey(ns.substring(with: $0.range))
            })
            let candidate = normaliseCodeKey(pcGroup(remux, 1, cleaned))
            return codes == [candidate] && isJavCode(candidate) ? candidate : nil
        }
        if let compact = compactDeliveryCode(cleaned) { return compact }
        let partless = stripAssetExtension(stripPartMarker(rawName))
        let stripped = pcReplaceFirst(fileNoise, stripPromoMarkers(partless))
        var code = releaseCodeFromText(stem)
        if code == nil, pcFirstMatch(standsAlone, partless) != nil {
            code = releaseCodeFromText(partless)
        }
        if code == nil, pcFirstMatch(standsAlone, stripped) != nil {
            code = releaseCodeFromText(stripped)
        }
        if let code { return code }
        if let delivery = pcFullMatch(dmmDelivery, stem) {
            return normaliseCodeKey(pcGroup(delivery, 1, stem))
        }
        if let heyzo = pcFirstMatch(heyzoFilename, stem) {
            return normaliseCodeKey("HEYZO-\(pcGroup(heyzo, 1, stem))")
        }
        if let mib = pcFirstMatch(koreanMibFilename, stem) {
            let prefix = pcGroup(mib, 1, stem).uppercased()
            if koreanMIBPrefixes.contains(prefix) {
                return normaliseCodeKey("\(prefix)-\(pcGroup(mib, 2, stem))")
            }
        }
        return titleReleaseCode(stem)
    }

    // MARK: 用户自定义番号规则

    private struct CompiledPattern {
        var regex: NSRegularExpression
        var codeGroup: Int?
        var source: String
    }

    private static func convertPCREPattern(_ raw: String) -> (pattern: String, codeGroup: Int?) {
        let chars = Array(raw)
        var out = ""
        out.reserveCapacity(chars.count + 8)
        var index = 0
        var groupCount = 0
        var codeGroup: Int?
        var inClass = false
        while index < chars.count {
            let ch = chars[index]
            if ch == "\\" {
                out.append(ch)
                if index + 1 < chars.count {
                    index += 1
                    out.append(chars[index])
                }
                index += 1
                continue
            }
            if ch == "[" { inClass = true; out.append(ch); index += 1; continue }
            if ch == "]" { inClass = false; out.append(ch); index += 1; continue }
            if inClass { out.append(ch); index += 1; continue }
            if ch == "(" {
                if index + 1 < chars.count, chars[index + 1] == "?" {
                    // `(?<name>` 命名组；排除后视断言 `(?<=` / `(?<!`。
                    if index + 3 < chars.count, chars[index + 2] == "<", chars[index + 3] != "=", chars[index + 3] != "!" {
                        var close = index + 3
                        while close < chars.count, chars[close] != ">" { close += 1 }
                        if close < chars.count {
                            let name = String(chars[(index + 3)..<close])
                            groupCount += 1
                            if name == "code", codeGroup == nil { codeGroup = groupCount }
                            out.append("(")
                            index = close + 1
                            continue
                        }
                    }
                    out.append(ch)
                    index += 1
                    continue
                }
                groupCount += 1
                out.append(ch)
                index += 1
                continue
            }
            out.append(ch)
            index += 1
        }
        return (out, codeGroup)
    }

    private static func compileCodePatterns(_ raw: [String]) throws -> [CompiledPattern] {
        let rules = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard rules.count <= codePatternLimit else {
            throw PeachCodePatternError("番号识别规则最多 \(codePatternLimit) 条")
        }
        var compiled: [CompiledPattern] = []
        for (index, rule) in rules.enumerated() {
            guard rule.count <= codePatternMaxLength else {
                throw PeachCodePatternError("第 \(index + 1) 条番号识别规则超过 \(codePatternMaxLength) 个字符")
            }
            let converted = convertPCREPattern(rule)
            do {
                let regex = try NSRegularExpression(pattern: converted.pattern, options: [.caseInsensitive])
                compiled.append(CompiledPattern(regex: regex, codeGroup: converted.codeGroup, source: rule))
            } catch {
                throw PeachCodePatternError("第 \(index + 1) 条番号识别规则不是合法正则")
            }
        }
        return compiled
    }

    public static func normaliseCodePatternList(_ raw: [String]) -> [String] {
        raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= codePatternMaxLength }
            .prefix(codePatternLimit)
            .map { String($0) }
    }

    public static func codePatternValidationMessage(_ raw: [String]) -> String? {
        let rules = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if rules.count > codePatternLimit { return "番号识别规则最多 \(codePatternLimit) 条" }
        for (index, rule) in rules.enumerated() {
            if rule.count > codePatternMaxLength { return "第 \(index + 1) 条超过 \(codePatternMaxLength) 个字符" }
            do {
                _ = try compileCodePatterns([rule])
            } catch {
                return "第 \(index + 1) 条不是合法正则"
            }
        }
        return nil
    }

    private static func codeFromPatterns(_ name: String, patterns: [CompiledPattern]) -> String? {
        let ns = name as NSString
        let full = NSRange(location: 0, length: ns.length)
        for pattern in patterns {
            guard let match = pattern.regex.firstMatch(in: name, options: [], range: full) else { continue }
            let captured: String
            if let group = pattern.codeGroup {
                captured = pcGroup(match, group, name)
            } else if pattern.regex.numberOfCaptureGroups > 0 {
                captured = pcGroup(match, 1, name)
            } else {
                captured = pcGroup(match, 0, name)
            }
            guard !captured.isEmpty, let code = releaseCodeFromText(captured) else { continue }
            return code
        }
        return nil
    }

    // MARK: 刮削闸门

    public static func validateProviderCode(_ code: String?) -> String? {
        let raw = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let tokyo = tokyoHotCode(raw)
        if !tokyo.isEmpty { return tokyo }
        let value = foldWidth(raw).uppercased()
        guard pcFullMatch(safeProviderCode, value) != nil else { return nil }
        return value
    }

    /// 这个番号该不该拿去问 JAV 来源。`creator` 为空时等价于上游未归到创作者名下的情况；
    /// 非空时只拦“创作者作品被读成厂牌番号”，放行 FC2、三位数字素人前缀、STP/SIRO、日期式等发行体系形状。
    public static func scrapesAsJav(
        code: String?,
        studio: String = "",
        creator: String = "",
        releaseDate: String = "",
        entityKinds: [String] = [],
        region: String = ""
    ) -> Bool {
        let cleanRegion = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanRegion.isEmpty, cleanRegion != "jp" { return false }
        let creatorText = creator.trimmingCharacters(in: .whitespacesAndNewlines)
        if creatorText.isEmpty { return true }
        if !studio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !releaseDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        let evidence = Set(entityKinds.map { $0.lowercased() })
        if !evidence.isDisjoint(with: ["performer", "studio", "series"]) { return true }
        let normalized = normaliseCodeKey(code).uppercased()
        return pcFirstMatch(releaseSystemShape, normalized) != nil
    }
}

private extension String {
    func upperPart() -> String {
        trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}