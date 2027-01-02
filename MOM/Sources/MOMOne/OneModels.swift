import Foundation

// MARK: - 信封

struct OneEnvelope<Value: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: Value?
}

struct OneEmpty: Decodable {}

// MARK: - 远端配置

struct OneRemoteConfig: Decodable {
    var schema: Int?
    var notice: String?
    var update: OneUpdateInfo?
    var hosts: [String]?
    var prefixes: [String]?
    var appVersion: String?
    var userAgent: String?
    var paths: [String: String]?
    var crypto: OneCryptoKeys?
    var media: OneMediaPrefs?
    var imageHosts: [String]?
    var officialEntry: String?
    var officialBundles: [String]?
}

struct OneUpdateInfo: Decodable {
    var version: String?
    var build: Int?
    var url: String?
    var notes: String?
    var ipa: String?
}

struct OneCryptoKeys: Decodable {
    var cbcKey: String?
    var cbcIV: String?
    var ecbKey: String?
    var hlsKey: String?
    var signKey: String?
}

struct OneMediaPrefs: Decodable {
    var filePlay: Bool?
    var fileDownload: Bool?
    var hls: Bool?
    var hlsEnabled: Bool?
    var hlsPreferH264: Bool?
    var hlsMinIndexMB: Double?
    var hlsMinIndexBytes: Int?
    var preferHLS: Bool?

    /// 上游同时出现过 preferHLS 与 prefer_hls 两种写法。
    var effectivePreferHLS: Bool {
        preferHLS ?? false
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filePlay = try? c.decodeIfPresent(Bool.self, forKey: .filePlay)
        fileDownload = try? c.decodeIfPresent(Bool.self, forKey: .fileDownload)
        hls = try? c.decodeIfPresent(Bool.self, forKey: .hls)
        hlsEnabled = try? c.decodeIfPresent(Bool.self, forKey: .hlsEnabled)
        hlsPreferH264 = try? c.decodeIfPresent(Bool.self, forKey: .hlsPreferH264)
        hlsMinIndexMB = try? c.decodeIfPresent(Double.self, forKey: .hlsMinIndexMB)
        hlsMinIndexBytes = try? c.decodeIfPresent(Int.self, forKey: .hlsMinIndexBytes)
        preferHLS = (try? c.decodeIfPresent(Bool.self, forKey: .preferHLS))
            ?? (try? c.decodeIfPresent(Bool.self, forKey: .preferHLSSnake))
    }

    private enum CodingKeys: String, CodingKey {
        case filePlay
        case fileDownload
        case hls
        case hlsEnabled
        case hlsPreferH264
        case hlsMinIndexMB
        case hlsMinIndexBytes
        case preferHLS
        case preferHLSSnake = "prefer_hls"
    }
}

// MARK: - 生效配置

struct OneEffectiveConfig {
    var schema: Int?
    var appVersion: String
    var hosts: [URL]
    var prefixes: [String]
    var imageHosts: [URL]
    var videoHosts: [URL]
    var hlsHosts: [URL]
    var userAgent: String
    var notice: String?
    var update: OneUpdateInfo?
    var paths: [String: String]
    var crypto: OneCryptoKeys?
    var media: OneMediaPrefs?
    var officialEntry: String?
    var officialBundles: [String]

    /// 首条为实网验证过的域名，其余按 bootstrap 返回顺序兜底。
    static let builtinHostStrings = [
        "https://api.em1oifd0.com",
        "https://api.61c76a0.com",
        "https://api.3459381.com",
        "https://0325api.santiyu.com",
        "https://api.j7y675.com",
        "https://917api.fexsqz.com",
        "https://917api.b675211.com",
        "https://hu62zc10a3p0i.7z8gt8pp.com",
        "https://62vawc10a3p0i.uq5qvx4w.com",
        "https://917api.deyhhc3.com",
        "https://917api.ecmxb7e.com",
        "https://917api.5ebd5d.com",
        "https://917api.4c86d03.com",
        "https://917api.26bb4xt.com",
        "https://api.632d809.com",
    ]

    static let builtinImageHostStrings = [
        // 上游 2.1.2 实际使用的图片域名，HTTP 直出，避开 iOS 不信任的 Volcengine 自签 CA。
        "http://imgpw807.s7n7ue8.com",
        "http://imgpw807.2u7qzt7.com",
        "https://8bgg5z92803jp.gdliren123.com",
        "https://9gveb3ty1130jp.kzjyh.com",
        "https://hjrx692m1130jp.kzjyh.com",
        "https://enimg0203.u3wwetf.com",
        "https://enimg807.m6qzbb4.com",
    ]

    static let builtinVideoHostStrings = [
        // MP4 域名支持 HTTP + Range；HTTP 优先可以绕开同一张自签 CA。
        "http://46e9nz.mfpt8g.com",
        "http://f86xxm.upmf83.com",
        "http://bcem5f.scycjz.com",
        "http://b9xew3.fwn9vj.com",
        "http://9wf1ah11v16d.k6fpusvn.com",
        "http://5vkrue11v16d.4fc8gwzv.com",
        "https://46e9nz.mfpt8g.com",
        "https://f86xxm.upmf83.com",
        "https://bcem5f.scycjz.com",
        "https://b9xew3.fwn9vj.com",
        "https://9wf1ah11v16d.k6fpusvn.com",
        "https://5vkrue11v16d.4fc8gwzv.com",
    ]

    static let builtinHLSHostStrings = [
        "https://ydp25q92808jv.gdliren123.com",
        "https://qrq66ut51130jv.kzjyh.com",
        "https://kaef3k9k1130jv.kzjyh.com",
        "https://vd.qmq85ps.com",
        "https://vd.47d1fc4.com",
    ]

    static let builtinUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static let `default` = OneEffectiveConfig(
        schema: nil,
        appVersion: "1.6.0",
        hosts: builtinHostStrings.compactMap(URL.init(string:)),
        prefixes: ["v2.5"],
        imageHosts: builtinImageHostStrings.compactMap(URL.init(string:)),
        videoHosts: builtinVideoHostStrings.compactMap(URL.init(string:)),
        hlsHosts: builtinHLSHostStrings.compactMap(URL.init(string:)),
        userAgent: builtinUserAgent,
        notice: nil,
        update: nil,
        paths: [:],
        crypto: nil,
        media: nil,
        officialEntry: nil,
        officialBundles: []
    )

    private static func uniqueURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    static func merge(_ remote: OneRemoteConfig?) -> OneEffectiveConfig {
        var result = OneEffectiveConfig.default
        guard let remote else { return result }

        let hosts = (remote.hosts ?? []).compactMap(URL.init(string:))
        if !hosts.isEmpty { result.hosts = Self.uniqueURLs(hosts + result.hosts) }

        let prefixes = (remote.prefixes ?? []).filter { !$0.isEmpty }
        if !prefixes.isEmpty { result.prefixes = prefixes }

        let imageHosts = (remote.imageHosts ?? []).compactMap(URL.init(string:))
        if !imageHosts.isEmpty { result.imageHosts = Self.uniqueURLs(result.imageHosts + imageHosts) }

        if let userAgent = remote.userAgent, !userAgent.isEmpty {
            result.userAgent = userAgent
        }
        if let notice = remote.notice, !notice.isEmpty {
            result.notice = notice
        }
        if let paths = remote.paths, !paths.isEmpty {
            result.paths.merge(paths) { _, new in new }
        }
        if let appVersion = remote.appVersion, !appVersion.isEmpty {
            result.appVersion = appVersion
        }
        if let schema = remote.schema {
            result.schema = schema
        }
        if let crypto = remote.crypto {
            result.crypto = crypto
        }
        if let entry = remote.officialEntry, !entry.isEmpty {
            result.officialEntry = entry
        }
        if let bundles = remote.officialBundles, !bundles.isEmpty {
            result.officialBundles = bundles
        }
        result.update = remote.update
        result.media = remote.media
        return result
    }

    func path(for key: String, fallback: String) -> String {
        let value = paths[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? fallback : value
    }
}

// MARK: - 内容

struct OneArticle: Codable, Identifiable, Hashable {
    let id: Int
    var modelId: Int?
    var title: String?
    var author: String?
    var description: String?
    var publishedAt: String?
    var likeNumber: Int?
    var collectionNumber: Int?
    var replyCounts: Int?
    var views: Int?
    var tags: [OneTagValue]?
    var tagList: [OneTagValue]?
    var thumb: String?
    var thumbnail: String?
    var cover: String?
    var coverPathValue: String?
    var video: String?
    var videoDownload: String?
    var videoFile: String?
    var previewVideo: String?
    var videoHls: String?
    var videoHlsH265: String?
    var videoCover: String?
    var videoLength: String?
    var seriesCategory: Int?
    var seriesId: Int?
    var vol: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case modelId = "model_id"
        case title
        case author
        case description
        case publishedAt = "published_at"
        case likeNumber = "like_number"
        case collectionNumber = "collection_number"
        case replyCounts = "reply_counts"
        case views
        case tags
        case tagList = "tag_list"
        case thumb
        case thumbnail
        case cover
        case coverPathValue = "cover_path"
        case video
        case videoDownload = "video_download"
        case videoFile = "video_file"
        case previewVideo = "preview_video"
        case videoHls = "video_hls"
        case videoHlsH265 = "video_hls_h265"
        case videoCover = "video_cover"
        case videoLength = "video_length"
        case seriesCategory = "series_category"
        case seriesId = "series_id"
        case vol
    }

    var displayTitle: String {
        let value = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "无标题" : value
    }

    var displayAuthor: String {
        let value = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("by ") { return String(value.dropFirst(3)) }
        return value
    }

    var coverPath: String? {
        coverCandidates.first
    }

    /// 同一张封面在不同接口里可能只给 thumb / thumbnail 其中一个；
    /// 列表卡片按顺序把所有候选交给图片加载器，某个 404 时还能换下一个。
    var coverCandidates: [String] {
        var result: [String] = []
        for candidate in [thumb, thumbnail, videoCover, cover, coverPathValue] {
            let value = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, !result.contains(value) {
                result.append(value)
            }
        }
        return result
    }

    /// 点播（model 6）上游把 `video` 固定下发成同一段占位视频
    /// `/one/20240326/onefxxku0326.mp4`，真正逐条可播的是 `video_file` /
    /// `preview_video`。旧顺序把 `video` 排在 `video_file` 前面，所有点播
    /// 都先命中同一个占位地址，表现为“点播里全是预告片/同一条片子”。
    /// 影视（model 3）的 `video` 是逐条有效地址，保持原顺序并同样排除占位文件。
    static let placeholderVideoFile = "onefxxku0326.mp4"

    var directVideoPaths: [String] {
        let ordered: [String?]
        if modelId == 6 {
            ordered = [videoDownload, videoFile, previewVideo, video]
        } else {
            ordered = [videoDownload, video, videoFile, previewVideo]
        }
        var result: [String] = []
        for candidate in ordered {
            guard let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  !value.lowercased().contains(Self.placeholderVideoFile),
                  !result.contains(value) else { continue }
            result.append(value)
        }
        return result
    }

    var directVideoPath: String? {
        directVideoPaths.first
    }

    var hlsPath: String? {
        for candidate in [videoHls, videoHlsH265] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    var publishedDay: String {
        guard let value = publishedAt, value.count >= 10 else { return "" }
        return String(value.prefix(10))
    }

    var allTags: [String] {
        var result: [String] = []
        for value in (tags ?? []) + (tagList ?? []) {
            let title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, !result.contains(title) {
                result.append(title)
            }
        }
        return result
    }

}



struct OneTag: Codable, Identifiable, Hashable {
    let id: Int
    var sort: Int?
    var title: String?

    var displayTitle: String {
        let value = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "未命名" : value
    }
}

/// `tags` / `tag_list` 既可能是字符串数组，也可能是 `{id, slug}` / `{id, title}` 对象数组。
struct OneTagValue: Codable, Hashable {
    let id: Int?
    let title: String

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let value = try? single.decode(String.self),
           !value.isEmpty {
            id = nil
            title = value
            return
        }
        let container = try decoder.container(keyedBy: AnyKey.self)
        id = (try? container.decode(Int.self, forKey: AnyKey(stringValue: "id")))
            ?? (try? container.decode(Int.self, forKey: AnyKey(stringValue: "tag_id")))
        for key in ["title", "name", "slug", "tag_name", "value"] {
            if let value = try? container.decode(String.self, forKey: AnyKey(stringValue: key)),
               !value.isEmpty {
                title = value
                return
            }
        }
        title = ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(title)
    }
}

struct OneComment: Decodable, Identifiable, Hashable {
    let id: Int
    var mainCommentId: Int?
    var replyId: Int?
    var replyCount: Int?
    var userId: Int?
    var remark: String?
    var text: String?
    var createdAt: String?
    var likes: Int?
    var imagePath: String?
    var images: [OneCommentImage]?
    var activeLevel: Int?
    var author: String?
    var avatar: String?
    var avatarThumbnail: String?
    var vipLevel: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case mainCommentId = "main_comment_id"
        case replyId = "reply_id"
        case replyCount = "reply_count"
        case userId = "user_id"
        case remark
        case text
        case createdAt = "created_at"
        case likes
        case imagePath = "image_path"
        case images
        case activeLevel = "active_level"
        case author
        case avatar
        case avatarThumbnail = "avatar_thumbnail"
        case vipLevel = "vip_level"
    }

    var displayAuthor: String {
        let value = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "匿名用户" : value
    }

    var displayText: String {
        let value = (text ?? remark ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value
    }
}

struct OneCommentImage: Decodable, Hashable {
    var imagePath: String?
    var imageSmallPath: String?
    var imageBigPath: String?

    enum CodingKeys: String, CodingKey {
        case imagePath = "image_path"
        case imageSmallPath = "image_small_path"
        case imageBigPath = "image_big_path"
    }
}

// MARK: - 账号

struct OneUser: Codable, Identifiable, Hashable {
    let id: Int
    var username: String?
    var nickname: String?
    var sex: String?
    var avatar: String?
    var mobile: String?
    var userKey: String?
    var token: String?
    var isVisitor: Int?
    var integral: Int?
    var desc: String?
    var vipLevel: Int?
    var vipExpiry: String?

    enum CodingKeys: String, CodingKey {
        case id
        case username
        case nickname
        case sex
        case avatar
        case mobile
        case userKey = "user_key"
        case token
        case isVisitor = "is_visitor"
        case integral
        case desc
        case vipLevel = "vip_level"
        case vipExpiry = "vip_expiry"
    }

    var displayName: String {
        for candidate in [nickname, username] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return "One 用户"
    }

    var isGuest: Bool {
        (isVisitor ?? 1) != 0
    }
}

struct OneDomain: Decodable {
    var api: [String]?
    var video: [String]?
    var videoHls: [String]?
    var flutterVideoDownload: [String]?
    var flutterVideoPlay: [String]?
    var flutterTsDomain: [String]?
    var audio: [String]?
    var image: [String]?
    var imageLow: [String]?

    enum CodingKeys: String, CodingKey {
        case api
        case video
        case videoHls = "video_hls"
        case flutterVideoDownload = "flutter_video_download"
        case flutterVideoPlay = "flutter_video_play"
        case flutterTsDomain = "flutter_ts_domain"
        case audio
        case image
        case imageLow = "image_low"
    }
}

struct OneBootstrap: Decodable {
    var user: OneUser?
    var domain: OneDomain?
    var serverTime: String?
    var notice: String?

    enum CodingKeys: String, CodingKey {
        case user
        case domain
        case serverTime = "server_time"
        case notice
    }
}

struct OneLoginResponse: Decodable {
    var code: Int
    var message: String?
    var data: OneUser?
}

struct OneSeries: Decodable, Identifiable, Hashable {
    let id: Int
    var title: String?
    var author: String?
    var thumb: String?
    var thumbnail: String?
    var end: Int?
    var firstAt: String?
    var latestAt: String?
    var likeTotal: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case author
        case thumb
        case thumbnail
        case end
        case firstAt = "first_at"
        case latestAt = "latest_at"
        case likeTotal = "like_total"
    }
}

struct OneChapter: Decodable, Identifiable, Hashable {
    let id: Int
    var title: String?
    var thumb: String?
    var thumbnail: String?
    var chapter: Int?
    var description: String?
    var publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case thumb
        case thumbnail
        case chapter
        case description
        case publishedAt = "published_at"
    }
}

struct OneSeriesDetail: Decodable {
    var title: String?
    var author: String?
    var thumb: String?
    var end: Int?
    var chapters: [OneChapter]?
}

struct OneListResult<Item: Decodable>: Decodable {
    var list: [Item]
}

struct OneLastDate: Decodable {
    var date: String?

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let value = try? single.decode(String.self) {
            date = value
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try? container.decode(String.self, forKey: .date)
    }

    private enum CodingKeys: String, CodingKey { case date }
}

struct OneSession: Codable {
    var token: String
    var uuid: String
    var userKey: String
    var user: OneUser?

    static func fresh() -> OneSession {
        OneSession(
            token: "",
            uuid: UUID().uuidString.lowercased(),
            userKey: "",
            user: nil
        )
    }
}

// MARK: - 错误

enum OneError: LocalizedError {
    case business(code: Int, message: String)
    case http(status: Int)
    case transport(String)
    case decoding(String)
    case unauthorized(String)
    case noHost
    case crypto(String)

    var errorDescription: String? {
        switch self {
        case let .business(code, message):
            return "服务端返回 \(code)：\(message)"
        case let .http(status):
            return "请求失败（HTTP \(status)）"
        case let .transport(message):
            return "连接失败：\(message)"
        case let .decoding(message):
            return "数据解析失败：\(message)"
        case let .unauthorized(message):
            return "登录态失效：\(message)"
        case .noHost:
            return "全部线路均不可用，请稍后重试。"
        case let .crypto(message):
            return "加解密失败：\(message)"
        }
    }
}