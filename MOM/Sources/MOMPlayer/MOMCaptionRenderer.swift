import Foundation
import CoreFoundation

/// 一条字幕。时间单位统一为秒，渲染层只认这个模型。
public struct MOMCaptionCue: Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// 本地字幕解析器。移植 5.1 `PeachLocalCaptionRenderer` 的核心行为：
/// SRT / VTT / ASS / SSA，时间轴查询，按内容识别编码与扩展名，去掉样式标签。
public final class MOMCaptionRenderer: @unchecked Sendable {
    public let cues: [MOMCaptionCue]

    public init(cues: [MOMCaptionCue]) {
        self.cues = cues.sorted { lhs, rhs in
            if lhs.start == rhs.start { return lhs.end < rhs.end }
            return lhs.start < rhs.start
        }
    }

    public convenience init?(text: String) {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parsed: [MOMCaptionCue]
        if normalized.contains("[Script Info]") || normalized.range(of: "\nDialogue:", options: .caseInsensitive) != nil {
            parsed = Self.parseASS(normalized)
        } else {
            parsed = Self.parseSRTVTT(normalized)
        }
        guard !parsed.isEmpty else { return nil }
        self.init(cues: parsed)
    }

    public convenience init?(path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let text = Self.captionText(from: data) else { return nil }
        self.init(text: text)
    }

    /// 当前时间应显示的字幕；同一时刻有多条时取开始时间最晚的一条。
    public func text(at time: Double) -> String? {
        guard !cues.isEmpty, time.isFinite else { return nil }
        var low = 0
        var high = cues.count - 1
        var candidate = -1
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= time {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard candidate >= 0 else { return nil }
        var index = candidate
        while index >= 0 {
            let cue = cues[index]
            if cue.start <= time, time < cue.end, !cue.text.isEmpty {
                return cue.text
            }
            if candidate - index > 8 { break }
            index -= 1
        }
        return nil
    }

    // MARK: - SRT / WebVTT

    private static func parseSRTVTT(_ text: String) -> [MOMCaptionCue] {
        var cues: [MOMCaptionCue] = []
        let blocks = text.components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.components(separatedBy: "\n")
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timing = lines[timingIndex]
            let parts = timing.components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }
            let startText = parts[0].trimmingCharacters(in: .whitespaces)
            let endText = parts[1]
                .trimmingCharacters(in: .whitespaces)
                .components(separatedBy: " ")
                .first ?? ""
            guard let start = parseTime(startText), let end = parseTime(endText), end > start else { continue }
            let body = lines.dropFirst(timingIndex + 1)
                .map { plainText(String($0)) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            cues.append(MOMCaptionCue(start: start, end: end, text: body))
        }
        return cues
    }

    // MARK: - ASS / SSA

    private static func parseASS(_ text: String) -> [MOMCaptionCue] {
        var cues: [MOMCaptionCue] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("dialogue:") else { continue }
            let payload = String(line.dropFirst("dialogue:".count))
            let fields = payload.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
            guard fields.count >= 10 else { continue }
            let startText = String(fields[1]).trimmingCharacters(in: .whitespaces)
            let endText = String(fields[2]).trimmingCharacters(in: .whitespaces)
            guard let start = parseTime(startText), let end = parseTime(endText), end > start else { continue }
            let body = plainText(String(fields[9])).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            cues.append(MOMCaptionCue(start: start, end: end, text: body))
        }
        return cues
    }

    /// 支持 `00:00:01,200`、`00:01.200`、`1:02:03.45` 与 ASS 的百分秒。
    private static func parseTime(_ raw: String) -> Double? {
        let value = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let pieces = value.components(separatedBy: ":")
        guard (2...3).contains(pieces.count) else { return nil }
        var seconds: Double = 0
        for (index, piece) in pieces.enumerated() {
            guard let number = Double(piece.trimmingCharacters(in: .whitespaces)), number.isFinite else { return nil }
            if index == pieces.count - 1 {
                seconds += number
            } else if index == pieces.count - 2 {
                seconds += number * 60
            } else {
                seconds += number * 3600
            }
        }
        return seconds
    }

    // MARK: - 文本清理

    public static func plainText(_ raw: String) -> String {
        var value = raw
        value = value.replacingOccurrences(of: "\\N", with: "\n")
        value = value.replacingOccurrences(of: "\\n", with: "\n")
        value = value.replacingOccurrences(of: "\\h", with: " ")
        value = value.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")
        ]
        for (needle, replacement) in entities {
            value = value.replacingOccurrences(of: needle, with: replacement, options: .caseInsensitive)
        }
        return value
    }

    // MARK: - 编码与格式识别

    /// 从下载或本地文件字节解码字幕文本。顺序与 5.1 一致：
    /// BOM → UTF-8 → UTF-16 LE/BE → UTF-32 LE/BE → GB18030 → Latin-1。
    public static func captionText(from data: Data) -> String? {
        guard !data.isEmpty, data.count <= 4 * 1024 * 1024 else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: Data(data.dropFirst(3)), encoding: .utf8)
        }
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            return String(data: Data(data.dropFirst(4)), encoding: .utf32LittleEndian)
        }
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return String(data: Data(data.dropFirst(4)), encoding: .utf32BigEndian)
        }
        if data.starts(with: [0xFF, 0xFE]) {
            return String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian)
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian)
        }
        if let text = String(data: data, encoding: .utf8), looksLikeCaption(text) {
            return text
        }
        if let text = String(data: data, encoding: .utf16LittleEndian), looksLikeCaption(text) {
            return text
        }
        if let text = String(data: data, encoding: .utf16BigEndian), looksLikeCaption(text) {
            return text
        }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let text = String(data: data, encoding: gb), looksLikeCaption(text) {
            return text
        }
        if let text = String(data: data, encoding: .isoLatin1), looksLikeCaption(text) {
            return text
        }
        return nil
    }

    private static func looksLikeCaption(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") || lower.hasPrefix("{") || lower.hasPrefix("pk") {
            return false
        }
        return lower.contains("-->") || lower.contains("[script info]") || lower.contains("dialogue:")
    }

    /// 只接受可解析的字幕内容，返回规范扩展名；HTML/JSON/压缩包返回 nil。
    public static func fileExtension(for content: String) -> String? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") || lower.hasPrefix("{") || lower.hasPrefix("pk") {
            return nil
        }
        if lower.contains("[script info]") || lower.contains("dialogue:") {
            return "ass"
        }
        if lower.hasPrefix("webvtt") {
            return "vtt"
        }
        if lower.contains("-->") {
            return "srt"
        }
        return nil
    }
}