import Foundation

var failures: [String] = []
func check(_ condition: Bool, _ message: String) {
    if condition { print("[PASS] \(message)") }
    else { print("[FAIL] \(message)"); failures.append(message) }
}

let html = """
<html><head><title>测试作品</title></head><body>
<div class="swiper p-slider">
  <div class="swiper-wrapper">
    <div class="swiper-slide"><img class="swiper-lazy" data-src="https://cdn.example/PPPD-695-pl.jpg" src="placeholder.gif"></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src="https://cdn.example/PPPD-695-1.jpg"></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src="https://cdn.example/PPPD-695-2.jpg"></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src="https://cdn.example/PPPD-695-3.jpg"></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src='https://cdn.example/PPPD-695-4.jpg'></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src="https://cdn.example/PPPD-695-5.jpg?x=1&amp;y=2"></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src="/works/sample/extra.jpg"></div>
    <div class="swiper-slide"><img class="swiper-lazy" data-src="https://cdn.example/PPPD-695-1.jpg"></div>
  </div>
</div>
<img class="actor-avatar" data-src="https://cdn.example/avatar.jpg">
<img class="footer-banner" data-lazy-src="https://cdn.example/footer.jpg">
</body></html>
"""

let base = URL(string: "https://example.com/works/detail/pppd695")!
let urls = PeachMakerArtworkExtractor.sliderImageURLs(in: html, base: base)
check(urls.count == 7, "完整提取 slider 内 6 张作品图 + 1 张相对路径图，去重后共 7 张（实际 \(urls.count)）")
check(urls.first == "https://cdn.example/PPPD-695-pl.jpg", "第一张 p-slider 图作为封面")
check(urls.contains("https://cdn.example/PPPD-695-5.jpg?x=1&y=2"), "HTML 实体 &amp; 正确解码")
check(urls.contains("https://example.com/works/sample/extra.jpg"), "相对路径按详情页 URL 解析为绝对地址")
check(!urls.contains(where: { $0.contains("avatar.jpg") || $0.contains("footer.jpg") }), "不把头像/页脚懒加载图混入剧照")
check(!urls.contains(where: { $0.hasSuffix("-ps.jpg") }), "不派生低清 -ps.jpg 缩略图")

let many = (1...20).map { "<img class=\"swiper-lazy\" data-src=\"https://cdn.example/p-\($0).jpg\">" }.joined()
let capped = PeachMakerArtworkExtractor.sliderImageURLs(in: "<div class=\"p-slider\">\(many)</div>", base: base)
check(capped.count == PeachMakerArtworkExtractor.maxSliderImages, "超过上限时截断到 \(PeachMakerArtworkExtractor.maxSliderImages) 张（实际 \(capped.count)）")

let fallbackHTML = "<div class=\"p-slider\"><img src=\"https://cdn.example/fallback-1.jpg\"><img data-src=\"https://cdn.example/fallback-2.jpg\"></div>"
let fallback = PeachMakerArtworkExtractor.sliderImageURLs(in: fallbackHTML, base: base)
check(fallback.contains("https://cdn.example/fallback-2.jpg"), "无 swiper-lazy 标记时回退读取 data-src")

if failures.isEmpty {
    print("RESULT: PASS（makers 图库提取夹具全部通过）")
    exit(0)
} else {
    print("RESULT: FAIL（\(failures.count) 项）")
    for item in failures { print("  - \(item)") }
    exit(1)
}