import Foundation

public struct PeachFilenameParseResult: Equatable, Sendable {
    public var rawName: String
    public var code: String
    public var year: String
    public var seasonEpisode: String
    public var confidence: Double
    public var isDateStyle: Bool
    public var isFC2: Bool

    public init(rawName: String, code: String, year: String = "", seasonEpisode: String = "", confidence: Double = 0, isDateStyle: Bool = false, isFC2: Bool = false) {
        self.rawName = rawName
        self.code = code
        self.year = year
        self.seasonEpisode = seasonEpisode
        self.confidence = confidence
        self.isDateStyle = isDateStyle
        self.isFC2 = isFC2
    }
}

/// 文件名番号规则入口（规则本体全部位于 PeachCodeRules，与上游 v0.65.0 对齐）。
/// 扫描、115 产物识别、NFO 校验等继续通过这里获取番号，自定义规则通过 patternsProvider 自动生效。
public enum PeachFilenameCodeRules {
    /// 由 PeachSettingsStore 初始化时注入，读取 `config.codePatterns`。Linux 模拟器不注入时使用空列表。
    public static var patternsProvider: (() -> [String])?

    public static func parse(fileName: String) -> PeachFilenameParseResult {
        parse(fileName: fileName, patterns: patternsProvider?() ?? [])
    }

    public static func parse(fileName: String, patterns: [String]) -> PeachFilenameParseResult {
        let baseName = (fileName as NSString).deletingPathExtension
        let normalized = PeachText.fullwidthToHalfwidth(baseName).trimmingCharacters(in: .whitespacesAndNewlines)
        let year = PeachText.firstMatch("(?<![0-9])((?:19|20)[0-9]{2})(?![0-9])", in: normalized)
        let seasonEpisode = PeachText.firstMatch("(?i)(S[0-9]{1,2}E[0-9]{1,3}|S[0-9]{1,2}|EP?[0-9]{1,3}|第[0-9]{1,3}[集话期])", in: normalized)
        let hasSeason = !seasonEpisode.isEmpty

        let code = PeachCodeRules.releaseCodeFromFilename(fileName, patterns: patterns) ?? ""
        let isDateStyle = PeachCodeRules.isDateStyle(code)
        let isFC2 = PeachCodeRules.isFC2Code(code)

        var confidence = 0.45
        if !code.isEmpty { confidence += 0.25 }
        if !year.isEmpty { confidence += 0.15 }
        if hasSeason { confidence += 0.15 }
        confidence = min(1.0, confidence)
        return PeachFilenameParseResult(
            rawName: baseName,
            code: code,
            year: year,
            seasonEpisode: seasonEpisode,
            confidence: code.isEmpty ? min(0.45, confidence) : confidence,
            isDateStyle: isDateStyle,
            isFC2: isFC2
        )
    }

    public static func code(fromFileName fileName: String) -> String {
        parse(fileName: fileName).code
    }

    /// 比较键：canonical 规范写法（去空格、统一大小写，保留日期分隔符）。
    public static func normalizedForComparison(_ code: String) -> String {
        PeachCodeRules.normaliseCodeKey(code).uppercased()
    }

    public static func compactForMatching(_ code: String) -> String {
        normalizedForComparison(code).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public static func identity(_ code: String) -> String {
        PeachCodeRules.releaseIdentity(code)
    }

    public static func same(_ left: String, _ right: String) -> Bool {
        PeachCodeRules.sameReleaseCode(left, right)
    }

    public static func queryVariants(_ code: String) -> [String] {
        PeachCodeRules.codeQueryVariants(code)
    }

    public static func validateProviderCode(_ code: String) -> String? {
        PeachCodeRules.validateProviderCode(code)
    }

    public static func patternValidationMessage(_ patterns: [String]) -> String? {
        PeachCodeRules.codePatternValidationMessage(patterns)
    }

    public static func normalisePatternList(_ patterns: [String]) -> [String] {
        PeachCodeRules.normaliseCodePatternList(patterns)
    }
}