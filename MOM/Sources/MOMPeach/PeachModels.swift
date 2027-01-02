import Foundation

// MARK: - 媒体库模型（对齐 5.1 PeachMediaFileRecord / PeachMediaMetadata）

public enum PeachMediaSource: Int, Codable, CaseIterable, Sendable {
    case local = 0
    case cloud115 = 1

    public var title: String {
        switch self {
        case .local: return "本地媒体"
        case .cloud115: return "115 网盘"
        }
    }
}

/// 115 刮削产物水化策略（扫描判定 → 刮削阶段）：
/// - `scanArtifactsComplete == false`：扫描已经逐目录列过并判定产物不齐，不再在刮削前重复列 115 远端目录，直接在线刮削补齐；
/// - `scanArtifactsComplete == true`：复用扫描目录快照（含 NFO/封面/剧照 pickcode）水化，快照缺该目录时由读取器安全回退远端列目录；
/// - 本地记录与 forceFresh（重新刮削）不走 115 远端复用。
public enum Peach115ArtifactHydrationPolicy {
    public static func shouldReadRemoteArtifacts(for record: PeachMediaRecord, forceFresh: Bool) -> Bool {
        guard !forceFresh, record.source == .cloud115 else { return false }
        return record.scanArtifactsComplete
    }

    public static func skipLogMessage(for record: PeachMediaRecord) -> String {
        let code = PeachFilenameCodeRules.code(fromFileName: record.name)
        return "跳过 115 远端复列：扫描已判定产物不齐 code=\(code.isEmpty ? "?" : code) 直接在线刮削 record=\(record.id.prefix(12))"
    }
}

public struct PeachMediaRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var source: PeachMediaSource
    public var path: String
    public var name: String
    public var fileExtension: String
    public var bytes: UInt64
    public var directoryIdentifier: String
    public var remoteIdentifier: String
    public var remotePickCode: String
    public var accountID: String
    public var createdAt: Date
    public var scanArtifactsComplete: Bool
    /// `/MOM_STRM` 仅索引条目标记：只用于扫描入库、产物定位与待刮削判断，绝不参与播放。
    public var isSTRMIndexOnly: Bool
    /// 仅索引 STRM 指向的 115 原视频目录；普通媒体为空。
    public var strmOriginalDirectoryID: String

    public init(
        id: String = UUID().uuidString,
        source: PeachMediaSource,
        path: String,
        name: String,
        fileExtension: String = "",
        bytes: UInt64 = 0,
        directoryIdentifier: String = "",
        remoteIdentifier: String = "",
        remotePickCode: String = "",
        accountID: String = "",
        createdAt: Date = Date(),
        scanArtifactsComplete: Bool = false,
        isSTRMIndexOnly: Bool = false,
        strmOriginalDirectoryID: String = ""
    ) {
        self.id = id
        self.source = source
        self.path = path
        self.name = name
        self.fileExtension = fileExtension
        self.bytes = bytes
        self.directoryIdentifier = directoryIdentifier
        self.remoteIdentifier = remoteIdentifier
        self.remotePickCode = remotePickCode
        self.accountID = accountID
        self.createdAt = createdAt
        self.scanArtifactsComplete = scanArtifactsComplete
        self.isSTRMIndexOnly = isSTRMIndexOnly
        self.strmOriginalDirectoryID = strmOriginalDirectoryID
    }

    public enum CodingKeys: String, CodingKey {
        case id = "identifier"
        case source, path, name
        case fileExtension = "extension"
        case bytes, directoryIdentifier, remoteIdentifier, remotePickCode, accountID, createdAt, scanArtifactsComplete
        case isSTRMIndexOnly, strmOriginalDirectoryID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        source = (try? c.decode(PeachMediaSource.self, forKey: .source)) ?? .local
        path = (try? c.decode(String.self, forKey: .path)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        fileExtension = (try? c.decode(String.self, forKey: .fileExtension)) ?? ""
        bytes = (try? c.decode(UInt64.self, forKey: .bytes)) ?? 0
        directoryIdentifier = (try? c.decode(String.self, forKey: .directoryIdentifier)) ?? ""
        remoteIdentifier = (try? c.decode(String.self, forKey: .remoteIdentifier)) ?? ""
        remotePickCode = (try? c.decode(String.self, forKey: .remotePickCode)) ?? ""
        accountID = (try? c.decode(String.self, forKey: .accountID)) ?? ""
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        scanArtifactsComplete = (try? c.decode(Bool.self, forKey: .scanArtifactsComplete)) ?? false
        isSTRMIndexOnly = (try? c.decodeIfPresent(Bool.self, forKey: .isSTRMIndexOnly)) ?? false
        strmOriginalDirectoryID = (try? c.decodeIfPresent(String.self, forKey: .strmOriginalDirectoryID)) ?? ""
    }

    /// 对齐 5.1 稳定标识：source|account|path 的 SHA-256；本地无账号时退化为 source|path。
    public static func stableIdentifier(path: String, source: PeachMediaSource, accountID: String = "") -> String {
        let value = accountID.isEmpty ? "\(source.rawValue)|\(path)" : "\(source.rawValue)|\(accountID)|\(path)"
        return PeachHash.sha256Hex(value)
    }

    public init(
        source: PeachMediaSource,
        path: String,
        name: String,
        fileExtension: String,
        bytes: UInt64,
        directoryIdentifier: String,
        remoteIdentifier: String,
        remotePickCode: String,
        accountID: String
    ) {
        self.init(
            id: Self.stableIdentifier(path: path, source: source, accountID: accountID),
            source: source,
            path: path,
            name: name,
            fileExtension: fileExtension,
            bytes: bytes,
            directoryIdentifier: directoryIdentifier,
            remoteIdentifier: remoteIdentifier,
            remotePickCode: remotePickCode,
            accountID: accountID,
            isSTRMIndexOnly: fileExtension.lowercased() == "strm",
            strmOriginalDirectoryID: fileExtension.lowercased() == "strm" ? directoryIdentifier : ""
        )
    }
}

public enum PeachMediaStatus: String, Codable, Sendable {
    case unscraped
    case scraped
    case failed

    public var title: String {
        switch self {
        case .unscraped: return "待刮削"
        case .scraped: return "已入库"
        case .failed: return "失败"
        }
    }
}

public struct PeachLibraryItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String { record.id }
    public var record: PeachMediaRecord
    public var metadata: PeachMediaMetadata
    public var status: PeachMediaStatus
    public var lastError: String
    public var updatedAt: Date
    public var localPosterPath: String
    public var localNfoPath: String
    /// 5.1 媒体条目 isFavorite：只有详情页点击「喜欢」才置 true，「馆藏作品」只收 true 的条目。
    public var isFavorite: Bool
    /// 5.1 手动裁切覆盖封面：Documents/Covers/<identifier>.jpg；非空且文件存在时优先于刮削封面。
    public var coverPath: String
    /// 5.1 封面覆盖前的原始刮削封面地址，恢复原封面时原样保留。
    public var originalPosterURLString: String
    /// 5.1 DVD 自动裁切规则（正封折痕取景 + 宽展开图切右半 + 黑边裁除）按条目绑定。
    public var autoCropEnabled: Bool
    /// 扫描阶段已判定 115 远端产物齐全、直接计入入库的条目：元数据待后台水化（读取远端 NFO/封面/剧照）。
    public var needsMetadataHydration: Bool

    public init(
        record: PeachMediaRecord,
        metadata: PeachMediaMetadata,
        status: PeachMediaStatus,
        lastError: String = "",
        updatedAt: Date = Date(),
        localPosterPath: String = "",
        localNfoPath: String = "",
        isFavorite: Bool = false,
        coverPath: String = "",
        originalPosterURLString: String = "",
        autoCropEnabled: Bool = true,
        needsMetadataHydration: Bool = false
    ) {
        self.record = record
        self.metadata = metadata
        self.status = status
        self.lastError = lastError
        self.updatedAt = updatedAt
        self.localPosterPath = localPosterPath
        self.localNfoPath = localNfoPath
        self.isFavorite = isFavorite
        self.coverPath = coverPath
        self.originalPosterURLString = originalPosterURLString
        self.autoCropEnabled = autoCropEnabled
        self.needsMetadataHydration = needsMetadataHydration
    }

    enum CodingKeys: String, CodingKey {
        case record, metadata, status, lastError, updatedAt, localPosterPath, localNfoPath
        case isFavorite, coverPath, originalPosterURLString, autoCropEnabled, needsMetadataHydration
    }

    /// 显式解码：旧版本账本 JSON 没有新增字段时必须按默认值补齐，避免整库解码失败清空媒体库。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        record = try c.decode(PeachMediaRecord.self, forKey: .record)
        metadata = try c.decode(PeachMediaMetadata.self, forKey: .metadata)
        status = try c.decode(PeachMediaStatus.self, forKey: .status)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        localPosterPath = try c.decodeIfPresent(String.self, forKey: .localPosterPath) ?? ""
        localNfoPath = try c.decodeIfPresent(String.self, forKey: .localNfoPath) ?? ""
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        coverPath = try c.decodeIfPresent(String.self, forKey: .coverPath) ?? ""
        originalPosterURLString = try c.decodeIfPresent(String.self, forKey: .originalPosterURLString) ?? ""
        autoCropEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCropEnabled) ?? true
        needsMetadataHydration = try c.decodeIfPresent(Bool.self, forKey: .needsMetadataHydration) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(record, forKey: .record)
        try c.encode(metadata, forKey: .metadata)
        try c.encode(status, forKey: .status)
        try c.encode(lastError, forKey: .lastError)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(localPosterPath, forKey: .localPosterPath)
        try c.encode(localNfoPath, forKey: .localNfoPath)
        try c.encode(isFavorite, forKey: .isFavorite)
        try c.encode(coverPath, forKey: .coverPath)
        try c.encode(originalPosterURLString, forKey: .originalPosterURLString)
        try c.encode(autoCropEnabled, forKey: .autoCropEnabled)
        try c.encode(needsMetadataHydration, forKey: .needsMetadataHydration)
    }

    /// 列表/详情统一取封面：手动裁切覆盖 > 本地刮削产物 > 条目内本地封面地址。
    public var effectivePosterPath: String {
        if !coverPath.isEmpty, FileManager.default.fileExists(atPath: coverPath) { return coverPath }
        if !localPosterPath.isEmpty { return localPosterPath }
        if let url = URL(string: metadata.localPosterURLString), url.isFileURL { return url.path }
        return ""
    }

    /// 远程封面地址：手动覆盖时不再拉原图，仅在没有本地覆盖时回退原始刮削地址。
    public var effectiveRemotePosterURLString: String {
        if !coverPath.isEmpty, FileManager.default.fileExists(atPath: coverPath) { return "" }
        return originalPosterURLString.isEmpty ? metadata.posterURLString : originalPosterURLString
    }
}

/// 对齐 5.1 PeachMediaMetadata 全字段；年份/评分保留字符串形态以兼容多源 HTML。
public struct PeachMediaMetadata: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var normalizedTitle: String
    public var normalizedNumber: String
    public var title: String
    public var year: String
    public var plot: String
    public var rating: String
    public var genre: String
    public var releaseDate: String
    public var contentRating: String
    public var posterURLString: String
    public var localPosterURLString: String
    public var country: String
    public var duration: Double
    public var artworkURLStrings: [String]
    public var actorNames: [String]
    public var actorAvatarURLStrings: [String: String]
    public var avatarURLString: String
    public var studio: String
    public var series: String
    public var originalTitle: String
    public var director: String
    public var tags: [String]
    public var sourceName: String
    public var adultVerified: Bool
    public var ageKnown: Bool
    public var minimumPerformerAge: Int
    public var confidence: Double

    public init(
        id: String = UUID().uuidString,
        normalizedTitle: String = "",
        normalizedNumber: String = "",
        title: String = "",
        year: String = "",
        plot: String = "",
        rating: String = "",
        genre: String = "",
        releaseDate: String = "",
        contentRating: String = "18+",
        posterURLString: String = "",
        localPosterURLString: String = "",
        country: String = "",
        duration: Double = 0,
        artworkURLStrings: [String] = [],
        actorNames: [String] = [],
        actorAvatarURLStrings: [String: String] = [:],
        avatarURLString: String = "",
        studio: String = "",
        series: String = "",
        originalTitle: String = "",
        director: String = "",
        tags: [String] = [],
        sourceName: String = "localNFO",
        adultVerified: Bool = true,
        ageKnown: Bool = true,
        minimumPerformerAge: Int = 18,
        confidence: Double = 0
    ) {
        self.id = id
        self.normalizedTitle = normalizedTitle
        self.normalizedNumber = normalizedNumber
        self.title = title
        self.year = year
        self.plot = plot
        self.rating = rating
        self.genre = genre
        self.releaseDate = releaseDate
        self.contentRating = contentRating
        self.posterURLString = posterURLString
        self.localPosterURLString = localPosterURLString
        self.country = country
        self.duration = duration
        self.artworkURLStrings = artworkURLStrings
        self.actorNames = actorNames
        self.actorAvatarURLStrings = actorAvatarURLStrings
        self.avatarURLString = avatarURLString
        self.studio = studio
        self.series = series
        self.originalTitle = originalTitle
        self.director = director
        self.tags = tags
        self.sourceName = sourceName
        self.adultVerified = adultVerified
        self.ageKnown = ageKnown
        self.minimumPerformerAge = minimumPerformerAge
        self.confidence = confidence
    }

    public var effectiveTitle: String {
        if !title.isEmpty { return title }
        if !normalizedTitle.isEmpty { return normalizedTitle }
        return normalizedNumber
    }

    public var displayActors: String {
        actorNames.isEmpty ? "未知演员" : actorNames.joined(separator: " / ")
    }

    public var genreList: [String] {
        var values: [String] = []
        for token in (genre + "," + tags.joined(separator: ",")).components(separatedBy: CharacterSet(charactersIn: ",，/、\n")) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !values.contains(trimmed) { values.append(trimmed) }
        }
        return values
    }

    /// 5.1 `mergeMetadata:into:includeArtwork:`：候选只补空标量；演员按敬称折叠去重合并；
    /// sourceName 逗号累加；剧照与头像按候选顺序追加（剧照可由调用方用 includeArtwork 关闭）。
    public static func merged(base: PeachMediaMetadata, online: PeachMediaMetadata, includeArtwork: Bool = true) -> PeachMediaMetadata {
        var result = base
        func fill(_ keyPath: WritableKeyPath<PeachMediaMetadata, String>, _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if result[keyPath: keyPath].isEmpty && !trimmed.isEmpty { result[keyPath: keyPath] = value }
        }
        fill(\.normalizedNumber, online.normalizedNumber)
        fill(\.normalizedTitle, online.normalizedTitle)
        fill(\.title, online.title)
        fill(\.year, online.year)
        fill(\.plot, online.plot)
        fill(\.rating, online.rating)
        fill(\.genre, online.genre)
        fill(\.releaseDate, online.releaseDate)
        fill(\.contentRating, online.contentRating)
        fill(\.posterURLString, online.posterURLString)
        fill(\.country, online.country)
        fill(\.studio, online.studio)
        fill(\.series, online.series)
        fill(\.originalTitle, online.originalTitle)
        fill(\.director, online.director)
        fill(\.avatarURLString, online.avatarURLString)
        if result.duration <= 0 { result.duration = online.duration }
        if includeArtwork && !online.artworkURLStrings.isEmpty {
            var seen = Set(result.artworkURLStrings)
            for url in online.artworkURLStrings where !seen.contains(url) {
                seen.insert(url)
                result.artworkURLStrings.append(url)
            }
        }
        let primaryNames = PeachPerformerRules.sanitizedNames(result.actorNames)
        var mergedNames = primaryNames
        for name in PeachPerformerRules.sanitizedNames(online.actorNames) {
            if mergedNames.contains(name) { continue }
            if let stem = PeachPerformerRules.foldHonorificName(name), mergedNames.contains(stem) { continue }
            mergedNames.append(name)
        }
        result.actorNames = mergedNames
        if !online.actorAvatarURLStrings.isEmpty {
            var avatars = result.actorAvatarURLStrings
            for (name, url) in online.actorAvatarURLStrings where avatars[name] == nil { avatars[name] = url }
            result.actorAvatarURLStrings = avatars
        }
        if result.tags.isEmpty { result.tags = online.tags }
        result.adultVerified = result.adultVerified || online.adultVerified
        result.ageKnown = result.ageKnown || online.ageKnown
        result.minimumPerformerAge = max(result.minimumPerformerAge, online.minimumPerformerAge)
        if result.confidence < online.confidence { result.confidence = online.confidence }
        if !online.sourceName.isEmpty {
            if result.sourceName.isEmpty || result.sourceName == "filename" || result.sourceName == "localNFO" {
                result.sourceName = online.sourceName
            } else {
                let names = result.sourceName.components(separatedBy: ",")
                if !names.contains(online.sourceName) { result.sourceName += "," + online.sourceName }
            }
        }
        return result
    }

    public var dictionary: [String: Any] {
        [
            "normalizedTitle": normalizedTitle,
            "normalizedNumber": normalizedNumber,
            "title": title,
            "year": year,
            "plot": plot,
            "rating": rating,
            "genre": genre,
            "releaseDate": releaseDate,
            "contentRating": contentRating,
            "posterURLString": posterURLString,
            "country": country,
            "duration": duration,
            "actors": actorNames,
            "studio": studio,
            "series": series,
            "originalTitle": originalTitle,
            "director": director,
            "tags": tags,
            "source": sourceName,
        ]
    }
}

// MARK: - 刮削产物与配置

public enum PeachArtifactKind: String, Codable, CaseIterable, Sendable, Hashable {
    case nfo
    case poster
    case still
    case subtitle

    public var title: String {
        switch self {
        case .nfo: return "NFO"
        case .poster: return "封面"
        case .still: return "剧照"
        case .subtitle: return "字幕"
        }
    }
}

public struct PeachArtifactConfig: Codable, Equatable, Sendable {
    public var scrapeNFO: Bool = true
    public var scrapePoster: Bool = true
    public var scrapeStill: Bool = true
    public var scrapeSubtitle: Bool = false
    public var uploadNFO: Bool = true
    public var uploadPoster: Bool = true
    public var uploadStill: Bool = true
    public var uploadSubtitle: Bool = false
    public var uploadWhenLocalComplete: Bool = false

    public init() {}

    public func scrapeEnabled(_ kind: PeachArtifactKind) -> Bool {
        switch kind {
        case .nfo: return scrapeNFO
        case .poster: return scrapePoster
        case .still: return scrapeStill
        case .subtitle: return scrapeSubtitle
        }
    }

    public func uploadEnabled(_ kind: PeachArtifactKind) -> Bool {
        switch kind {
        case .nfo: return uploadNFO
        case .poster: return uploadPoster
        case .still: return uploadStill
        case .subtitle: return uploadSubtitle
        }
    }

    public mutating func setScrapeEnabled(_ kind: PeachArtifactKind, _ value: Bool) {
        switch kind {
        case .nfo: scrapeNFO = value
        case .poster: scrapePoster = value
        case .still: scrapeStill = value
        case .subtitle: scrapeSubtitle = value
        }
    }

    public mutating func setUploadEnabled(_ kind: PeachArtifactKind, _ value: Bool) {
        switch kind {
        case .nfo: uploadNFO = value
        case .poster: uploadPoster = value
        case .still: uploadStill = value
        case .subtitle: uploadSubtitle = value
        }
    }

    public var scrapeKinds: [PeachArtifactKind] {
        PeachArtifactKind.allCases.filter { scrapeEnabled($0) }
    }

    public var uploadKinds: [PeachArtifactKind] {
        PeachArtifactKind.allCases.filter { uploadEnabled($0) }
    }
}

public struct PeachPipelineConfig: Codable, Equatable, Sendable {
    public var fileSource: String = "all" // all / local / cloud115
    public var maxConcurrent: Int = 12
    /// 刮削并发策略版本：旧配置默认 3/4 上限一次性迁移到 12，避免覆盖用户升级后手动设置的新值。
    public var concurrencyPolicyVersion: Int = 2
    public var requestTimeout: Double = 15
    public var extractNFO: Bool = true
    public var keepExistingArtifacts: Bool = true
    public var personAvatarURLTemplate: String = ""
    public var adultModeEnabled: Bool = true
    public var customProviderBaseURL: String = ""
    public var localScanDirectory: String = ""
    public var artifactConfig: PeachArtifactConfig = PeachArtifactConfig()
    public var organizeIntoCodeFolder: Bool = true
    public var autoUploadArtifacts: Bool = true
    public var autoResumePendingUploads: Bool = true
    public var maxUploadConcurrent: Int = 4
    /// 上传并发策略版本：旧配置默认 2 且设置项此前未真正生效，升级后一次性迁移到多通道默认 4；之后保留用户设置。
    public var uploadConcurrencyPolicyVersion: Int = 2
    public var videoExtensions: [String] = ["mp4", "mov", "m4v", "mkv", "avi", "ts", "wmv", "flv", "webm", "strm"]
    public var minimumFileBytes: UInt64 = 1_048_576
    public var qps: Double = 1.5
    public var qpm: Double = 90
    public var pageSize: Int = 1000
    public var pageSizePolicyVersion: Int = 2
    public var maxScanDepth: Int = 6
    /// 增量扫描：成功扫描后保存目录快照，间隔内只列根目录并扫描新增顶层文件夹；关闭、超时或手动触发后全量对账。
    public var incrementalScanEnabled: Bool = true
    /// 全量对账间隔（24–72 小时）：默认 72 小时；也可在设置页手动立即全量对账。
    public var fullScanIntervalHours: Double = 72
    /// 扫描策略版本：旧版默认 24h，升级后一次性迁移到 72h；之后用户仍可在 24–72h 内自选。
    public var scanPolicyVersion: Int = 2
    /// 有效但未刮削/产物不齐的条目也生成 complete=0 的 STRM 映射单，供重装后进入待刮削。
    public var strmIncludeIncomplete: Bool = true
    /// 已解析的 115 `/MOM_STRM` 平铺目录 ID；为空时上传前自动查找或创建。
    public var strmRemoteDirectoryID: String = ""
    /// 记录 `/MOM_STRM` 对应的 115 账号，切换账号时不复用旧目录 ID。
    public var strmRemoteAccountID: String = ""
    /// 用户自定义番号识别正则（上游 codePatterns）：一行一条，最多 20 条、每条 200 字符。
    public var codePatterns: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case fileSource, maxConcurrent, concurrencyPolicyVersion, requestTimeout, extractNFO, keepExistingArtifacts
        case personAvatarURLTemplate, adultModeEnabled, customProviderBaseURL, localScanDirectory
        case artifactConfig, organizeIntoCodeFolder, autoUploadArtifacts, autoResumePendingUploads
        case maxUploadConcurrent, uploadConcurrencyPolicyVersion, videoExtensions, minimumFileBytes, qps, qpm, pageSize, pageSizePolicyVersion, maxScanDepth
        case incrementalScanEnabled, fullScanIntervalHours, scanPolicyVersion
        case strmIncludeIncomplete, strmRemoteDirectoryID, strmRemoteAccountID, codePatterns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PeachPipelineConfig()
        fileSource = try c.decodeIfPresent(String.self, forKey: .fileSource) ?? defaults.fileSource
        let rawConcurrent = try c.decodeIfPresent(Int.self, forKey: .maxConcurrent) ?? defaults.maxConcurrent
        let storedConcurrencyPolicy = try c.decodeIfPresent(Int.self, forKey: .concurrencyPolicyVersion) ?? 0
        if storedConcurrencyPolicy < 2 && rawConcurrent > 1 && rawConcurrent <= 4 {
            maxConcurrent = defaults.maxConcurrent
        } else {
            maxConcurrent = min(16, max(1, rawConcurrent))
        }
        concurrencyPolicyVersion = 2
        requestTimeout = try c.decodeIfPresent(Double.self, forKey: .requestTimeout) ?? defaults.requestTimeout
        extractNFO = try c.decodeIfPresent(Bool.self, forKey: .extractNFO) ?? defaults.extractNFO
        keepExistingArtifacts = try c.decodeIfPresent(Bool.self, forKey: .keepExistingArtifacts) ?? defaults.keepExistingArtifacts
        personAvatarURLTemplate = try c.decodeIfPresent(String.self, forKey: .personAvatarURLTemplate) ?? defaults.personAvatarURLTemplate
        adultModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .adultModeEnabled) ?? defaults.adultModeEnabled
        customProviderBaseURL = try c.decodeIfPresent(String.self, forKey: .customProviderBaseURL) ?? defaults.customProviderBaseURL
        localScanDirectory = try c.decodeIfPresent(String.self, forKey: .localScanDirectory) ?? defaults.localScanDirectory
        artifactConfig = try c.decodeIfPresent(PeachArtifactConfig.self, forKey: .artifactConfig) ?? defaults.artifactConfig
        organizeIntoCodeFolder = try c.decodeIfPresent(Bool.self, forKey: .organizeIntoCodeFolder) ?? defaults.organizeIntoCodeFolder
        autoUploadArtifacts = try c.decodeIfPresent(Bool.self, forKey: .autoUploadArtifacts) ?? defaults.autoUploadArtifacts
        autoResumePendingUploads = try c.decodeIfPresent(Bool.self, forKey: .autoResumePendingUploads) ?? defaults.autoResumePendingUploads
        let storedUploadConcurrencyPolicy = try c.decodeIfPresent(Int.self, forKey: .uploadConcurrencyPolicyVersion) ?? 0
        let rawUploadConcurrent = try c.decodeIfPresent(Int.self, forKey: .maxUploadConcurrent) ?? defaults.maxUploadConcurrent
        if storedUploadConcurrencyPolicy < 2 && rawUploadConcurrent == 2 {
            // 旧版默认 2 且上传链路实际完全忽略该设置：一次性迁移到默认 4 路；用户明确设置的其他值原样保留。
            maxUploadConcurrent = defaults.maxUploadConcurrent
        } else {
            maxUploadConcurrent = Peach115UploadPolicy.clampedConfiguredChannels(rawUploadConcurrent)
        }
        uploadConcurrencyPolicyVersion = 2
        let decodedExtensions = try c.decodeIfPresent([String].self, forKey: .videoExtensions) ?? defaults.videoExtensions
        let legacyDefaultExtensions = ["mp4", "mkv", "mov", "avi", "wmv", "flv", "m4v", "ts", "webm", "rmvb", "strm"]
        videoExtensions = decodedExtensions == legacyDefaultExtensions ? defaults.videoExtensions : decodedExtensions
        qps = min(10.0, max(0.1, try c.decodeIfPresent(Double.self, forKey: .qps) ?? defaults.qps))
        qpm = min(600.0, max(1.0, try c.decodeIfPresent(Double.self, forKey: .qpm) ?? defaults.qpm))
        let storedPageSizePolicy = try c.decodeIfPresent(Int.self, forKey: .pageSizePolicyVersion) ?? 1
        if storedPageSizePolicy < 2 {
            // 旧版本默认 500/页；一次性迁移到 115 列表最大页大小 1000，减少翻页与等待。
            pageSize = 1000
        } else {
            pageSize = min(1000, max(20, try c.decodeIfPresent(Int.self, forKey: .pageSize) ?? defaults.pageSize))
        }
        pageSizePolicyVersion = 2
        maxScanDepth = min(16, max(1, try c.decodeIfPresent(Int.self, forKey: .maxScanDepth) ?? defaults.maxScanDepth))
        incrementalScanEnabled = try c.decodeIfPresent(Bool.self, forKey: .incrementalScanEnabled) ?? defaults.incrementalScanEnabled
        let storedPolicyVersion = try c.decodeIfPresent(Int.self, forKey: .scanPolicyVersion) ?? 1
        var storedInterval = min(72.0, max(24.0, try c.decodeIfPresent(Double.self, forKey: .fullScanIntervalHours) ?? defaults.fullScanIntervalHours))
        // 旧配置没有 scanPolicyVersion，且旧默认值是 24h：一次性迁移到新默认 72h；之后用户手动选择 24/48/72 均原样保存。
        if storedPolicyVersion < 2, abs(storedInterval - 24.0) < 0.001 { storedInterval = 72.0 }
        fullScanIntervalHours = storedInterval
        scanPolicyVersion = 2
        strmIncludeIncomplete = try c.decodeIfPresent(Bool.self, forKey: .strmIncludeIncomplete) ?? defaults.strmIncludeIncomplete
        strmRemoteDirectoryID = try c.decodeIfPresent(String.self, forKey: .strmRemoteDirectoryID) ?? defaults.strmRemoteDirectoryID
        strmRemoteAccountID = try c.decodeIfPresent(String.self, forKey: .strmRemoteAccountID) ?? defaults.strmRemoteAccountID
        let decodedPatterns = try c.decodeIfPresent([String].self, forKey: .codePatterns) ?? defaults.codePatterns
        codePatterns = PeachCodeRules.normaliseCodePatternList(decodedPatterns)
        let decodedMinimum = try c.decodeIfPresent(UInt64.self, forKey: .minimumFileBytes) ?? defaults.minimumFileBytes
        // 旧版默认 10KB 与 5.1 的 1MB 不一致；没有新版扫描配置键时迁移到 5.1 默认阈值。
        let hasNewScanKeys = c.contains(.qps) || c.contains(.pageSize)
        minimumFileBytes = hasNewScanKeys ? decodedMinimum : max(decodedMinimum, defaults.minimumFileBytes)
    }
}

public struct PeachArtifactFile: Codable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var kind: PeachArtifactKind

    public init(name: String, path: String, kind: PeachArtifactKind) {
        self.name = name
        self.path = path
        self.kind = kind
    }
}

public struct PeachArtifactBundle: Codable, Hashable, Sendable {
    public var code: String
    public var directoryPath: String
    public var files: [PeachArtifactFile]
    public var createdAt: Date

    public init(code: String, directoryPath: String, files: [PeachArtifactFile], createdAt: Date = Date()) {
        self.code = code
        self.directoryPath = directoryPath
        self.files = files
        self.createdAt = createdAt
    }

    public var missingKinds: [PeachArtifactKind] {
        let kinds = Set(files.map(\.kind))
        return PeachArtifactKind.allCases.filter { !kinds.contains($0) }
    }
}

// MARK: - 115 模型

public struct Peach115Account: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var nickname: String
    public var userID: String
    public var addedAt: Date
    public var lastVerifiedAt: Date?
    public var rateLimitedUntil: Date?
    /// 发起授权的客户端身份（web/android/ios/...），与 5.1 Cloud115Store clientApp 对齐。
    public var clientApp: String?

    public init(id: String = UUID().uuidString, nickname: String, userID: String = "", addedAt: Date = Date(), lastVerifiedAt: Date? = nil, rateLimitedUntil: Date? = nil, clientApp: String? = nil) {
        self.id = id
        self.nickname = nickname
        self.userID = userID
        self.addedAt = addedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.rateLimitedUntil = rateLimitedUntil
        self.clientApp = clientApp
    }

    public var clientDisplayName: String {
        Peach115ClientIdentity.name(for: clientApp ?? "")
    }
}

public struct Peach115Mount: Codable, Identifiable, Hashable, Sendable {
    public var id: String { "\(accountID)|\(directoryID)" }
    public var accountID: String
    public var directoryID: String
    public var name: String
    public var path: String
    public var addedAt: Date

    public init(accountID: String, directoryID: String, name: String, path: String = "", addedAt: Date = Date()) {
        self.accountID = accountID
        self.directoryID = directoryID
        self.name = name
        self.path = path
        self.addedAt = addedAt
    }
}

public struct Peach115Entry: Codable, Hashable, Sendable {
    public var id: String
    public var entryID: String
    public var name: String
    public var isDirectory: Bool
    public var pickCode: String
    public var parentID: String
    public var fileID: String
    public var sha1: String
    public var bytes: UInt64
    public var modifiedAt: Double
    public var accountID: String

    public init(id: String, entryID: String = "", name: String, isDirectory: Bool, pickCode: String = "", parentID: String = "", fileID: String = "", sha1: String = "", bytes: UInt64 = 0, modifiedAt: Double = 0, accountID: String = "") {
        self.id = id
        self.entryID = entryID.isEmpty ? id : entryID
        self.name = name
        self.isDirectory = isDirectory
        self.pickCode = pickCode
        self.parentID = parentID
        self.fileID = fileID
        self.sha1 = sha1
        self.bytes = bytes
        self.modifiedAt = modifiedAt
        self.accountID = accountID
    }
}

public struct Peach115BrowsePage: Codable, Sendable {
    public var entries: [Peach115Entry]
    public var totalCount: Int
    public var receivedCount: Int
    public var offset: Int
    public var limit: Int
    public var path: String
    public var reachedEnd: Bool

    public init(entries: [Peach115Entry] = [], totalCount: Int = 0, receivedCount: Int = 0, path: String = "", offset: Int = 0, limit: Int = 100, reachedEnd: Bool = false) {
        self.entries = entries
        self.totalCount = totalCount
        self.receivedCount = receivedCount
        self.offset = offset
        self.limit = limit
        self.path = path
        self.reachedEnd = reachedEnd
    }
}

public struct Peach115QRCode: Identifiable, Hashable, Sendable {
    public var id: String { uid + time + sign }
    public var uid: String
    public var time: String
    public var sign: String
    public var clientApp: String
    public var imageData: Data

    public init(uid: String, time: String, sign: String, clientApp: String = "web", imageData: Data) {
        self.uid = uid
        self.time = time
        self.sign = sign
        self.clientApp = clientApp
        self.imageData = imageData
    }
}

public enum Peach115QRStatus: Int, Sendable {
    case waiting = 0
    case scanned = 1
    case expired = -1
    case cancelled = -2
    case confirmed = 2
    case unknown = -99
}

public struct Peach115PlaybackSource: Codable, Hashable, Sendable {
    public var urlString: String
    public var width: Int
    public var height: Int
    public var qualityLabel: String
    public var headers: [String: String]

    public init(urlString: String, width: Int = 0, height: Int = 0, qualityLabel: String = "", headers: [String: String] = [:]) {
        self.urlString = urlString
        self.width = width
        self.height = height
        self.qualityLabel = qualityLabel
        self.headers = headers
    }
}

public struct Peach115UploadTicket: Codable, Sendable {
    public var host: String
    public var objectKey: String
    public var callback: String
    public var accessID: String
    public var policy: String
    public var signature: String
    public var seedFileName: String
    public var reusable: Bool
    public var keyPrefix: String
    public var createdAt: TimeInterval

    public init(host: String, objectKey: String, callback: String, accessID: String, policy: String, signature: String, fileName: String, createdAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.host = host
        self.objectKey = objectKey
        self.callback = callback
        self.accessID = accessID
        self.policy = policy
        self.signature = signature
        self.seedFileName = fileName
        self.reusable = false
        self.keyPrefix = ""
        self.createdAt = createdAt
    }

    public var isValidAt: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return !host.isEmpty && !objectKey.isEmpty && !accessID.isEmpty && !policy.isEmpty && !signature.isEmpty && now >= createdAt && now - createdAt < 15 * 60
    }
}

public enum PeachUploadState: String, Codable, Sendable {
    case pending
    case staging
    case ready
    case uploading
    case completed
    case failed
    case blocked

    public var title: String {
        switch self {
        case .pending: return "待整理"
        case .staging: return "准备整理"
        case .ready: return "待上传"
        case .uploading: return "上传中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .blocked: return "需处理"
        }
    }
}

public struct PeachUploadTask: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var recordID: String
    public var accountID: String
    public var code: String
    public var sourceFolderID: String
    public var targetFolderID: String
    public var videoRemoteID: String
    public var videoName: String
    public var files: [String]
    public var state: PeachUploadState
    public var attempts: Int
    public var message: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        recordID: String,
        accountID: String,
        code: String,
        sourceFolderID: String,
        targetFolderID: String = "",
        videoRemoteID: String = "",
        videoName: String = "",
        files: [String] = [],
        state: PeachUploadState = .pending,
        attempts: Int = 0,
        message: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.recordID = recordID
        self.accountID = accountID
        self.code = code
        self.sourceFolderID = sourceFolderID
        self.targetFolderID = targetFolderID
        self.videoRemoteID = videoRemoteID
        self.videoName = videoName
        self.files = files
        self.state = state
        self.attempts = attempts
        self.message = message
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 识别 / 女优 / 诊断

public struct PeachRecognitionRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var recordID: String
    public var code: String
    public var title: String
    public var confidence: Double
    public var framePath: String
    public var ocrText: String
    public var createdAt: Date

    public init(id: String = UUID().uuidString, recordID: String, code: String, title: String = "", confidence: Double, framePath: String = "", ocrText: String = "", createdAt: Date = Date()) {
        self.id = id
        self.recordID = recordID
        self.code = code
        self.title = title
        self.confidence = confidence
        self.framePath = framePath
        self.ocrText = ocrText
        self.createdAt = createdAt
    }
}

public struct PeachActressProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: String { slug.isEmpty ? name : slug }
    public var slug: String
    public var name: String
    public var aliases: [String]
    public var avatarURL: String
    public var birthday: String
    public var height: String
    public var measurements: String
    public var country: String
    public var debut: String
    public var bio: String
    public var source: String
    public var saved: Bool
    public var customAvatarPath: String
    public var updatedAt: Date

    public init(
        slug: String = "",
        name: String,
        aliases: [String] = [],
        avatarURL: String = "",
        birthday: String = "",
        height: String = "",
        measurements: String = "",
        country: String = "日本",
        debut: String = "",
        bio: String = "",
        source: String = "renwuhb",
        saved: Bool = false,
        customAvatarPath: String = "",
        updatedAt: Date = Date()
    ) {
        self.slug = slug
        self.name = name
        self.aliases = aliases
        self.avatarURL = avatarURL
        self.birthday = birthday
        self.height = height
        self.measurements = measurements
        self.country = country
        self.debut = debut
        self.bio = bio
        self.source = source
        self.saved = saved
        self.customAvatarPath = customAvatarPath
        self.updatedAt = updatedAt
    }

    public var searchableText: String {
        ([name, slug] + aliases).joined(separator: " ").lowercased()
    }
}

public enum PeachLogLevel: String, Codable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
}

public struct PeachLogEntry: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var date: Date
    public var level: PeachLogLevel
    public var message: String

    public var formatted: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return "\(formatter.string(from: date)) [\(level.rawValue)] \(message)"
    }
}

public struct PeachMemorySnapshot: Equatable, Sendable {
    public var availableMB: Int
    public var totalMB: Int
    public var processMB: Int
    public var isPressure: Bool
    public var scrapeConcurrency: Int
    public var uploadConcurrency: Int
    public var stillMaxEdge: Int
    public var reason: String

    public init(availableMB: Int = 0, totalMB: Int = 0, processMB: Int = 0, isPressure: Bool = false, scrapeConcurrency: Int = 12, uploadConcurrency: Int = 4, stillMaxEdge: Int = 1600, reason: String = "初始化") {
        self.availableMB = availableMB
        self.totalMB = totalMB
        self.processMB = processMB
        self.isPressure = isPressure
        self.scrapeConcurrency = scrapeConcurrency
        self.uploadConcurrency = uploadConcurrency
        self.stillMaxEdge = stillMaxEdge
        self.reason = reason
    }
}

public enum PeachWatchdogState: String, Codable, Sendable {
    case running
    case healthy
    case timedOut
    case finished
    case cancelled

    public var title: String {
        switch self {
        case .running: return "运行中"
        case .healthy: return "正常"
        case .timedOut: return "超时"
        case .finished: return "已完成"
        case .cancelled: return "已取消"
        }
    }
}

public struct PeachWatchdogJob: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: String
    public var timeout: TimeInterval
    public var startedAt: Date
    public var lastHeartbeat: Date
    public var state: PeachWatchdogState
    public var note: String
    public var recoveryCount: Int
}

public struct PeachPipelineProgress: Equatable, Sendable {
    public var state: String = "idle"
    public var operation: String = ""
    public var completed: Int = 0
    public var total: Int = 0
    public var failed: Int = 0
    public var existing: Int = 0
    public var message: String = "空闲"
    public var elapsed: TimeInterval = 0
    public var running: Bool = false
    public var scanFound: Int = 0
    /// 本轮扫描总目录数（随扫描发现实时增长），任务卡显示“已扫描 X/总数”。
    public var scanTotal: Int = 0
    public var scanDirectories: Int = 0
    public var scanQueuedDirectories: Int = 0
    public var scanDiscoveredDirectories: Int = 0
    public var scanPages: Int = 0
    public var scanCurrent: String = ""
    /// 常规扫描同次识别出的垃圾候选数；completed 区分“未识别”和“已识别但为 0”。
    public var scanJunkCandidates: Int = 0
    public var scanJunkCompleted: Bool = false
    /// 扫描候选中已具备 115 产物、满足刮削配置要求、可直接计入入库的条数。
    public var scanArtifactsReady: Int = 0
    /// 扫描结果暂存（未入库）条数；入库完成后清零。
    public var scanInboxCount: Int = 0
    /// 本轮入库写入媒体库的总条数、其中产物齐全已可直接入库的条数、待刮削条数。
    public var importedCount: Int = 0
    public var importedReadyCount: Int = 0
    public var importedPendingCount: Int = 0

    /// 待处理条数（总数 - 已完成 - 失败），供任务卡与进度条复用，避免各页面各算一套。
    public var pending: Int { max(0, total - completed - failed) }

    public init() {}
}