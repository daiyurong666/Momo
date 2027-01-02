import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

// 1. 纯文字评论不产生链接片段
let plain = JavReviewTextParser.segments(from: "这是一条普通评论，没有下载链接。")
expect(plain == [.text("这是一条普通评论，没有下载链接。")], "普通文字应保持单段文本")

// 2. 正文中夹杂 magnet 链接，后面紧跟中文标点
let magnet = "测试 magnet:?xt=urn:btih:ABCDEF0123456789&dn=demo.mp4 提取码 1234"
let magnetSegments = JavReviewTextParser.segments(from: magnet)
expect(magnetSegments.count == 3, "magnet 应切成 文本/链接/文本，实际 \(magnetSegments.count)")
if case .resourceLink(let link) = magnetSegments[1] {
    expect(link == "magnet:?xt=urn:btih:ABCDEF0123456789&dn=demo.mp4", "magnet 链接被错误截断：\(link)")
    expect(JavReviewTextParser.isResourceLink(link), "magnet 应判定为资源链接")
    expect(!JavReviewTextParser.isED2KLink(link), "magnet 不应判定为 ed2k")
} else {
    expect(false, "magnet 片段应为 resourceLink")
}

// 3. ed2k 链接（含管道符与结尾斜杠）完整保留
let ed2kText = "LTX分享 ed2k://|file|demo.mp4|123|ABC|/，欢迎自取"
let ed2kSegments = JavReviewTextParser.segments(from: ed2kText)
expect(ed2kSegments.count == 3, "ed2k 应切成 文本/链接/文本")
if case .resourceLink(let link) = ed2kSegments[1] {
    expect(link == "ed2k://|file|demo.mp4|123|ABC|/", "ed2k 链接被错误截断：\(link)")
    expect(JavReviewTextParser.isED2KLink(link), "ed2k 应判定为 ed2k 链接")
    expect(JavReviewTextParser.isResourceLink(link), "ed2k 应判定为资源链接")
} else {
    expect(false, "ed2k 片段应为 resourceLink")
}

// 4. 同一评论包含多个链接
let multi = "magnet:?xt=urn:btih:1111111111111111111111111111111111111111\ned2k://|file|b.mp4|456|DEF|/"
let multiSegments = JavReviewTextParser.segments(from: multi)
let multiLinks = multiSegments.compactMap { segment -> String? in
    if case .resourceLink(let value) = segment { return value }
    return nil
}
expect(multiLinks.count == 2, "应识别 2 条资源链接，实际 \(multiLinks.count)")

// 5. 链接后的句号 / 逗号等尾部标点要剥离
let trimmed = JavReviewTextParser.segments(from: "magnet:?xt=urn:btih:FFFF.")
if case .resourceLink(let link) = trimmed.first {
    expect(link == "magnet:?xt=urn:btih:FFFF", "尾部句号不应进入链接：\(link)")
} else {
    expect(false, "应识别链接")
}

// 6. 非法前缀不判定为资源链接
expect(!JavReviewTextParser.isResourceLink("magnet:?") , "空 magnet 不应判定为链接")
expect(!JavReviewTextParser.isResourceLink("https://example.com/a.magnet"), "普通网页链接不应判定")
expect(!JavReviewTextParser.isResourceLink("ed2k://"), "空 ed2k 不应判定为链接")

print("jav_review_text_test PASS cases=6")