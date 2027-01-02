import Foundation

// 独立解析回归夹具的最小依赖（线上实现分别位于 PeachCodeRules.swift / PeachPerformerRules.swift）。
enum PeachCodeMatcher {
    static func key(_ code: String) -> String {
        code.uppercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

enum PeachPerformerRules {
    static func identityKey(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

func check(_ condition: Bool, _ message: String) {
    if condition {
        print("  ✓ \(message)")
    } else {
        print("  ✗ \(message)")
        exit(1)
    }
}

let v3Fixture = """
{
  "schemaVersion": 3,
  "cols": ["id","code","title","score","scope","cover","date","sub","rank","actors","ltx","dl","uhd","maker","directors"],
  "videos": [
    [2585,"JUX-888","人妻母乳女上司 本庄優花",9,0,"https://static.javranking.cc/video/cover/2585.webp","2016-06-07",1,44581,[["actor-pknw","本庄優花",1],["actor-65x3M","野岛诚",2]],0,0,0,17183,[]],
    [32678,"AVOP-210","测试作品",8,0,1,"2016-09-01",1,120,[["actor-test","测试女优",1]],0,0,0,0,[]]
  ],
  "entities": [
    {"kind":"actor","name":"本庄優花","slug":"actor-pknw","imageUrl":"https://static.javranking.cc/actor/pknw.webp","aliases":["ほんじょう ゆうか"],"score":50,"videoCount":3},
    {"kind":"actor","name":"野岛诚","slug":"actor-65x3M","imageUrl":null,"aliases":[],"score":10,"videoCount":1}
  ]
}
"""

print("JavRanking v3 索引解析回归：")
let fixtureData = Data(v3Fixture.utf8)
let fixtureIndex = PeachJavRankingIndexParser.compact(rawData: fixtureData)
check(fixtureIndex.videosByCode["JUX888"]?.count == 1, "列式 videos 行还原为 JUX-888 作品")
let jux = fixtureIndex.videosByCode["JUX888"]?.first
check((jux?["videoId"] as? String) == "2585", "videoId 正确映射")
check((jux?["releaseDate"] as? String) == "2016-06-07", "releaseDate 正确映射")
check((jux?["coverUrl"] as? String) == "https://static.javranking.cc/video/cover/2585.webp", "封面 URL 正确映射")
let links = (jux?["actorLinks"] as? [[String: Any]]) ?? []
check(links.count == 2, "actorLinks 还原 2 位演员")
check((links.first?["gender"] as? String) == "female" && (links.last?["gender"] as? String) == "male", "actorLinks 性别 1→女 / 2→男正确映射")
check(fixtureIndex.entitiesBySlug["actor-pknw"]?["gender"] as? String == "female", "entities 补全演员性别")
check(fixtureIndex.femaleKeys.contains("本庄優花"), "女演员索引可用")
check(fixtureIndex.maleKeys.contains("野岛诚"), "男演员索引可用")
let avop = fixtureIndex.videosByCode["AVOP210"]?.first
check(avop?["coverUrl"] == nil, "数字封面标志不误当 URL")
check(avop?["videoId"] as? String == "32678", "数字 id 转为字符串")

if FileManager.default.fileExists(atPath: "/tmp/jr.json") {
    let data = try Data(contentsOf: URL(fileURLWithPath: "/tmp/jr.json"))
    let started = Date()
    let index = PeachJavRankingIndexParser.compact(rawData: data)
    let cost = Int(Date().timeIntervalSince(started) * 1000)
    print("线上 v3 索引：codes=\(index.videosByCode.count) entities=\(index.entities.count) 解析=\(cost)ms")
    check(index.videosByCode["JUX888"]?.first?["videoId"] as? String == "2585", "线上索引命中 JUX-888")
    check(index.videosByCode["SSNI424"] != nil, "线上索引命中 SSNI-424")
    check(index.videosByCode["TEAM090"] != nil, "线上索引命中 TEAM-090")
} else {
    print("  · 未发现 /tmp/jr.json，跳过线上索引实读")
}
print("RESULT: PASS — JavRanking v3 解析回归通过")