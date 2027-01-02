import Foundation

/// 检查更新说明过滤器：只保留目标版本自己的更新内容，避免把历史版本段落累积展示。
enum ReleaseNotesFilter {
    static func notesOnlyForVersion(_ notes: String, version: String) -> String {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let target = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy: .newlines)
        var sections: [(version: String, lines: [String])] = []
        var current: (version: String, lines: [String])?
        for line in lines {
            if let headerVersion = versionHeader(in: line) {
                if let existing = current { sections.append(existing) }
                current = (headerVersion, [line])
            } else if current != nil {
                current?.lines.append(line)
            }
        }
        if let existing = current { sections.append(existing) }
        guard !sections.isEmpty else { return trimmed }
        guard let matched = sections.first(where: { $0.version == target }) else { return "" }
        let body = matched.lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return body
    }

    /// 识别版本标题行，支持 “MOM 0.13.3 更新内容：”“0.13.3 更新内容：”“v0.13.3”。
    private static func versionHeader(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var text = trimmed
        if text.hasPrefix("MOM ") { text.removeFirst(4) }
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let splitIndex = text.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == ":" || $0 == "：" || $0 == "更" }) ?? text.endIndex
        let candidate = String(text[..<splitIndex])
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ part in !part.isEmpty && part.allSatisfy(\.isNumber) }) else { return nil }
        let rest = String(text[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedRest = rest.trimmingCharacters(in: CharacterSet(charactersIn: ":："))
        guard rest.isEmpty || cleanedRest.hasPrefix("更新内容") else { return nil }
        return candidate
    }
}
