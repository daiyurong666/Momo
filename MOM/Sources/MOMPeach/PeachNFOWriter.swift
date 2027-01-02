import Foundation

/// NFO 写出（对齐 5.1 PeachNFOWriter：XML 转义、Kodi/Jellyfin 兼容的 id/uniqueid、actor、fanart、tag 投影）。
public enum PeachNFOWriter {
    public static func xmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    public static func xml(for metadata: PeachMediaMetadata, record: PeachMediaRecord, code: String) -> String {
        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<movie>")
        let displayNumber = metadata.normalizedNumber.isEmpty ? code : metadata.normalizedNumber
        let title = metadata.title.isEmpty ? metadata.effectiveTitle : metadata.title
        func field(_ tag: String, _ value: String) {
            guard !value.isEmpty else { return }
            lines.append("  <\(tag)>\(xmlEscape(value))</\(tag)>")
        }
        field("title", title)
        field("year", metadata.year)
        field("plot", metadata.plot)
        field("rating", metadata.rating)
        field("genre", metadata.genre)
        field("country", metadata.country)
        if metadata.duration > 0 {
            field("runtime", String(Int((metadata.duration / 60.0).rounded())))
        }
        if !displayNumber.isEmpty {
            field("id", displayNumber)
            lines.append("  <uniqueid type=\"num\" default=\"true\">\(xmlEscape(displayNumber))</uniqueid>")
        }
        field("studio", metadata.studio)
        if !metadata.series.isEmpty {
            lines.append("  <set><name>\(xmlEscape(metadata.series))</name></set>")
        }
        field("premiered", metadata.releaseDate)
        field("originaltitle", metadata.originalTitle)
        field("director", metadata.director)
        let tags = PeachGenreTaxonomy.shared.displayTags(for: metadata.genre)
        for tag in tags {
            lines.append("  <tag>\(xmlEscape(tag))</tag>")
        }
        if metadata.tags.isEmpty == false {
            for tag in metadata.tags {
                if !tags.contains(tag) && !tag.isEmpty {
                    lines.append("  <tag>\(xmlEscape(tag))</tag>")
                }
            }
        }
        if !metadata.artworkURLStrings.isEmpty {
            lines.append("  <fanart>")
            for url in metadata.artworkURLStrings {
                lines.append("    <thumb>\(xmlEscape(url))</thumb>")
            }
            lines.append("  </fanart>")
        }
        if !metadata.posterURLString.isEmpty {
            field("thumb", metadata.posterURLString)
            field("poster", metadata.posterURLString)
        }
        for actor in metadata.actorNames {
            lines.append("  <actor>")
            lines.append("    <name>\(xmlEscape(actor))</name>")
            if let avatar = metadata.actorAvatarURLStrings[actor], !avatar.isEmpty {
                lines.append("    <thumb>\(xmlEscape(avatar))</thumb>")
            }
            lines.append("  </actor>")
        }
        lines.append("</movie>")
        return lines.joined(separator: "\n") + "\n"
    }

    @discardableResult
    public static func write(metadata: PeachMediaMetadata, record: PeachMediaRecord, code: String, to directory: URL) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(code).nfo")
        let content = xml(for: metadata, record: record, code: code)
        try Data(content.utf8).write(to: url, options: .atomic)
        return url.path
    }
}