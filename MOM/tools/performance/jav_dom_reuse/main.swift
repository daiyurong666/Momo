import Foundation

private let baseURL = URL(string: "https://www.javday.one/videos/seed/")!
private let rankingBaseURL = URL(string: "https://javranking.cc/zh-hans/videos/12345/")!

private func noise(blocks: Int) -> String {
    guard blocks > 0 else { return "" }
    return (0..<blocks).map { index in
        """
        <section class="noise noise-\(index % 17)"><div><span data-index="\(index)">导航与推荐内容 \(index)</span><p>这是一段用于模拟真实详情页规模的固定文本，包含 <b>嵌套标签</b>、实体 &amp; 与属性。</p><a href="/label/\(index % 23)/">分类 \(index % 23)</a></div></section>
        """
    }.joined()
}

private func dayHTML(large: Bool = false, variant: Int = 0) -> String {
    switch variant {
    case 1:
        return """
        <!doctype html><html><head>
        <meta name="og:title" content="名称通道不应抢先"><meta property="og:title" content="ABC-123 属性通道标题">
        <meta content="/images/fallback.jpg" property="og:image"><meta name="description" content="名称简介">
        <meta property="og:description" content="属性简介优先"><meta name="og:description" content="名称简介不抢先">
        </head><body><div class="video-wrapper"><p class="list-item"><span>配信時間：</span><span>2026-12-30</span></p>
        <p class="list-item"><span>出演者：</span><span>演员甲、演员乙</span></p>
        <a class="episode-btn" data-name="第一集" data-url="https://media.example.com/master.m3u8?token=a&amp;b">播放</a>
        \(noise(blocks: large ? 700 : 8))</div></body></html>
        """
    case 2:
        return """
        <html><head><meta property="og:image" content=""><meta name="description" content=""></head>
        <body><h1>   </h1><div class="jpnum"></div><p class="list-item"><span>未知</span><span>无值</span></p>
        \(noise(blocks: large ? 700 : 4))</body></html>
        """
    default:
        return """
        <!doctype html><html><head>
        <!-- 固定注释 --><meta property="og:title" content="XYZ-987 元数据标题">
        <meta property="og:image" content="/poster/xyz-987.jpg"><meta name="description" content="普通简介">
        <meta property="og:description" content="优先简介 &amp; 剧情"><meta name="keywords" content="固定,测试">
        </head><body><div id="app" class="video-wrapper index_M"><h1>XYZ-987 页面标题</h1>
        <div class="jpnum"> xyz－987 </div><div class="vod_actor">演员甲 · 演员乙 / 演员丙</div>
        <p class="list-item"><span>配信時間：</span><span>2026-12-31</span></p>
        <p class="list-item"><span>劇情介紹：</span><span>列表内简介</span></p>
        <button class="episode-btn" data-name="高清" data-m3u8="https://media.example.com/xyz/master.m3u8?sign=a&amp;b"></button>
        <a class="episode-btn" data-name="第二集" href="/video/second.mp4"></a>
        \(noise(blocks: large ? 700 : 12))</div></body></html>
        """
    }
}

private func rankingHTML(large: Bool = false, variant: Int = 0) -> String {
    if variant == 1 {
        return "<html><head><meta property=\"og:title\" content=\"影片详情\"></head><body><h1>影片详情</h1></body></html>"
    }
    return """
    <!doctype html><html><head>
    <meta content="/ranking/poster.webp" property="og:image"><meta name="description" content="排行榜影片简介">
    <meta property="description" content="属性简介优先"><meta property="og:title" content="排行榜元数据标题">
    </head><body><article class="video-card"><time datetime="1999-01-01">旧推荐</time></article>
    <h1>DEF-456 排行榜详情</h1><div data-code="def-456"></div><time datetime="2026-11-20">2026-11-20</time>
    <div class="video-cast"><a href="/zh-hans/actors/actor-a/">演员甲</a><span class="actor-gender actor-gender--female" aria-label="女"></span></div>
    <section id="preview-gallery"><a class="preview-gallery__trigger" href="/samples/001.jpg">剧照</a></section>
    <script id="static-reviews-json">[{"reviewId":"r1","author":"用户","rating":4.2,"likeCount":3,"content":"固定评论","date":"2026-12-01"}]</script>
    <ul class="magnet-list"><li class="magnet-item"><a class="magnet-item__name" href="magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567">资源</a><span class="magnet-tag">中文字幕</span></li></ul>
    \(noise(blocks: large ? 700 : 10))</body></html>
    """
}

private func seed() -> JavItem {
    JavItem(source: .javday, identifier: "seed", title: "种子标题", code: "SEED-1", detailURLString: baseURL.absoluteString, coverURLString: "https://www.javday.one/seed.jpg")
}

private func encode<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(value)
    return String(decoding: data, as: UTF8.self)
}

private func oracle() throws -> String {
    var values: [String: String] = [:]
    values["day-empty"] = try encode(JavHTMLParser.parseJavDayDetail("", item: seed(), baseURL: baseURL))
    values["day-complete"] = try encode(JavHTMLParser.parseJavDayDetail(dayHTML(), item: seed(), baseURL: baseURL))
    values["day-priority-and-entities"] = try encode(JavHTMLParser.parseJavDayDetail(dayHTML(variant: 1), item: seed(), baseURL: baseURL))
    values["day-missing-and-malformed"] = try encode(JavHTMLParser.parseJavDayDetail(dayHTML(variant: 2), item: seed(), baseURL: baseURL))
    values["day-unclosed"] = try encode(JavHTMLParser.parseJavDayDetail("<html><head><meta property='og:image' content='/a.jpg'><body><h1>ABC-123 未闭合", item: seed(), baseURL: baseURL))
    let complete = JavHTMLParser.parseJavRankingDetail(rankingHTML(), identifier: "12345", baseURL: rankingBaseURL)
    values["ranking-complete"] = try complete.map(encode) ?? "nil"
    let rejected = JavHTMLParser.parseJavRankingDetail(rankingHTML(variant: 1), identifier: "12345", baseURL: rankingBaseURL)
    values["ranking-rejected"] = try rejected.map(encode) ?? "nil"
    values["ranking-empty"] = try JavHTMLParser.parseJavRankingDetail("", identifier: "12345", baseURL: rankingBaseURL).map(encode) ?? "nil"
    return try encode(values)
}

private func bench(kind: String, iterations: Int) throws -> String {
    let html: String
    switch kind {
    case "javday": html = dayHTML(large: true, variant: 1)
    case "javranking": html = rankingHTML(large: true)
    default: throw NSError(domain: "JavDOMBench", code: 2, userInfo: [NSLocalizedDescriptionKey: "未知 workload"])
    }
    var checksum = 0
    let started = Date()
    for _ in 0..<iterations {
        switch kind {
        case "javday":
            let item = JavHTMLParser.parseJavDayDetail(html, item: seed(), baseURL: baseURL)
            checksum += item.title.utf8.count + item.synopsis.utf8.count + item.actors.count + item.streams.count
        case "javranking":
            if let item = JavHTMLParser.parseJavRankingDetail(html, identifier: "12345", baseURL: rankingBaseURL) {
                checksum += item.title.utf8.count + item.synopsis.utf8.count + item.actors.count + item.magnets.count
            } else {
                checksum -= 1
            }
        default: break
        }
    }
    let elapsedMs = Date().timeIntervalSince(started) * 1000
    return try encode(["elapsed_ms": String(format: "%.6f", elapsedMs), "checksum": String(checksum), "html_utf8_bytes": String(html.utf8.count), "iterations": String(iterations)])
}

@main
struct JavDOMReuseBench {
    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count >= 2 else {
                FileHandle.standardError.write(Data("usage: oracle | bench --kind javday|javranking --iterations N\n".utf8))
                exit(2)
            }
            let output: String
            if args[1] == "oracle" {
                output = try oracle()
            } else if args[1] == "bench" {
                var kind = "javday"
                var iterations = 8
                var index = 2
                while index < args.count {
                    if args[index] == "--kind", index + 1 < args.count { kind = args[index + 1]; index += 1 }
                    if args[index] == "--iterations", index + 1 < args.count, let value = Int(args[index + 1]), value > 0 { iterations = value; index += 1 }
                    index += 1
                }
                output = try bench(kind: kind, iterations: iterations)
            } else {
                throw NSError(domain: "JavDOMBench", code: 3)
            }
            print(output)
        } catch {
            FileHandle.standardError.write(Data("BENCH_ERROR \(error.localizedDescription)\n".utf8))
            exit(2)
        }
    }
}
