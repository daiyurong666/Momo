import Foundation

// MARK: - 错误

public enum PikPakError: LocalizedError, Sendable {
    case notLoggedIn
    case invalidInput(String)
    case network(String)
    case server(code: Int, message: String)
    case http(Int, String)
    case invalidResponse(String)
    case noPlayableFile(String)
    case offlineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return "尚未登录 PikPak 网盘，请先到「文件源 → 登录 PikPak 网盘」完成登录"
        case .invalidInput(let message):
            return message
        case .network(let message):
            return "PikPak 网络请求失败：\(message)"
        case .server(let code, let message):
            if code == 9 { return "PikPak 要求人机校验，请稍后重试或重新登录（captcha）" }
            if code == 16 || code == 8 || code == 7 { return "PikPak 账号或密码错误，请检查后重试（\(message)）" }
            return "PikPak 返回错误：\(message)（code \(code)）"
        case .http(let status, let host):
            if status == 401 || status == 403 { return "PikPak 登录状态已失效，请重新登录（HTTP \(status)）" }
            return "PikPak 请求 \(host) 返回 HTTP \(status)"
        case .invalidResponse(let message):
            return "PikPak 响应解析失败：\(message)"
        case .noPlayableFile(let message):
            return message
        case .offlineFailed(let message):
            return "PikPak 离线任务失败：\(message)"
        }
    }
}

// MARK: - 会话与账号

public struct PikPakSession: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var sub: String
    public var scope: String
    public var expiresAt: TimeInterval
    public var deviceId: String
    public var username: String

    public init(
        accessToken: String,
        refreshToken: String,
        sub: String = "",
        scope: String = "user pan offline",
        expiresAt: TimeInterval = 0,
        deviceId: String,
        username: String = ""
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.sub = sub
        self.scope = scope
        self.expiresAt = expiresAt
        self.deviceId = deviceId
        self.username = username
    }

    public var isUsable: Bool {
        !accessToken.isEmpty && Date().timeIntervalSince1970 < expiresAt
    }

    public var needsRefresh: Bool {
        !refreshToken.isEmpty && Date().timeIntervalSince1970 >= expiresAt - 300
    }
}

public struct PikPakAccount: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var username: String
    public var nickname: String
    public var sub: String
    public var lastVerifiedAt: Date

    public init(id: String, username: String, nickname: String = "", sub: String = "", lastVerifiedAt: Date = Date()) {
        self.id = id
        self.username = username
        self.nickname = nickname
        self.sub = sub
        self.lastVerifiedAt = lastVerifiedAt
    }

    public var displayName: String {
        if !nickname.isEmpty { return nickname }
        if !username.isEmpty { return username }
        if !sub.isEmpty { return "PikPak \(sub.prefix(8))" }
        return "PikPak 账号"
    }

    public var maskedAccount: String {
        let raw = username.isEmpty ? sub : username
        if raw.count <= 4 { return raw }
        if let at = raw.firstIndex(of: "@") {
            let name = String(raw[..<at])
            let domain = String(raw[at...])
            if name.count <= 2 { return "\(name.prefix(1))***\(domain)" }
            return "\(name.prefix(2))***\(domain)"
        }
        return "\(raw.prefix(3))***\(raw.suffix(2))"
    }
}

// MARK: - 设备授权（RFC 8628）

public struct PikPakDeviceAuthorization: Codable, Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let expiresInSeconds: TimeInterval
    public let intervalSeconds: TimeInterval
    public let verificationURLString: String
    public let issuedAt: TimeInterval
    public let scope: String
    public let deviceId: String

    public var verificationURL: URL? { URL(string: verificationURLString) }
    public var expiresAt: TimeInterval { issuedAt + expiresInSeconds }
}

public enum PikPakDevicePollResult: Sendable {
    case pending
    case slowDown(intervalSeconds: TimeInterval)
    case authorized(PikPakSession)
}

// MARK: - 下载链接 / 媒体变体

public struct PikPakDownloadLink: Codable, Equatable, Sendable {
    public var url: String
    public var token: String
    public var expire: String

    public init(url: String = "", token: String = "", expire: String = "") {
        self.url = url
        self.token = token
        self.expire = expire
    }

    enum CodingKeys: String, CodingKey { case url, token, expire }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = PikPakDecode.string(c, .url)
        token = PikPakDecode.string(c, .token)
        expire = PikPakDecode.string(c, .expire)
    }
}

public struct PikPakVideoInfo: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var duration: Double
    public var bitRate: Double

    public init(width: Int = 0, height: Int = 0, duration: Double = 0, bitRate: Double = 0) {
        self.width = width
        self.height = height
        self.duration = duration
        self.bitRate = bitRate
    }

    enum CodingKeys: String, CodingKey {
        case width, height, duration
        case bitRate = "bit_rate"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = PikPakDecode.int(c, .width)
        height = PikPakDecode.int(c, .height)
        duration = PikPakDecode.double(c, .duration)
        bitRate = PikPakDecode.double(c, .bitRate)
    }
}

public struct PikPakMediaVariant: Codable, Equatable, Sendable {
    public var mediaId: String
    public var mediaName: String
    public var resolutionName: String
    public var video: PikPakVideoInfo?
    public var link: PikPakDownloadLink
    public var isOrigin: Bool
    public var isDefault: Bool
    public var isVisible: Bool
    public var category: String

    public init(
        mediaId: String = "",
        mediaName: String = "",
        resolutionName: String = "",
        video: PikPakVideoInfo? = nil,
        link: PikPakDownloadLink = PikPakDownloadLink(),
        isOrigin: Bool = false,
        isDefault: Bool = false,
        isVisible: Bool = true,
        category: String = ""
    ) {
        self.mediaId = mediaId
        self.mediaName = mediaName
        self.resolutionName = resolutionName
        self.video = video
        self.link = link
        self.isOrigin = isOrigin
        self.isDefault = isDefault
        self.isVisible = isVisible
        self.category = category
    }

    enum CodingKeys: String, CodingKey {
        case mediaId = "media_id"
        case mediaName = "media_name"
        case resolutionName = "resolution_name"
        case video, link, category
        case isOrigin = "is_origin"
        case isDefault = "is_default"
        case isVisible = "is_visible"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mediaId = PikPakDecode.string(c, .mediaId)
        mediaName = PikPakDecode.string(c, .mediaName)
        resolutionName = PikPakDecode.string(c, .resolutionName)
        video = try? c.decodeIfPresent(PikPakVideoInfo.self, forKey: .video)
        link = (try? c.decodeIfPresent(PikPakDownloadLink.self, forKey: .link)) ?? PikPakDownloadLink()
        isOrigin = PikPakDecode.bool(c, .isOrigin)
        isDefault = PikPakDecode.bool(c, .isDefault)
        isVisible = PikPakDecode.bool(c, .isVisible, default: true)
        category = PikPakDecode.string(c, .category)
    }

    public var isPlayableTranscode: Bool {
        !isOrigin && video != nil && !link.url.isEmpty
    }

    public var qualityLabel: String {
        if !resolutionName.isEmpty { return resolutionName }
        if !mediaName.isEmpty { return mediaName }
        if let h = video?.height, h > 0 { return "\(h)P" }
        return isOrigin ? "原画" : "未知"
    }
}

// MARK: - 文件

public struct PikPakFileStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var parentId: String
    public var name: String
    public var kind: String
    public var size: String
    public var fileExtension: String
    public var mimeType: String
    public var hash: String
    public var phase: String
    public var thumbnailLink: String
    public var trashed: Bool
    public var starred: Bool
    public var params: [String: String]
    public var links: [String: PikPakDownloadLink]
    public var medias: [PikPakMediaVariant]

    public init(
        id: String,
        parentId: String = "",
        name: String,
        kind: String = "drive#file",
        size: String = "0",
        fileExtension: String = "",
        mimeType: String = "",
        hash: String = "",
        phase: String = "",
        thumbnailLink: String = "",
        trashed: Bool = false,
        starred: Bool = false,
        params: [String: String] = [:],
        links: [String: PikPakDownloadLink] = [:],
        medias: [PikPakMediaVariant] = []
    ) {
        self.id = id
        self.parentId = parentId
        self.name = name
        self.kind = kind
        self.size = size
        self.fileExtension = fileExtension
        self.mimeType = mimeType
        self.hash = hash
        self.phase = phase
        self.thumbnailLink = thumbnailLink
        self.trashed = trashed
        self.starred = starred
        self.params = params
        self.links = links
        self.medias = medias
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, size, hash, phase, trashed, starred, params, links, medias
        case parentId = "parent_id"
        case fileExtension = "file_extension"
        case mimeType = "mime_type"
        case thumbnailLink = "thumbnail_link"
        case createdTime = "created_time"
        case modifiedTime = "modified_time"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = PikPakDecode.string(c, .id)
        parentId = PikPakDecode.string(c, .parentId)
        name = PikPakDecode.string(c, .name)
        kind = PikPakDecode.string(c, .kind)
        size = PikPakDecode.string(c, .size, default: "0")
        fileExtension = PikPakDecode.string(c, .fileExtension)
        mimeType = PikPakDecode.string(c, .mimeType)
        hash = PikPakDecode.string(c, .hash)
        phase = PikPakDecode.string(c, .phase)
        thumbnailLink = PikPakDecode.string(c, .thumbnailLink)
        trashed = PikPakDecode.bool(c, .trashed)
        starred = PikPakDecode.bool(c, .starred)
        params = PikPakDecode.stringMap(c, .params)
        links = (try? c.decodeIfPresent([String: PikPakDownloadLink].self, forKey: .links)) ?? [:]
        medias = (try? c.decodeIfPresent([PikPakMediaVariant].self, forKey: .medias)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(parentId, forKey: .parentId)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encode(size, forKey: .size)
        try c.encode(fileExtension, forKey: .fileExtension)
        try c.encode(mimeType, forKey: .mimeType)
        try c.encode(hash, forKey: .hash)
        try c.encode(phase, forKey: .phase)
        try c.encode(thumbnailLink, forKey: .thumbnailLink)
        try c.encode(trashed, forKey: .trashed)
        try c.encode(starred, forKey: .starred)
        try c.encode(params, forKey: .params)
        try c.encode(links, forKey: .links)
        try c.encode(medias, forKey: .medias)
    }

    public var isFolder: Bool { kind == "drive#folder" }
    public var isFile: Bool { kind == "drive#file" }
    public var sizeBytes: Int64 { Int64(size) ?? 0 }

    public var isVideo: Bool {
        if isFolder { return false }
        let ext = fileExtension.lowercased()
        let videoExts: Set<String> = ["mp4", "mkv", "mov", "m4v", "avi", "wmv", "flv", "ts", "webm", "rmvb", "mpg", "mpeg", "iso", "m2ts", "3gp"]
        if videoExts.contains(ext) { return true }
        if mimeType.lowercased().hasPrefix("video/") { return true }
        return !medias.isEmpty
    }

    public var displaySize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

public struct PikPakFileDetail: Codable, Equatable, Sendable {
    public var id: String
    public var parentId: String
    public var name: String
    public var kind: String
    public var size: String
    public var fileExtension: String
    public var mimeType: String
    public var hash: String
    public var phase: String
    public var thumbnailLink: String
    public var webContentLink: String
    public var trashed: Bool
    public var params: [String: String]
    public var links: [String: PikPakDownloadLink]
    public var medias: [PikPakMediaVariant]

    enum CodingKeys: String, CodingKey {
        case id, name, kind, size, hash, phase, trashed, params, links, medias
        case parentId = "parent_id"
        case fileExtension = "file_extension"
        case mimeType = "mime_type"
        case thumbnailLink = "thumbnail_link"
        case webContentLink = "web_content_link"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = PikPakDecode.string(c, .id)
        parentId = PikPakDecode.string(c, .parentId)
        name = PikPakDecode.string(c, .name)
        kind = PikPakDecode.string(c, .kind)
        size = PikPakDecode.string(c, .size, default: "0")
        fileExtension = PikPakDecode.string(c, .fileExtension)
        mimeType = PikPakDecode.string(c, .mimeType)
        hash = PikPakDecode.string(c, .hash)
        phase = PikPakDecode.string(c, .phase)
        thumbnailLink = PikPakDecode.string(c, .thumbnailLink)
        webContentLink = PikPakDecode.string(c, .webContentLink)
        trashed = PikPakDecode.bool(c, .trashed)
        params = PikPakDecode.stringMap(c, .params)
        links = (try? c.decodeIfPresent([String: PikPakDownloadLink].self, forKey: .links)) ?? [:]
        medias = (try? c.decodeIfPresent([PikPakMediaVariant].self, forKey: .medias)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(parentId, forKey: .parentId)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encode(size, forKey: .size)
        try c.encode(fileExtension, forKey: .fileExtension)
        try c.encode(mimeType, forKey: .mimeType)
        try c.encode(hash, forKey: .hash)
        try c.encode(phase, forKey: .phase)
        try c.encode(thumbnailLink, forKey: .thumbnailLink)
        try c.encode(webContentLink, forKey: .webContentLink)
        try c.encode(trashed, forKey: .trashed)
        try c.encode(params, forKey: .params)
        try c.encode(links, forKey: .links)
        try c.encode(medias, forKey: .medias)
    }

    public var isFolder: Bool { kind == "drive#folder" }
    public var sizeBytes: Int64 { Int64(size) ?? 0 }

    public var isVideo: Bool {
        if isFolder { return false }
        let ext = fileExtension.lowercased()
        let videoExts: Set<String> = ["mp4", "mkv", "mov", "m4v", "avi", "wmv", "flv", "ts", "webm", "rmvb", "mpg", "mpeg", "iso", "m2ts", "3gp"]
        if videoExts.contains(ext) { return true }
        if mimeType.lowercased().hasPrefix("video/") { return true }
        return !medias.isEmpty
    }

    public var octetStream: PikPakDownloadLink {
        links["application/octet-stream"] ?? PikPakDownloadLink()
    }

    /// 优先原始媒体链接，其次 octet-stream，再取任一非空签名链接。
    public var originalLink: PikPakDownloadLink {
        if let origin = medias.first(where: { $0.isOrigin && !$0.link.url.isEmpty && $0.video != nil })?.link,
           !origin.url.isEmpty {
            return origin
        }
        let octet = octetStream
        if !octet.url.isEmpty { return octet }
        if let any = links.values.first(where: { !$0.url.isEmpty }) { return any }
        if !webContentLink.isEmpty { return PikPakDownloadLink(url: webContentLink) }
        return PikPakDownloadLink()
    }

    public var downloadURL: String { originalLink.url }

    public var asFileStat: PikPakFileStat {
        PikPakFileStat(
            id: id,
            parentId: parentId,
            name: name,
            kind: kind,
            size: size,
            fileExtension: fileExtension,
            mimeType: mimeType,
            hash: hash,
            phase: phase,
            thumbnailLink: thumbnailLink,
            trashed: trashed,
            params: params,
            links: links,
            medias: medias
        )
    }
}

public struct PikPakFilePage: Codable, Equatable, Sendable {
    public var files: [PikPakFileStat]
    public var nextPageToken: String

    public init(files: [PikPakFileStat] = [], nextPageToken: String = "") {
        self.files = files
        self.nextPageToken = nextPageToken
    }

    enum CodingKeys: String, CodingKey {
        case files
        case nextPageToken = "next_page_token"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = (try? c.decodeIfPresent([PikPakFileStat].self, forKey: .files)) ?? []
        nextPageToken = PikPakDecode.string(c, .nextPageToken)
    }
}

/// 磁力解析后的叶子文件。
public struct PikPakMagnetFile: Codable, Equatable, Sendable, Identifiable {
    public var path: String
    public var size: Int64
    public var gcid: String?
    public var mimeType: String?

    public var id: String { path + "|" + String(size) }
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    public var isVideo: Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        let exts: Set<String> = ["mp4", "mkv", "mov", "m4v", "avi", "wmv", "flv", "ts", "webm", "rmvb", "mpg", "mpeg", "m2ts", "3gp", "iso"]
        if exts.contains(ext) { return true }
        if let mime = mimeType?.lowercased(), mime.hasPrefix("video/") { return true }
        return false
    }
    public var instantReady: Bool { gcid != nil }
    public var displaySize: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

public struct PikPakMagnetResource: Codable, Equatable, Sendable {
    public var name: String
    public var files: [PikPakMagnetFile]
    public var truncated: Bool

    public init(name: String, files: [PikPakMagnetFile], truncated: Bool = false) {
        self.name = name
        self.files = files
        self.truncated = truncated
    }

    public var videoFiles: [PikPakMagnetFile] { files.filter(\.isVideo) }
    public var instantReadyVideos: [PikPakMagnetFile] { videoFiles.filter(\.instantReady ) }

    /// 选择主视频：优先体积最大的视频文件；同体积时优先含正片/高清等关键词，其次路径更短。
    public var primaryVideo: PikPakMagnetFile? {
        let candidates = videoFiles
        return candidates.sorted { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            let l = lhs.name.lowercased(), r = rhs.name.lowercased()
            let lFull = l.contains("full") || l.contains("无码") || l.contains("uncensored")
            let rFull = r.contains("full") || r.contains("无码") || r.contains("uncensored")
            if lFull != rFull { return lFull }
            return lhs.path.count < rhs.path.count
        }.first
    }

    public var primaryInstantVideo: PikPakMagnetFile? {
        let ready = instantReadyVideos
        if ready.isEmpty { return nil }
        return PikPakMagnetResource(name: name, files: ready).primaryVideo
    }
}

public struct PikPakDriveTask: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var phase: String
    public var message: String
    public var fileId: String
    public var fileName: String
    public var fileSize: String

    enum CodingKeys: String, CodingKey {
        case id, name, phase, message
        case fileId = "file_id"
        case fileName = "file_name"
        case fileSize = "file_size"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = PikPakDecode.string(c, .id)
        name = PikPakDecode.string(c, .name)
        phase = PikPakDecode.string(c, .phase)
        message = PikPakDecode.string(c, .message)
        fileId = PikPakDecode.string(c, .fileId)
        fileName = PikPakDecode.string(c, .fileName)
        fileSize = PikPakDecode.string(c, .fileSize, default: "0")
    }

    public var isComplete: Bool { phase == "PHASE_TYPE_COMPLETE" }
    public var isFailed: Bool { phase == "PHASE_TYPE_ERROR" }
}

public struct PikPakCreateUrlResult: Sendable {
    public var task: PikPakDriveTask?
    public var file: PikPakFileStat?
}

// MARK: - 播放结果

public struct PikPakResolvedVariant: Identifiable, Hashable, Sendable {
    public let id: String
    public let fileId: String
    public let label: String
    public let quality: String
    public let url: String
    public let width: Int
    public let height: Int
    public let isOrigin: Bool
    public let sizeBytes: Int64

    public init(fileId: String, label: String, quality: String, url: String, width: Int, height: Int, isOrigin: Bool, sizeBytes: Int64) {
        self.id = fileId + "|" + label + "|" + (isOrigin ? "origin" : "transcode")
        self.fileId = fileId
        self.label = label
        self.quality = quality
        self.url = url
        self.width = width
        self.height = height
        self.isOrigin = isOrigin
        self.sizeBytes = sizeBytes
    }
}

public struct PikPakPlaybackResult: Sendable {
    public let file: PikPakFileStat
    public let variants: [PikPakResolvedVariant]
    public let selected: PikPakResolvedVariant
    public let usedOfflineFallback: Bool
    public let magnet: String

    public init(file: PikPakFileStat, variants: [PikPakResolvedVariant], selected: PikPakResolvedVariant, usedOfflineFallback: Bool, magnet: String) {
        self.file = file
        self.variants = variants
        self.selected = selected
        self.usedOfflineFallback = usedOfflineFallback
        self.magnet = magnet
    }
}

// MARK: - 解码辅助

enum PikPakDecode {
    static func string<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: String = "") -> String {
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return String(v) }
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return String(v) }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v ? "true" : "false" }
        return def
    }

    static func int<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int {
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return Int(v) ?? 0 }
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        return 0
    }

    static func double<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return Double(v) ?? 0 }
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(v) }
        return 0
    }

    static func bool<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: Bool = false) -> Bool {
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return v == "true" || v == "1" }
        return def
    }

    static func stringMap<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> [String: String] {
        guard let raw = try? c.decodeIfPresent([String: PikPakAnyValue].self, forKey: key) else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in raw { out[k] = v.stringValue }
        return out
    }
}

private struct PikPakAnyValue: Decodable {
    let stringValue: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(String.self) { stringValue = v }
        else if let v = try? c.decode(Int64.self) { stringValue = String(v) }
        else if let v = try? c.decode(Double.self) { stringValue = String(v) }
        else if let v = try? c.decode(Bool.self) { stringValue = v ? "true" : "false" }
        else { stringValue = "" }
    }
}