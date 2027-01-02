import Foundation

/// JavDay（dadi2026 视频 CDN）播放列表净化：
/// 镜像详情页 `window.__JD_PLAY.url` 指向的主播放列表里，前贴与中插广告以“同一 variant 内嵌
/// 另一目录分片”的形式拼接（例如 `/20261009/RCP0FQBQ/9622kb/hls/*.ts` 29 段混入
/// `/20261216/<slug>/1500kb/hls/*.ts` 正片分片之间，并伴随 `#EXT-X-DISCONTINUITY`）。
/// 该过滤器只保留与 variant 所在目录一致的分片及其 EXTINF/KEY/MAP 标签，移除广告分片块与
/// 对应的 DISCONTINUITY 标签；对 master 播放列表（无 EXTINF）原样返回，避免误删 variant。
public struct JavPlaylistFilterResult: Sendable {
    public let text: String
    public let removedSegments: Int
    public let keptSegments: Int
}

public enum JavPlaylistFilter {
    private static let headerPrefixes: [String] = [
        "#EXTM3U",
        "#EXT-X-VERSION",
        "#EXT-X-TARGETDURATION",
        "#EXT-X-MEDIA-SEQUENCE",
        "#EXT-X-PLAYLIST-TYPE",
        "#EXT-X-INDEPENDENT-SEGMENTS",
        "#EXT-X-START",
        "#EXT-X-DISCONTINUITY-SEQUENCE",
    ]

    /// 仅对 JavDay 视频 CDN（dadi2026.com）或已知广告前缀的播放列表执行分片目录过滤。
    public static func shouldFilter(_ text: String, baseURL: URL) -> Bool {
        let host = baseURL.host?.lowercased() ?? ""
        if host.contains("dadi2026.com") || host.contains("dadi260522") { return true }
        if text.contains("/20261009/RCP0FQBQ/") { return true }
        return false
    }

    public static func normalizedDirectory(_ url: URL) -> String {
        let path = url.deletingLastPathComponent().path
        var collapsed = ""
        var previousSlash = false
        for character in path {
            if character == "/" {
                if previousSlash { continue }
                previousSlash = true
            } else {
                previousSlash = false
            }
            collapsed.append(character)
        }
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public static func filterAdSegments(_ text: String, baseURL: URL) -> JavPlaylistFilterResult {
        guard text.contains("#EXTINF") else {
            return JavPlaylistFilterResult(text: text, removedSegments: 0, keptSegments: 0)
        }
        guard shouldFilter(text, baseURL: baseURL) else {
            return JavPlaylistFilterResult(text: text, removedSegments: 0, keptSegments: 0)
        }
        let targetDirectory = normalizedDirectory(baseURL)
        guard !targetDirectory.isEmpty else {
            return JavPlaylistFilterResult(text: text, removedSegments: 0, keptSegments: 0)
        }

        let lines = text.components(separatedBy: "\n")
        var output: [String] = []
        var pendingTags: [String] = []
        var kept = 0
        var removed = 0

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                // 广告块前后的不连续标记随广告块一起剔除，避免正片分片之间留空断点。
                if line == "#EXT-X-DISCONTINUITY" { continue }
                if line.hasPrefix("#EXT-X-ENDLIST") {
                    output.append(contentsOf: pendingTags)
                    pendingTags.removeAll()
                    output.append(line)
                    continue
                }
                if headerPrefixes.contains(where: { line.hasPrefix($0) }), pendingTags.isEmpty {
                    output.append(line)
                    continue
                }
                pendingTags.append(line)
                continue
            }

            guard let absolute = URL(string: line, relativeTo: baseURL)?.absoluteURL else {
                pendingTags.removeAll()
                removed += 1
                continue
            }
            let segmentDirectory = normalizedDirectory(absolute)
            if segmentDirectory == targetDirectory {
                output.append(contentsOf: pendingTags)
                output.append(line)
                kept += 1
            } else {
                removed += 1
            }
            pendingTags.removeAll()
        }

        guard removed > 0, kept > 0 else {
            return JavPlaylistFilterResult(text: text, removedSegments: 0, keptSegments: kept)
        }
        return JavPlaylistFilterResult(
            text: output.joined(separator: "\n") + "\n",
            removedSegments: removed,
            keptSegments: kept
        )
    }
}