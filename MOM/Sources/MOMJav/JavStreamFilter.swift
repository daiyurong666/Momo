import Foundation

/// JAV 线路过滤规则：抽离为纯 Foundation 文件，供 Linux 真网验收工具与 App 共用同一份实现。
public enum JavStreamFilter {
    private static let nonFeatureMarkers = [
        "preview", "sample", "trailer", "teaser", "/demo", "_demo", "vast", "advert",
        "preroll", "preroll_card", "keepshare.cc", "pikpak", "magnet:", "ed2k://",
    ]

    private static let adHosts = [
        "growcdnssedge", "greentrafsa", "youdianse", "ads.", "adservice", "doubleclick",
    ]

    public static func isAdOrPreview(url: URL?, raw: String) -> Bool {
        let text = raw.lowercased()
        if nonFeatureMarkers.contains(where: { text.contains($0) }) { return true }
        if let host = url?.host?.lowercased(), adHosts.contains(where: { host.contains($0) }) { return true }
        return false
    }

    public static func isDirectMedia(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        let ext = url.pathExtension.lowercased()
        return ext == "m3u8" || ext == "mp4"
    }
}
