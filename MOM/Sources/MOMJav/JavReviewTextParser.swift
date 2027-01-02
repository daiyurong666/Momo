import Foundation

/// 评论区文本片段：普通文字或可复制的磁力 / ed2k 资源链接。
public enum JavReviewTextSegment: Equatable, Sendable {
    case text(String)
    case resourceLink(String)
}

/// 评论文字中的磁力链接识别与切分，纯 Foundation 实现，供详情页展示与宿主机单测共用。
public enum JavReviewTextParser {
    private static let pattern = "(?i)(magnet:\\?[^\\s<>\"'，。；：！？、）】》]+|ed2k://[^\\s<>\"'，。；：！？、）】》]+)"
    private static let regex = try! NSRegularExpression(pattern: pattern)
    private static let trailingTrimCharacters = CharacterSet(charactersIn: ".,;!?")

    public static func isResourceLink(_ value: String) -> Bool {
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("magnet:?") {
            return lower.count > "magnet:?".count
        }
        if lower.hasPrefix("ed2k://") {
            return lower.count > "ed2k://".count
        }
        return false
    }

    public static func isED2KLink(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("ed2k://")
    }

    public static func segments(from raw: String) -> [JavReviewTextSegment] {
        let source = raw as NSString
        let matches = regex.matches(in: raw, options: [], range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else {
            return raw.isEmpty ? [] : [.text(raw)]
        }
        var result: [JavReviewTextSegment] = []
        var cursor = 0
        for match in matches {
            let linkRange = trimmedRange(match.range, in: source)
            guard linkRange.length > 0 else { continue }
            if linkRange.location > cursor {
                let plain = source.substring(with: NSRange(location: cursor, length: linkRange.location - cursor))
                if !plain.isEmpty { result.append(.text(plain)) }
            }
            let candidate = source.substring(with: linkRange)
            if isResourceLink(candidate) {
                result.append(.resourceLink(candidate))
            } else if !candidate.isEmpty {
                result.append(.text(candidate))
            }
            cursor = linkRange.location + linkRange.length
        }
        if cursor < source.length {
            let tail = source.substring(with: NSRange(location: cursor, length: source.length - cursor))
            if !tail.isEmpty { result.append(.text(tail)) }
        }
        return result
    }

    private static func trimmedRange(_ range: NSRange, in source: NSString) -> NSRange {
        var length = range.length
        while length > 0 {
            let scalarRange = NSRange(location: range.location + length - 1, length: 1)
            let substring = source.substring(with: scalarRange)
            guard let scalar = substring.unicodeScalars.first,
                  substring.unicodeScalars.count == 1,
                  trailingTrimCharacters.contains(scalar) else {
                break
            }
            length -= 1
        }
        return NSRange(location: range.location, length: length)
    }
}