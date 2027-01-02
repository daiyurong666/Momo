import Foundation

// LTX 内置目录编解码与合并纯逻辑实测（Linux 同源编译 LTXModels.swift + LTXCatalogCodec.swift）
var checks = 0
var failures: [String] = []

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    checks += 1
    if !cond {
        failures.append(detail.isEmpty ? name : "\(name) ← \(detail)")
    }
}

let env = ProcessInfo.processInfo.environment
let fixtureDir = env["LTX_FIXTURE_DIR"] ?? FileManager.default.currentDirectoryPath
let catalogPath = env["LTX_CATALOG"] ?? "Resources/LTXCatalog.json"
let liveSitemapPath = env["LTX_LIVE_SITEMAP"] ?? "/tmp/ltx_sitemap.xml"

// 1. 真实详情页夹具解析（NAMH-084）
let movieHTMLPath = fixtureDir + "/fixture_movie.html"
if let html = try? String(contentsOfFile: movieHTMLPath, encoding: .utf8) {
    if let item = LTXCatalogCodec.parseMovieHTML(html, fallbackCode: "NAMH-084") {
        check("真实详情页解析成功", item.code == "NAMH-084", "code=\(item.code)")
        check("真实详情页标题非空", !item.title.isEmpty && !item.titleZh.isEmpty)
        check("真实详情页演员非空", !item.actors.isEmpty, "actors=\(item.actors)")
        check("真实详情页封面是 URL", item.cover.hasPrefix("https://"), item.cover)
        check("真实详情页尺寸 > 0", item.size > 0, "\(item.size)")
        check("真实详情页评分 > 0", item.score > 0, "\(item.score)")
        check("真实详情页类型已转中文", item.genres.contains("制服") && item.genres.contains("校服"), "genres=\(item.genres)")
        check("真实详情页未知 genre 不丢弃", !item.genres.isEmpty && item.genres.allSatisfy { !$0.isEmpty })
        check("真实详情页 link 为空不编造", item.link.isEmpty && !item.hasPlayableLink)
        check("真实详情页 added_at 解析", item.addedAt > 0, "\(item.addedAt)")
    } else {
        check("真实详情页解析成功", false, "parseMovieHTML 返回 nil")
    }
} else {
    check("真实详情页夹具存在", false, movieHTMLPath)
}

// 2. sitemap 解析
let sitemapPath = fixtureDir + "/fixture_sitemap.xml"
if let xml = try? String(contentsOfFile: sitemapPath, encoding: .utf8) {
    let codes = LTXCatalogCodec.parseSitemapCodes(xml)
    check("sitemap 夹具解析 5 条", codes.count == 5, "\(codes)")
    check("sitemap 番号正确", codes.contains("107SENN-006") && codes.contains("200GANA-1131"))
} else {
    check("sitemap 夹具存在", false, sitemapPath)
}
check("sitemap 非 movie URL 被过滤", LTXCatalogCodec.parseSitemapCodes("<urlset><loc>https://ltxlib.dpdns.org/</loc><loc>https://ltxlib.dpdns.org/playlist</loc></urlset>").isEmpty)
check("sitemap 重复番号去重", LTXCatalogCodec.parseSitemapCodes("<loc>https://ltxlib.dpdns.org/movie/A-1</loc><loc>https://ltxlib.dpdns.org/movie/A-1</loc>").count == 1)
check("非法 HTML 返回 nil", LTXCatalogCodec.parseMovieHTML("<html><body>no init</body></html>", fallbackCode: "X") == nil)
check("损坏 JSON 返回 nil", LTXCatalogCodec.parseMovieHTML("<script id=\"__LTX_INIT__\">{bad json}</script>", fallbackCode: "X") == nil)

// 2b. 真实首页夹具解析（站点先更新首页、sitemap 后收录时靠它实时发现）
let homeHTMLPath = fixtureDir + "/fixture_home.html"
if let homeHTML = try? String(contentsOfFile: homeHTMLPath, encoding: .utf8) {
    let homeCodes = LTXCatalogCodec.parseInitCodes(homeHTML)
    check("真实首页解析出最新番号", homeCodes.count == 60, "\(homeCodes.count)")
    check("真实首页包含新增 EKW-018", homeCodes.contains("EKW-018"))
    check("真实首页番号去重且非空", Set(homeCodes).count == homeCodes.count && homeCodes.allSatisfy { !$0.isEmpty })
    check("真实首页首条 NAMH-084 解析", homeCodes.first == "NAMH-084", homeCodes.first ?? "nil")
} else {
    check("真实首页夹具存在", false, homeHTMLPath)
}
let syntheticInit = "<script id=\"__LTX_INIT__\">{\"firstPage\":{\"items\":[{\"code\":\"H-001\"},{\"code\":\"H-001\"},{\"code\":\"\"},{\"code\":\"H-002\"}]}}</script>"
check("首页代码解析去重与过滤空值", LTXCatalogCodec.parseInitCodes(syntheticInit) == ["H-001", "H-002"])
check("首页非法 HTML 返回空数组", LTXCatalogCodec.parseInitCodes("<html>no init</html>").isEmpty)

// 3. 多层合并：内置层 + 运行期缓存层（保留直链）
let baseA = LTXItem(code: "A-001", title: "旧标题", actors: ["演员A"], date: "2026-01-01", cover: "https://c/a.jpg", size: 1000, genres: ["制服"], addedAt: 100)
let cacheA = LTXItem(code: "A-001", title: "新标题", actors: ["演员A"], date: "2026-01-01", cover: "https://c/a.jpg", size: 1000, link: "magnet:?xt=urn:btih:abc", linkType: "magnet", genres: ["制服"], addedAt: 100)
let cacheB = LTXItem(code: "B-002", title: "新增B", link: "ed2k://|file|b.mp4|123|HASH|/", linkType: "ed2k", addedAt: 300)
let mergedLayers = LTXCatalogCodec.mergeLayers([[baseA], [cacheA, cacheB]])
check("多层合并数量", mergedLayers.count == 2, "\(mergedLayers.count)")
check("后层覆盖标题", mergedLayers["A-001"]?.title == "新标题")
check("后层空直链保留旧直链", mergedLayers["A-001"]?.link.hasPrefix("magnet:") == true)
check("缓存独有条目保留", mergedLayers["B-002"]?.hasPlayableLink == true)
let ordered = LTXCatalogCodec.ordered(mergedLayers)
check("排序按 addedAt 倒序", ordered.first?.code == "B-002" && ordered.last?.code == "A-001")

// 4. 运行期新增合并：保留旧直链/非空元数据，不丢条目，不让空占位擦除旧数据
let existingLink = LTXItem(code: "C-003", title: "C", link: "magnet:?xt=urn:btih:keep", linkType: "magnet", addedAt: 50)
let incomingC = LTXItem(code: "C-003", title: "C 元数据更新", link: "", addedAt: 50)
let incomingD = LTXItem(code: "D-004", title: "D", addedAt: 400)
let mergedIncoming = LTXCatalogCodec.mergeIncoming(existing: ["C-003": existingLink], incoming: [incomingC, incomingD])
check("增量合并不丢旧条目", mergedIncoming.count == 2)
check("增量合并保留旧直链", mergedIncoming["C-003"]?.link == "magnet:?xt=urn:btih:keep")
check("增量合并更新标题", mergedIncoming["C-003"]?.title == "C 元数据更新")
check("增量合并加入新条目", mergedIncoming["D-004"]?.title == "D")
let mergedOrder = LTXCatalogCodec.ordered(mergedIncoming)
check("新增排最前", mergedOrder.first?.code == "D-004")
let richOld = LTXItem(code: "R-001", title: "完整标题", titleZh: "中文标题", actors: ["演员"], date: "2026-01-01", maker: "厂商", cover: "https://c/r.jpg", shot: "https://s/r.jpg", url: "https://u/r", score: 4.2, size: 12345, link: "magnet:?xt=urn:btih:rich", linkType: "magnet", genres: ["剧情"], addedAt: 123)
let blankIncoming = LTXItem(code: "R-001", title: "", titleZh: "", actors: [], date: "", maker: "", cover: "", shot: "", url: "", score: 0, size: 0, link: "", linkType: "", genres: [], addedAt: 0)
let protected = LTXCatalogCodec.mergeItem(existing: richOld, incoming: blankIncoming)
check("空占位标题不擦除旧标题", protected.title == "完整标题" && protected.titleZh == "中文标题")
check("空占位封面/演员/分类不擦除旧值", protected.cover == "https://c/r.jpg" && protected.actors == ["演员"] && protected.genres == ["剧情"])
check("空占位尺寸/评分/时间不擦除旧值", protected.size == 12345 && protected.score == 4.2 && protected.addedAt == 123)
check("空占位保留旧直链", protected.link == "magnet:?xt=urn:btih:rich" && protected.linkType == "magnet")

// 5. 分页边界
let many = (0..<130).map { LTXItem(code: String(format: "P-%03d", $0), addedAt: Int64(1000 - $0)) }
let page1 = LTXCatalogCodec.page(items: many, offset: 0, limit: 60, snapshotPrefix: "embedded")
check("首页 60 条", page1.items.count == 60 && page1.total == 130 && page1.hasMore)
let page2 = LTXCatalogCodec.page(items: many, offset: 60, limit: 60, snapshotPrefix: "embedded")
check("第二页 60 条", page2.items.count == 60 && page2.hasMore)
let page3 = LTXCatalogCodec.page(items: many, offset: 120, limit: 60, snapshotPrefix: "embedded")
check("尾页 10 条且无更多", page3.items.count == 10 && !page3.hasMore)
let pageEmpty = LTXCatalogCodec.page(items: many, offset: 999, limit: 60, snapshotPrefix: "embedded")
check("越界 offset 返回空页", pageEmpty.items.isEmpty && pageEmpty.total == 130)
let pageZero = LTXCatalogCodec.page(items: many, offset: -5, limit: 0, snapshotPrefix: "embedded")
check("负 offset / 零 limit 安全", pageZero.items.isEmpty && pageZero.offset == 0)

// 6. Codable 往返（added_at / linkType / genres）
let encoder = JSONEncoder()
let decoder = JSONDecoder()
if let data = try? encoder.encode(incomingC), let back = try? decoder.decode(LTXItem.self, from: data) {
    check("Codable 往返保留 added_at", back.addedAt == 50, "\(back.addedAt)")
    check("Codable 往返保留空直链", back.link.isEmpty)
}
let rawJSON = "{\"code\":\"Z-1\",\"title\":\"Z\",\"size\":123456,\"score\":\"4.5\",\"added_at\":999}"
if let rawData = rawJSON.data(using: .utf8), let decoded = try? decoder.decode(LTXItem.self, from: rawData) {
    check("容错解码字符串评分", decoded.score == 4.5, "\(decoded.score)")
    check("容错解码 added_at", decoded.addedAt == 999)
    check("缺省字段不崩", decoded.actors.isEmpty && decoded.genres.isEmpty && decoded.link.isEmpty)
} else {
    check("容错解码", false)
}

// 7. 真实内置目录检查（完整抓取后执行）
if let data = try? Data(contentsOf: URL(fileURLWithPath: catalogPath)),
   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
   let rawItems = root["items"] as? [[String: Any]] {
    let items = rawItems.compactMap { LTXItem(dictionary: $0) }
    if let itemsData = try? JSONSerialization.data(withJSONObject: rawItems),
       let codableItems = try? JSONDecoder().decode([LTXItem].self, from: itemsData) {
        check("内置目录 Codable 全量解码", codableItems.count == items.count, "\(codableItems.count) vs \(items.count)")
        check("Codable 解码 addedAt 保留", (codableItems.first?.addedAt ?? 0) > 0, "\(codableItems.first?.addedAt ?? 0)")
    } else {
        check("内置目录 Codable 全量解码", false, "JSONDecoder 返回 nil")
    }
    let unique = Set(items.map(\.code))
    check("内置目录可解码", !items.isEmpty, "items=\(items.count)")
    check("内置目录 code 去重", unique.count == items.count, "items=\(items.count) unique=\(unique.count)")
    check("内置目录覆盖 9000+", items.count >= 9000, "count=\(items.count)")
    let withTitle = items.filter { !$0.title.isEmpty }.count
    let withCover = items.filter { !$0.cover.isEmpty }.count
    let withEffectiveTitle = items.filter { !$0.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.displayTitle != $0.code }.count
    let withEffectiveCover = items.filter { !$0.coverURLString.isEmpty }.count
    let withActors = items.filter { !$0.actors.isEmpty }.count
    let withGenres = items.filter { !$0.genres.isEmpty }.count
    let withLink = items.filter(\.hasPlayableLink).count
    check("内置目录标题覆盖 >= 95%", Double(withTitle) / Double(max(items.count, 1)) >= 0.95, "\(withTitle)/\(items.count)")
    check("内置目录封面覆盖 >= 90%", Double(withCover) / Double(max(items.count, 1)) >= 0.90, "\(withCover)/\(items.count)")
    check("内置目录有效封面(cover/shot)覆盖 >= 99%", Double(withEffectiveCover) / Double(max(items.count, 1)) >= 0.99, "\(withEffectiveCover)/\(items.count)")
    check("内置目录有效标题(title/title_zh)覆盖 >= 99%", Double(withEffectiveTitle) / Double(max(items.count, 1)) >= 0.99, "\(withEffectiveTitle)/\(items.count)")
    check("内置目录演员覆盖 >= 90%", Double(withActors) / Double(max(items.count, 1)) >= 0.90, "\(withActors)/\(items.count)")
    check("内置目录分类覆盖 >= 85%", Double(withGenres) / Double(max(items.count, 1)) >= 0.85, "\(withGenres)/\(items.count)")
    check("内置目录所有封面为 https", items.filter { !$0.cover.isEmpty && !$0.cover.hasPrefix("https://") }.isEmpty)
    check("内置目录直链统计不编造", withLink == (root["linksIncluded"] as? Int ?? -1), "actual=\(withLink) meta=\(root["linksIncluded"] ?? "nil")")
    check("内置目录已按 addedAt 倒序", zip(items, items.dropFirst()).allSatisfy { $0.addedAt >= $1.addedAt })
    let pages = (items.count + 59) / 60
    check("内置目录分页完整", pages * 60 >= items.count)
    let lastOffset = (pages - 1) * 60
    let lastPage = LTXCatalogCodec.page(items: items, offset: lastOffset, limit: 60, snapshotPrefix: "embedded")
    check("内置目录尾页非空", !lastPage.items.isEmpty && lastPage.items.count <= 60)
    // 抽样 50 条：关键字段与 URL 合法性
    var seed: UInt64 = 0x12345678
    func nextRand() -> UInt64 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return seed
    }
    var sampleOK = true
    var sampleWithTitle = 0
    for _ in 0..<50 {
        let idx = Int(nextRand() % UInt64(items.count))
        let it = items[idx]
        if it.code.isEmpty { sampleOK = false }
        if !it.title.isEmpty { sampleWithTitle += 1 }
        if !it.cover.isEmpty && URL(string: it.cover) == nil { sampleOK = false }
    }
    check("随机 50 条抽样结构合法", sampleOK)
    check("随机 50 条标题命中", sampleWithTitle >= 45, "\(sampleWithTitle)/50")

    // 真实 sitemap 与目录覆盖核对（若本机存在 /tmp/ltx_sitemap.xml）
    if let xml = try? String(contentsOfFile: liveSitemapPath, encoding: .utf8) {
        let codes = LTXCatalogCodec.parseSitemapCodes(xml)
        let missing = codes.filter { !unique.contains($0) }
        check("真实 sitemap 番号全部入库", missing.isEmpty, "sitemap=\(codes.count) missing=\(missing.count) sample=\(missing.prefix(5).map { $0 })")
    }
    print("CATALOG_STATS total=\(items.count) titles=\(withTitle) effectiveTitles=\(withEffectiveTitle) covers=\(withCover) effectiveCovers=\(withEffectiveCover) actors=\(withActors) genres=\(withGenres) links=\(withLink)")
} else {
    check("读取内置目录", false, catalogPath)
}

// 8. 1000 次增量合并稳定性 / 耗时
let t0 = Date()
var stressMap: [String: LTXItem] = [:]
for i in 0..<1000 {
    let item = LTXItem(code: "S-\(i)", title: "Stress \(i)", addedAt: Int64(i))
    stressMap = LTXCatalogCodec.mergeIncoming(existing: stressMap, incoming: [item])
}
let stressMs = Int(Date().timeIntervalSince(t0) * 1000)
check("1000 次增量合并无丢失", stressMap.count == 1000, "\(stressMap.count)")
print("STRESS merge_1000_ms=\(stressMs)")

// 9. 整站磁力 / ed2k 导出格式化：按女优 → 番号 → 链接，多女优分别归类，未标注归入默认组
let exportItems = [
    LTXItem(code: "B-002", actors: ["女优B"], resources: [
        LTXResource(link: "ed2k://|file|b.mp4|123|HASH|/", type: "ed2k"),
        LTXResource(link: "magnet:?xt=urn:btih:bbb", type: "magnet")
    ], addedAt: 2),
    LTXItem(code: "A-001", actors: ["女优A", "女优B"], resources: [
        LTXResource(link: "magnet:?xt=urn:btih:aaa", type: "magnet")
    ], addedAt: 1),
    LTXItem(code: "C-003", actors: [], resources: [
        LTXResource(link: "magnet:?xt=urn:btih:ccc", type: "magnet")
    ], addedAt: 3),
    LTXItem(code: "D-004", actors: ["女优A"], resources: [], addedAt: 4),
    LTXItem(code: "A-002", actors: ["女优A"], resources: [
        LTXResource(link: "magnet:?xt=urn:btih:aaa", type: "magnet")
    ], addedAt: 5)
]
let exportContent = LTXExportFormatter.build(items: exportItems, generatedAt: Date(timeIntervalSince1970: 0))
check("导出含链接条目统计", exportContent.linkedItemCount == 4, "\(exportContent.linkedItemCount)")
check("导出唯一链接统计去重", exportContent.uniqueLinkCount == 4, "\(exportContent.uniqueLinkCount)")
check("导出女优分类含未标注组", exportContent.actressCount == 3, "\(exportContent.actressCount)")
check("导出女优A下方为番号与链接", exportContent.text.contains("女优A\n  A-001\n    magnet:?xt=urn:btih:aaa\n  A-002\n    magnet:?xt=urn:btih:aaa"))
check("导出多女优条目按女优分别列出", exportContent.text.contains("女优B\n  A-001\n    magnet:?xt=urn:btih:aaa\n  B-002"))
check("导出包含磁力与ed2k两种链接", exportContent.text.contains("magnet:?xt=urn:btih:bbb") && exportContent.text.contains("ed2k://|file|b.mp4|123|HASH|/"))
check("导出未标注女优默认分组", exportContent.text.contains("未标注女优\n  C-003\n    magnet:?xt=urn:btih:ccc"))
check("导出无链接条目不编造", !exportContent.text.contains("D-004"))
check("导出文件名为TXT", LTXExportFormatter.fileName(at: Date(timeIntervalSince1970: 0)).hasPrefix("LTX全站磁力_ed2k_") && LTXExportFormatter.fileName(at: Date(timeIntervalSince1970: 0)).hasSuffix(".txt"))
let emptyExport = LTXExportFormatter.build(items: [LTXItem(code: "N-001", actors: ["女优A"], addedAt: 1)], generatedAt: Date(timeIntervalSince1970: 0))
check("无链接导出不产出假链接", emptyExport.uniqueLinkCount == 0 && emptyExport.linkedItemCount == 0 && emptyExport.text.contains("未获取到可导出的磁力 / ed2k 链接"))

print("LTX_CATALOG_SIM checks=\(checks) failures=\(failures.count)")
for f in failures { print("FAIL: \(f)") }
exit(failures.isEmpty ? 0 : 1)