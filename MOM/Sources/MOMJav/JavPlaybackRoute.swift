import Foundation

/// 播放回环路由的纯类型判断：HLS 不能仅由 URL 后缀识别。
/// javcosmos 使用 `/api/video/media/stream?ticket=…`，播放列表地址本身没有扩展名。
enum JavPlaybackRoute {
    static func isPlaylistKind(_ rawKind: String) -> Bool {
        switch rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "m3u8", "m3u", "hls": return true
        default: return false
        }
    }

    static func isPlaylistContentType(_ rawType: String?) -> Bool {
        let value = rawType?.lowercased() ?? ""
        return value.contains("mpegurl") || value.contains("m3u8")
    }

    /// explicitHint 来自播放租约或主列表登记的 variant；缓存 MIME 作为第二道识别。
    /// 普通 MP4/TS 即使无后缀，也不会因为缺少扩展名而被缓冲成播放列表。
    static func isPlaylist(remote: URL, explicitHint: Bool, cachedContentType: String?) -> Bool {
        if explicitHint { return true }
        let ext = remote.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" { return true }
        return isPlaylistContentType(cachedContentType)
    }
}
