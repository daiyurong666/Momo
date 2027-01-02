import Foundation

/// 导出结果：纯文本 TXT + 可供下载中心展示的统计数。
struct LTXExportContent: Sendable {
    let text: String
    let itemCount: Int
    let linkedItemCount: Int
    let uniqueLinkCount: Int
    let actressCount: Int
}

/// LTX 全站磁力 / ed2k 导出格式化：
/// - 输出 UTF-8 TXT；
/// - 按女优分组，女优名下方为番号，番号下方为磁力 / ed2k 链接；
/// - 同一条目有多个女优时，会在各女优分组下分别列出，保证按女优检索不漏；
/// - 未标注女优的条目归入「未标注女优」。
enum LTXExportFormatter {
    static func build(items: [LTXItem], generatedAt: Date = Date()) -> LTXExportContent {
        var grouped: [String: [String: [String]]] = [:]
        var linkedItemCount = 0
        var uniqueLinks = Set<String>()

        for item in items {
            var links: [String] = []
            var seenForItem = Set<String>()
            for resource in item.allResources {
                let link = resource.link.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !link.isEmpty, resource.isPlayable else { continue }
                guard seenForItem.insert(link).inserted else { continue }
                links.append(link)
            }
            guard !links.isEmpty else { continue }
            linkedItemCount += 1
            uniqueLinks.formUnion(links)

            var seenActors = Set<String>()
            var actresses: [String] = []
            for raw in item.actors {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seenActors.insert(name).inserted else { continue }
                actresses.append(name)
            }
            if actresses.isEmpty { actresses = ["未标注女优"] }

            let code = item.code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty else { continue }
            for actress in actresses {
                var byCode = grouped[actress] ?? [:]
                var existing = byCode[code] ?? []
                for link in links where !existing.contains(link) {
                    existing.append(link)
                }
                byCode[code] = existing
                grouped[actress] = byCode
            }
        }

        let actressNames = grouped.keys.sorted { lhs, rhs in
            let result = lhs.compare(
                rhs,
                options: [.caseInsensitive, .widthInsensitive],
                range: nil,
                locale: Locale(identifier: "zh_CN")
            )
            if result == .orderedSame { return lhs < rhs }
            return result == .orderedAscending
        }

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [
            "LTX 全站磁力 / ed2k 链接导出",
            "导出时间：\(stamp.string(from: generatedAt))",
            "资源条目：\(items.count)",
            "含链接条目：\(linkedItemCount)",
            "唯一链接：\(uniqueLinks.count)",
            "女优分类：\(actressNames.count)",
            "层级：女优名 → 番号 → 磁力 / ed2k 链接",
            String(repeating: "=", count: 52),
            ""
        ]

        if actressNames.isEmpty {
            lines.append("（未获取到可导出的磁力 / ed2k 链接）")
            lines.append("")
        } else {
            for actress in actressNames {
                lines.append(actress)
                guard let byCode = grouped[actress] else {
                    lines.append("")
                    continue
                }
                let codes = byCode.keys.sorted { lhs, rhs in
                    let result = lhs.compare(
                        rhs,
                        options: [.caseInsensitive, .numeric],
                        range: nil,
                        locale: Locale(identifier: "en_US_POSIX")
                    )
                    if result == .orderedSame { return lhs < rhs }
                    return result == .orderedAscending
                }
                for code in codes {
                    lines.append("  \(code)")
                    for link in byCode[code] ?? [] {
                        lines.append("    \(link)")
                    }
                }
                lines.append("")
            }
        }

        return LTXExportContent(
            text: lines.joined(separator: "\n") + "\n",
            itemCount: items.count,
            linkedItemCount: linkedItemCount,
            uniqueLinkCount: uniqueLinks.count,
            actressCount: actressNames.count
        )
    }

    static func fileName(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "LTX全站磁力_ed2k_\(formatter.string(from: date)).txt"
    }
}