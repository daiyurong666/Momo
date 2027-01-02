import Foundation

/// 115 在线产物引用：把 pickcode 编成应用内 URL，仅用于列表/详情/封面裁剪在线预览。
/// 不生成磁盘文件，不依赖 UIKit；真正的 115 取链与下载在 Peach115OnlineArtifactLoader。
public struct Peach115OnlineArtifactRef: Equatable, Sendable {
    public var pickCode: String
    public var fileID: String
    public var accountID: String
    public var name: String

    public init(pickCode: String, fileID: String = "", accountID: String = "", name: String = "") {
        self.pickCode = pickCode
        self.fileID = fileID
        self.accountID = accountID
        self.name = name
    }
}

public enum Peach115OnlineArtifactSource {
    public static let scheme = "mom115"
    public static let host = "file"

    /// 生成 mom115://file?pick=...&fid=...&acc=...&name=... 形式的应用内地址。
    public static func urlString(pickCode: String, fileID: String = "", accountID: String = "", name: String = "") -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        var items: [URLQueryItem] = [URLQueryItem(name: "pick", value: pickCode)]
        if !fileID.isEmpty { items.append(URLQueryItem(name: "fid", value: fileID)) }
        if !accountID.isEmpty { items.append(URLQueryItem(name: "acc", value: accountID)) }
        if !name.isEmpty { items.append(URLQueryItem(name: "name", value: name)) }
        components.queryItems = items
        return components.string ?? "\(scheme)://\(host)?pick=\(pickCode)"
    }

    public static func parse(_ value: String) -> Peach115OnlineArtifactRef? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == host else { return nil }
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item -> (String, String)? in
            guard let value = item.value else { return nil }
            return (item.name, value)
        })
        let pick = query["pick"] ?? ""
        guard !pick.isEmpty else { return nil }
        return Peach115OnlineArtifactRef(
            pickCode: pick,
            fileID: query["fid"] ?? "",
            accountID: query["acc"] ?? "",
            name: query["name"] ?? ""
        )
    }

    public static func is115OnlineURL(_ value: String) -> Bool {
        parse(value) != nil
    }

    public static func displayName(for value: String) -> String {
        parse(value)?.name ?? ""
    }
}

/// 115 已有产物的纯函数选择结果：NFO、封面、按文件名排序的前 5 张剧照。
public struct Peach115RemoteArtifactSelection: Sendable {
    public var code: String
    public var nfo: Peach115Entry
    public var poster: Peach115Entry?
    public var stills: [Peach115Entry]

    public init(code: String, nfo: Peach115Entry, poster: Peach115Entry?, stills: [Peach115Entry]) {
        self.code = code
        self.nfo = nfo
        self.poster = poster
        self.stills = stills
    }

    public func onlinePosterURLString(accountID: String) -> String? {
        guard let poster else { return nil }
        return Peach115OnlineArtifactSource.urlString(
            pickCode: poster.pickCode,
            fileID: poster.fileID,
            accountID: accountID,
            name: poster.name
        )
    }

    public func onlineStillURLStrings(accountID: String, limit: Int = 5) -> [String] {
        stills.prefix(limit).map { entry in
            Peach115OnlineArtifactSource.urlString(
                pickCode: entry.pickCode,
                fileID: entry.fileID,
                accountID: accountID,
                name: entry.name
            )
        }
    }
}

public enum Peach115OnlineArtifactSelection {
    /// 从本目录（父目录 + 同番号子目录）候选中选出 NFO、封面、剧照。
    /// 完整度判定沿用 PeachMediaScanner.artifactsComplete，保证与扫描阶段口径一致。
    public static func select(
        candidates: [Peach115Entry],
        code: String,
        videoFileName: String,
        config: PeachArtifactConfig
    ) -> Peach115RemoteArtifactSelection? {
        let usable = candidates.filter { !$0.isDirectory && !$0.pickCode.isEmpty }
        let names = Set(usable.map(\.name))
        guard PeachMediaScanner.artifactsComplete(names: names, code: code, videoFileName: videoFileName, config: config) else {
            return nil
        }
        guard let nfo = usable.first(where: {
            PeachMediaScanner.classification(for: $0.name, code: code, videoFileName: videoFileName) == .nfo
        }) else { return nil }
        var poster: Peach115Entry?
        if config.scrapePoster {
            poster = usable.first(where: {
                PeachMediaScanner.classification(for: $0.name, code: code, videoFileName: videoFileName) == .poster
            })
            if poster == nil { return nil }
        }
        var stills: [Peach115Entry] = []
        if config.scrapeStill {
            stills = usable.filter {
                PeachMediaScanner.classification(for: $0.name, code: code, videoFileName: videoFileName) == .still
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if stills.isEmpty { return nil }
            stills = Array(stills.prefix(5))
        }
        return Peach115RemoteArtifactSelection(code: code, nfo: nfo, poster: poster, stills: stills)
    }
}