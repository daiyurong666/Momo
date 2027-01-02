import Foundation

// 媒体库播放回环网关 · 纯逻辑回归（Linux 同源编译 Sources/MOMPeach/PeachPlaybackRewriter.swift）

var failures: [String] = []
var checks = 0

func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    checks += 1
    if !condition {
        failures.append(detail.isEmpty ? name : "\(name) ← \(detail)")
    }
}

// 1. 清单识别
let master = """
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-STREAM-INF:BANDWIDTH=2200000,RESOLUTION=1280x720
720p/index.m3u8
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="中文",URI="audio/zh.m3u8"
"""
check("master 识别", PeachPlaybackRewriter.looksLikePlaylist(master))
check("playlistText 文本", PeachPlaybackRewriter.playlistText(Data(master.utf8)) == master)
let tsBytes = Data([0x47, 0x40, 0x11, 0x10, 0x00, 0x42, 0xF0, 0x25, 0x00, 0x01])
check("二进制不被当成清单", PeachPlaybackRewriter.playlistText(tsBytes) == nil)
check("URL 识别", PeachPlaybackRewriter.looksLikePlaylistURL(URL(string: "https://cdn.example.com/a/b/index.M3U8?sign=1")!))
check("非清单 URL", !PeachPlaybackRewriter.looksLikePlaylistURL(URL(string: "https://cdn.example.com/a/b/seg-1.ts")!))

// 2. 改写：相对路径、绝对路径、KEY/MEDIA/MAP URI 全部回环
let media = """
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXT-X-KEY:METHOD=AES-128,URI="https://keys.example.com/k/1.key",IV=0x1
#EXT-X-MAP:URI="init.mp4"
#EXTINF:6.0,
seg-1.ts
#EXTINF:6.0,
https://other.example.com/hls/seg-2.ts?token=a+b
#EXT-X-ENDLIST
"""
let base = URL(string: "https://cdn.example.com/hls/720p/index.m3u8")!
var proxied: [String] = []
let rewritten = PeachPlaybackRewriter.rewritePlaylist(media, base: base) { absolute in
    proxied.append(absolute.absoluteString)
    return URL(string: "http://127.0.0.1:49152/lease/s/\(proxied.count)")
}
check("改写后无原始分片地址", !rewritten.contains("seg-1.ts") && !rewritten.contains("other.example.com"))
check("相对分片按 base 解析", proxied.contains("https://cdn.example.com/hls/720p/seg-1.ts"))
check("绝对分片保留查询串", proxied.contains("https://other.example.com/hls/seg-2.ts?token=a+b"))
check("KEY 回环", rewritten.contains("URI=\"http://127.0.0.1:49152/lease/s/"))
check("MAP 相对 init 回环", proxied.contains("https://cdn.example.com/hls/720p/init.mp4"))
check("KEY 绝对地址解析", proxied.contains("https://keys.example.com/k/1.key"))
check("行数不丢失", rewritten.components(separatedBy: "\n").count == media.components(separatedBy: "\n").count)

// 3. 多 URI 同行
let line = #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="中",URI="a.m3u8",DEFAULT=YES,URI="b.m3u8""#
let lineOut = PeachPlaybackRewriter.rewriteURIAttributes(line, base: base) { URL(string: "http://127.0.0.1:1/x/\($0.lastPathComponent)") }
check("多 URI 全部替换", !lineOut.contains("URI=\"a.m3u8\"") && !lineOut.contains("URI=\"b.m3u8\"") && lineOut.components(separatedBy: "127.0.0.1").count == 3)

// 4. Range 切片
let payload = Data((0..<1000).map { UInt8($0 % 251) })
if let r = PeachPlaybackRewriter.slice(data: payload, range: "bytes=100-199") {
    check("闭区间切片", r.start == 100 && r.end == 199 && r.total == 1000 && r.data.count == 100)
} else { check("闭区间切片", false, "返回 nil") }
if let r = PeachPlaybackRewriter.slice(data: payload, range: "bytes=900-") {
    check("开区间切片", r.start == 900 && r.end == 999 && r.data.count == 100)
} else { check("开区间切片", false, "返回 nil") }
if let r = PeachPlaybackRewriter.slice(data: payload, range: "bytes=-50") {
    check("后缀切片", r.start == 950 && r.end == 999 && r.data.count == 50)
} else { check("后缀切片", false, "返回 nil") }
check("越界切片 nil", PeachPlaybackRewriter.slice(data: payload, range: "bytes=1000-1005") == nil)
check("非法切片 nil", PeachPlaybackRewriter.slice(data: payload, range: "items=0-1") == nil)
if let r = PeachPlaybackRewriter.slice(data: payload, range: "bytes=0-9,20-29") {
    check("多段取第一段", r.start == 0 && r.end == 9)
} else { check("多段取第一段", false, "返回 nil") }

// 5. 短路由编解码
let tricky = "https://cdn.example.com/hls/a b/中文.m3u8?x=1&y=+/=&sign=abc"
if let encoded = PeachPlaybackRewriter.encode(tricky) {
    check("短路由 URL 安全", !encoded.contains("+") && !encoded.contains("/") && !encoded.contains("="))
    check("短路由往返", PeachPlaybackRewriter.decode(encoded) == tricky)
} else { check("短路由编码", false, "返回 nil") }
check("非法 base64 返回 nil", PeachPlaybackRewriter.decode("!!!not-base64!!!") == nil)

// 6. MIME 与状态码
check("m3u8 MIME", PeachPlaybackRewriter.contentType(URL(string: "https://x/a.m3u8")!, data: Data()) == PeachPlaybackRewriter.playlistMIME)
check("ts 扩展 MIME", PeachPlaybackRewriter.contentType(URL(string: "https://x/a.ts")!, data: Data()) == "video/mp2t")
check("无扩展按 0x47 判 ts", PeachPlaybackRewriter.contentType(URL(string: "https://x/seg")!, data: tsBytes) == "video/mp2t")
check("206 原因短语", PeachPlaybackRewriter.reason(for: 206) == "Partial Content")

// 7. 压力：1000 轮改写，输出必须稳定且不崩
var stressOK = true
var first: String?
for index in 0..<1000 {
    let out = PeachPlaybackRewriter.rewritePlaylist(media, base: base) { absolute in
        URL(string: "http://127.0.0.1:49152/t/\(index)/\(abs(absolute.absoluteString.hashValue))")
    }
    if first == nil { first = out }
    if out.isEmpty || !out.contains("#EXT-X-ENDLIST") { stressOK = false; break }
}
check("1000 轮改写稳定", stressOK)

print("playback_sim: checks=\(checks) failures=\(failures.count)")
if failures.isEmpty {
    print("PASS 播放网关纯逻辑：清单改写 / KEY-MEDIA-MAP / Range / 短路由 / MIME 全部通过")
    exit(0)
} else {
    for item in failures { print("FAIL \(item)") }
    exit(1)
}