import Foundation

/// 媒体库播放回环网关的纯逻辑层。
///
/// 这里只放不依赖 Network / UIKit 的函数：HLS 清单识别与改写、Range 切片、短路由编解码、MIME。
/// 网关本身（`PeachPlaybackGateway`）全部转发到这里，Linux 模拟工具可以同源编译这些函数做回归，
/// 避免「模拟测的是另一份复制代码」。
public enum PeachPlaybackRewriter {
    public static let playlistMIME = "application/vnd.apple.mpegurl"

    /// 只把以 #EXT 开头的响应当成播放列表，避免把二进制分片误判成文本。
    public static func playlistText(_ data: Data) -> String? {
        guard data.count > 7 else { return nil }
        let head = data.prefix(16)
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXT") else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func looksLikePlaylist(_ text: String) -> Bool {
        let normalized = normalizedLineEndings(text)
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("#EXTM3U") || trimmed.contains("\n#EXTINF:") || trimmed.contains("\n#EXT-X-")
    }

    /// 115 / 部分 CDN 的 m3u8 使用 CRLF；Swift 把 `\r\n` 当作单个 Character，
    /// `components(separatedBy: "\n")` 不会切开 CRLF，导致整份清单只被当成一行 `#EXTM3U...`
    /// 原样透传、所有子清单与分片都没有改写成回环短路由。这里先统一成 LF 再逐行处理。
    public static func normalizedLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func looksLikePlaylistURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" { return true }
        let lower = url.absoluteString.lowercased()
        return lower.contains(".m3u8")
    }

    /// 回环租约路径末尾保留远端媒体扩展名。
    ///
    /// AVPlayer 对 HLS 入口按 URL 路径扩展名识别播放列表；旧租约地址把远端 URL 直接 base64
    /// 成无扩展名路径（`/<token>/<base64>`），AVPlayer 不发出主清单请求，10 秒后触发
    /// `MOM.Player 408 起播超时`。这里统一给主清单补 `.m3u8`、直链 MP4 补 `.mp4`，
    /// HLS 子清单与分片继续由短路由 `0.m3u8` / `1.ts` 提供扩展名。
    public static func loopbackPathExtension(for remote: URL) -> String {
        let ext = remote.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" { return "m3u8" }
        if ["mp4", "mov", "m4v", "ts", "m4s", "key", "aac", "vtt", "srt"].contains(ext) {
            return ext
        }
        if looksLikePlaylistURL(remote) { return "m3u8" }
        return ""
    }

    /// 生成租约路径组件：base64url（不含 `.`）+ 可选扩展名。
    public static func leaseComponent(for remote: URL) -> String? {
        guard let encoded = encode(remote.absoluteString) else { return nil }
        let ext = loopbackPathExtension(for: remote)
        return ext.isEmpty ? encoded : "\(encoded).\(ext)"
    }

    /// 解析租约路径组件：先去掉 `.m3u8` / `.mp4` 等扩展名提示，再 base64url 解码。
    public static func decodeLeaseComponent(_ component: String) -> String? {
        let core = component.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? component
        guard !core.isEmpty else { return nil }
        return decode(core)
    }

    /// 逐行改写：普通行按 base 解析成绝对地址，交给 `proxy` 换成回环地址；
    /// 带 URI="..." 的标签（EXT-X-KEY / EXT-X-MEDIA / EXT-X-MAP / EXT-X-I-FRAME-STREAM-INF）同样改写。
    public static func rewritePlaylist(_ text: String, base: URL, proxy: (URL) -> URL?) -> String {
        let normalized = normalizedLineEndings(text)
        var output: [String] = []
        output.reserveCapacity(normalized.count / 24 + 16)
        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                output.append("")
                continue
            }
            if line.hasPrefix("#") {
                if line.contains("URI=\"") {
                    output.append(rewriteURIAttributes(line, base: base, proxy: proxy))
                } else {
                    output.append(line)
                }
                continue
            }
            if let absolute = URL(string: line, relativeTo: base)?.absoluteURL,
               let proxied = proxy(absolute) {
                output.append(proxied.absoluteString)
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    public static func rewriteURIAttributes(_ line: String, base: URL, proxy: (URL) -> URL?) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"URI="([^"]*)""#) else { return line }
        let matches = regex.matches(in: line, range: NSRange(line.startIndex..., in: line))
        var result = line
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: line) else { continue }
            let raw = String(line[range])
            guard let absolute = URL(string: raw, relativeTo: base)?.absoluteURL,
                  let proxied = proxy(absolute),
                  let fullRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(fullRange, with: "URI=\"\(proxied.absoluteString)\"")
        }
        return result
    }

    public static func contentType(_ url: URL, data: Data) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return playlistMIME
        case "ts": return "video/mp2t"
        case "m4s", "mp4", "m4v": return "video/mp4"
        case "key": return "application/octet-stream"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        default:
            if data.count >= 1, data[data.startIndex] == 0x47 { return "video/mp2t" }
            return "application/octet-stream"
        }
    }

    /// Range 切片（bytes=a-b / a- / -n），供缓存命中与回源 206 共用。
    public static func slice(data: Data, range: String) -> (data: Data, start: Int, end: Int, total: Int)? {
        let trimmed = range.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("bytes="), !data.isEmpty else { return nil }
        let spec = trimmed.dropFirst("bytes=".count).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        let total = data.count
        let start: Int
        let end: Int
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            start = max(total - suffix, 0)
            end = total - 1
        } else {
            guard let s = Int(parts[0]) else { return nil }
            start = max(s, 0)
            if parts[1].isEmpty {
                end = total - 1
            } else {
                guard let e = Int(parts[1]) else { return nil }
                end = min(max(e, start), total - 1)
            }
        }
        guard start <= end, start < total else { return nil }
        return (data.subdata(in: start..<(end + 1)), start, end, total)
    }

    public static func encode(_ text: String) -> String? {
        guard let data = text.data(using: .utf8) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> String? {
        var value = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        guard let data = Data(base64Encoded: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 410: return "Gone"
        case 416: return "Range Not Satisfiable"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }
}