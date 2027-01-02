import Foundation

func check(_ condition: Bool, _ message: String) {
    if condition { print("  ✓ \(message)") } else { print("  ✗ \(message)"); exit(1) }
}

let fixture = """
<html><body>
<section class="page-shell video-detail-previews"><div id="preview-gallery" class="preview-gallery"><div class="preview-gallery__grid">
<a class="preview-gallery__trigger" href="https://c0.jdbstatic.com/samples/bk/bKAwxB_l_0.jpg" data-pswp-width="1600" aria-label="查看大图 1"><img src="https://c0.jdbstatic.com/samples/bk/bKAwxB_l_0.jpg" alt=""></a>
<a class="preview-gallery__trigger" href="https://c0.jdbstatic.com/samples/bk/bKAwxB_l_1.jpg"><img src="https://c0.jdbstatic.com/samples/bk/bKAwxB_l_1.jpg" alt=""></a>
<a class="preview-gallery__trigger" href="https://c0.jdbstatic.com/samples/bk/bKAwxB_l_2.jpg"><img src="https://c0.jdbstatic.com/samples/bk/bKAwxB_l_2.jpg" alt=""></a>
</div></div></section>
<script>const mock = '<a href="https://evil.example/ad.jpg">';</script></body></html>
"""
let base = URL(string: "https://javranking.cc/zh-hans/videos/101/")!
let parsed = JavRankingStillsParser.parse(fixture, baseURL: base)
check(parsed.count == 3, "JavRanking #preview-gallery 提取 3 张剧照")
check(parsed[0] == "https://c0.jdbstatic.com/samples/bk/bKAwxB_l_0.jpg", "首张剧照 URL 正确")
check(!parsed.contains(where: { $0.contains("evil.example") }), "脚本内广告 URL 不被误抓")

let dmmFixture = """
<div id="preview-gallery"><a class="preview-gallery__trigger" href="//pics.dmm.co.jp/digital/video/snos00334/snos00334jp-1.jpg"><img src="relative/sample.jpg"></a></div>
"""
let dmm = JavRankingStillsParser.parse(dmmFixture, baseURL: URL(string: "https://javranking.cc/zh-hans/videos/1/")!)
check(dmm.count == 1 && dmm[0] == "https://pics.dmm.co.jp/digital/video/snos00334/snos00334jp-1.jpg", "DMM 协议相对剧照可解析为 https")

let dedup = fixture + fixture
let unique = JavRankingStillsParser.parse(dedup, baseURL: base)
check(unique.count == 3, "剧照去重稳定")
print("jav_stills_test passed: \(parsed.count) stills")
