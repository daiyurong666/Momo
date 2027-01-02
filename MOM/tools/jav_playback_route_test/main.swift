import Foundation

private var passed = 0
private var failed = 0

private func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    if condition() {
        passed += 1
        print("PASS \(name)")
    } else {
        failed += 1
        print("FAIL \(name)")
    }
}

let extensionless = URL(string: "https://javcosmos.com/api/video/media/stream?ticket=fixture")!
let nestedExtensionless = URL(string: "https://media.example.com/api/variant/720p?ticket=fixture")!
let segment = URL(string: "https://cdn.example.com/video/segment-001")!

check("m3u8 类型识别", JavPlaybackRoute.isPlaylistKind("m3u8"))
check("HLS 类型大小写识别", JavPlaybackRoute.isPlaylistKind(" HLS "))
check("MP4 类型不误判", !JavPlaybackRoute.isPlaylistKind("mp4"))
check("常规 m3u8 后缀识别", JavPlaybackRoute.isPlaylist(remote: URL(string: "https://cdn.example.com/master.m3u8")!, explicitHint: false, cachedContentType: nil))
check("无后缀根列表由租约识别", JavPlaybackRoute.isPlaylist(remote: extensionless, explicitHint: true, cachedContentType: nil))
check("无后缀子列表由登记识别", JavPlaybackRoute.isPlaylist(remote: nestedExtensionless, explicitHint: true, cachedContentType: nil))
check("无后缀缓存由 MPEGURL MIME 识别", JavPlaybackRoute.isPlaylist(remote: extensionless, explicitHint: false, cachedContentType: "application/vnd.apple.mpegurl"))
check("无后缀缓存由 x-mpegURL MIME 识别", JavPlaybackRoute.isPlaylist(remote: extensionless, explicitHint: false, cachedContentType: "application/x-mpegURL; charset=utf-8"))
check("无后缀 m3u8 MIME 识别", JavPlaybackRoute.isPlaylist(remote: extensionless, explicitHint: false, cachedContentType: "application/m3u8"))
check("无后缀 TS 缓存不误判", !JavPlaybackRoute.isPlaylist(remote: segment, explicitHint: false, cachedContentType: "video/mp2t"))
check("无后缀 MP4 缓存不误判", !JavPlaybackRoute.isPlaylist(remote: segment, explicitHint: false, cachedContentType: "video/mp4"))
check("无后缀空缓存普通媒体不误判", !JavPlaybackRoute.isPlaylist(remote: segment, explicitHint: false, cachedContentType: nil))
check("普通 octet-stream 不只凭 MIME 误判", !JavPlaybackRoute.isPlaylist(remote: segment, explicitHint: false, cachedContentType: "application/octet-stream"))

print("RESULT pass=\(passed) fail=\(failed)")
if failed > 0 { exit(1) }
