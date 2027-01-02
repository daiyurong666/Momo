import Foundation

struct ImportCheck: Codable {
    var slug: String
    var ok: Bool
    var id: String?
    var name: String?
    var version: String?
    var channels: Int?
    var origin: String?
    var mode: String?
    var imageDecrypt: Bool?
    var error: String?
}

func checkImport(file: URL, slug: String) -> ImportCheck {
    guard let data = try? Data(contentsOf: file), !data.isEmpty else {
        return ImportCheck(slug: slug, ok: false, error: "文件为空或无法读取")
    }
    if let text = String(data: data, encoding: .utf8) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") else { return ImportCheck(slug: slug, ok: false, error: "非 JSON 对象") }
    } else {
        return ImportCheck(slug: slug, ok: false, error: "UTF-8 解码失败")
    }
    let decoder = JSONDecoder()
    let package: SubscriptionPackage
    do {
        package = try decoder.decode(SubscriptionPackage.self, from: data)
    } catch {
        return ImportCheck(slug: slug, ok: false, error: "模型解码失败: \(error.localizedDescription)")
    }
    guard package.schemaVersion == 1 else {
        return ImportCheck(slug: slug, ok: false, id: package.id, error: "schemaVersion=\(package.schemaVersion)")
    }
    guard !package.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return ImportCheck(slug: slug, ok: false, error: "缺 manifest.id")
    }
    guard !package.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return ImportCheck(slug: slug, ok: false, id: package.id, error: "缺 manifest.name")
    }
    guard let code = package.code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return ImportCheck(slug: slug, ok: false, id: package.id, error: "缺 code")
    }
    if let kind = package.runtime?.kind, kind != "quickjs" {
        return ImportCheck(slug: slug, ok: false, id: package.id, error: "不支持 runtime=\(kind)")
    }
    let channels = (package.catalog?.channels ?? []).filter { ($0.kind ?? "video").lowercased() != "post" }
    return ImportCheck(
        slug: slug,
        ok: true,
        id: package.id,
        name: package.name,
        version: package.version,
        channels: channels.count,
        origin: package.primaryOrigin,
        mode: package.network?.mode ?? "http",
        imageDecrypt: package.media?.imageDecrypt != nil,
        error: nil
    )
}

struct ParseCheck: Codable {
    var slug: String
    var moduleLoaded: Bool?
    var homeItems: Int?
    var firstItemID: String?
    var firstItemTitle: String?
    var firstItemCover: String?
    var detailEpisodes: Int?
    var detailRelated: Int?
    var playbackURL: String?
    var playbackHeaderKeys: [String]?
    var error: String?
}

func dictValue(_ any: Any?) -> Any? {
    guard let any else { return nil }
    if let dict = any as? [String: Any] { return dict }
    if let arr = any as? [Any] { return arr }
    if let str = any as? String { return str }
    if let num = any as? NSNumber { return num }
    if any is NSNull { return NSNull() }
    return nil
}

let args = CommandLine.arguments
let root = URL(fileURLWithPath: args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath)

// 1) 订阅导入校验
let packagesDir = root.appendingPathComponent("packages")
let files = (try? FileManager.default.contentsOfDirectory(at: packagesDir, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
var imports: [ImportCheck] = []
for file in files {
    let slug = file.deletingPathExtension().lastPathComponent
    imports.append(checkImport(file: file, slug: slug))
}
let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try? enc.encode(imports).write(to: root.appendingPathComponent("import_results.json"))
let importOK = imports.filter { $0.ok }.count
print("导入校验: \(importOK)/\(imports.count) 通过")
for bad in imports where !bad.ok { print("IMPORT_FAIL \(bad.slug): \(bad.error ?? "")") }

// 2) 使用项目中的 HubValueParser 解析运行时原始返回值
let rawDir = root.appendingPathComponent("raw_results")
let rawFiles = (try? FileManager.default.contentsOfDirectory(at: rawDir, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
var parsedAll: [ParseCheck] = []
for file in rawFiles {
    let slug = file.deletingPathExtension().lastPathComponent
    guard let data = try? Data(contentsOf: file),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        parsedAll.append(ParseCheck(slug: slug, moduleLoaded: nil, error: "worker 结果无法解析"))
        continue
    }
    let stages = obj["stages"] as? [String: Any] ?? [:]
    let samples = obj["samples"] as? [String: Any] ?? [:]
    let loadOK = (stages["load"] as? [String: Any])?["ok"] as? Bool
    var check = ParseCheck(slug: slug, moduleLoaded: loadOK, error: nil)
    var fallback = HubItem(id: "fallback", title: "fallback", cover: "")
    if let raw = dictValue(samples["homeRaw"]) {
        let page = HubValueParser.page(raw, requestedPage: 1, size: 24)
        check.homeItems = page.items.count
        if let first = page.items.first {
            fallback = first
            check.firstItemID = first.id
            check.firstItemTitle = first.title
            check.firstItemCover = first.cover
        }
    } else { check.homeItems = 0 }
    if let raw = dictValue(samples["detailRaw"]) {
        let detail = HubValueParser.detail(raw, fallback: fallback, related: samples["relatedRaw"])
        check.detailEpisodes = detail.episodes.count
        check.detailRelated = detail.related.count
        if let first = check.firstItemID, first == "fallback", !detail.item.id.isEmpty {
            check.firstItemID = detail.item.id
        }
    }
    if let raw = dictValue(samples["playbackRaw"]) {
        let pb = HubValueParser.playback(raw, fallbackTitle: fallback.title, episode: 1)
        check.playbackURL = pb?.videoURL
        check.playbackHeaderKeys = pb?.headers.keys.sorted()
    }
    if check.playbackURL == nil, let stagePB = stages["playback"] as? [String: Any], (stagePB["ok"] as? Bool) == true {
        check.error = "runtime 返回了播放结构但 HubValueParser.playback 未解析出 URL"
    }
    parsedAll.append(check)
}
try? enc.encode(parsedAll).write(to: root.appendingPathComponent("swift_parse_results.json"))
let parsePlaybackCount = parsedAll.filter { $0.playbackURL != nil }.count
print("解析校验: \(parsedAll.count) 个结果, HubValueParser 解析出播放地址 \(parsePlaybackCount) 个")
for p in parsedAll where p.error == "runtime 返回了播放结构但 HubValueParser.playback 未解析出 URL" {
    print("PARSE_FAIL \(p.slug)")
}
