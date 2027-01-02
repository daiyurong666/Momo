import Foundation

/// 一个待评分的 115 文件。番号由调用方通过项目统一的文件名规则提取，避免垃圾规则另造番号口径。
public struct PeachJunkFileDescriptor: Equatable, Sendable {
    public var id: String
    public var fileID: String
    public var name: String
    public var bytes: UInt64
    public var code: String

    public init(id: String, fileID: String, name: String, bytes: UInt64, code: String = "") {
        self.id = id
        self.fileID = fileID
        self.name = name
        self.bytes = bytes
        self.code = code
    }
}

/// 同一目录的文件一起评分，才能识别正片配套图、推广插页集群与成套资源。
public struct PeachJunkDirectorySnapshot: Equatable, Sendable {
    public var directoryID: String
    public var path: String
    public var releaseCode: String
    public var files: [PeachJunkFileDescriptor]
    public var accountID: String

    public init(directoryID: String, path: String, releaseCode: String = "", files: [PeachJunkFileDescriptor], accountID: String = "") {
        self.directoryID = directoryID
        self.path = path
        self.releaseCode = releaseCode
        self.files = files
        self.accountID = accountID
    }
}

public struct PeachJunkFileCandidate: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var fileID: String
    public var parentID: String
    public var name: String
    public var directoryPath: String
    public var bytes: UInt64
    public var score: Int
    public var reasons: [String]
    public var accountID: String

    public init(id: String, fileID: String, parentID: String, name: String, directoryPath: String, bytes: UInt64, score: Int, reasons: [String], accountID: String = "") {
        self.id = id
        self.fileID = fileID
        self.parentID = parentID
        self.name = name
        self.directoryPath = directoryPath
        self.bytes = bytes
        self.score = score
        self.reasons = reasons
        self.accountID = accountID
    }

    /// 60 分以上仍需用户手动选择；分数只区分证据强度，不代表自动删除授权。
    public var requiresReview: Bool { score < PeachJunkFileRules.highConfidenceThreshold }
    public var isDeletable: Bool { PeachJunkFileRules.isDeletableIdentifier(fileID) }
}

/// 常规媒体扫描与单独垃圾扫描共用的结果快照。只保存识别证据，不代表任何删除授权。
public struct PeachJunkScanResult: Codable, Equatable, Sendable {
    public var candidates: [PeachJunkFileCandidate]
    public var directoryCount: Int
    public var fileCount: Int
    public var isPartial: Bool
    public var source: String
    public var startedAt: Date
    public var completedAt: Date
    public var status: String

    public init(candidates: [PeachJunkFileCandidate], directoryCount: Int, fileCount: Int, isPartial: Bool, source: String, startedAt: Date = Date(), completedAt: Date = Date(), status: String) {
        self.candidates = candidates
        self.directoryCount = directoryCount
        self.fileCount = fileCount
        self.isPartial = isPartial
        self.source = source
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.status = status
    }
}

/// 独立 Swift 规则实现：吸收老司机的附件分类与 Peach 的保守评分思想，不执行上游代码。
/// 本类型只做纯计算，不访问网络、数据库或 115；所有删除决策都属于调用方和用户。
public enum PeachJunkFileRules {
    public static let reviewThreshold = 40
    public static let highConfidenceThreshold = 60

    private static let videoExtensions: Set<String> = ["mp4", "mkv", "avi", "wmv", "mov", "m4v", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "flv", "rm", "rmvb", "iso"]
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp", "tif", "tiff", "heic", "jfif"]
    private static let protectedSidecarExtensions: Set<String> = ["nfo", "srt", "ass", "ssa", "vtt", "sub", "idx", "strm"]
    private static let internetShortcutExtensions: Set<String> = ["url", "webloc", "website"]
    private static let pageArchiveExtensions: Set<String> = ["mhtml", "mht", "htm", "html"]
    private static let installerExtensions: Set<String> = ["apk", "exe", "msi"]
    private static let scriptExtensions: Set<String> = ["bat", "cmd", "vbs", "scr", "hta"]
    private static let temporaryExtensions: Set<String> = ["tmp", "bak"]

    private static let oneGiB: UInt64 = 1024 * 1024 * 1024
    private static let junkVideoMaxBytes: UInt64 = 120 * 1024 * 1024
    private static let installerMaxBytes: UInt64 = 64 * 1024 * 1024
    private static let repeatedCopyMaxBytes: UInt64 = 16 * 1024 * 1024
    private static let decoratedImageMaxBytes: UInt64 = 1536 * 1024
    private static let brandImageMaxBytes: UInt64 = 300 * 1024
    private static let bundleDirectoryAssets = 20
    private static let promoClusterFiles = 3
    private static let repeatedCopyFolders = 3

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // 内置规则均为开发期常量；非法规则应在测试阶段直接暴露。
        do { return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
        catch { fatalError("Invalid junk rule regex: \(pattern)") }
    }

    private static let domain = regex(#"(?:https?://)?(?:www\.)?[a-z0-9][a-z0-9-]{1,30}\.(?:com|net|me|la|xyz|cc|tv|top|vip|club|info|org|pw|cn|app|site|online|shop|fun|live|co)(?![a-z0-9])"#)
    private static let promoPhrase = regex(#"(?:扫码|扫一扫|掃一掃|扫描|掃描|QR ?CODE|二维码|二維碼|加微信|微信号|微信\s*[:：]|免费看|免费玩|福利群|最新(?:地址|位址|網址|网址)|(?:地址|位址|網址|网址)(?:發佈|发布|獲取|获取)|收藏不迷路|永久(?:域名|地址|发布)|地址发布器|防屏蔽|资源获取|点击(?:观看|下载|进入)|下载APP|签到|代币|领取|强力推荐|在线视频|手机看片|澳门|赌场|博彩|棋牌|广告宣传|廣告宣傳)"#)
    private static let promoFiller = regex(#"(?:免费\d*禁|免费|免費|手游|手遊|成人遊?戲|成人游戏|下载安装|安装|安裝|访问|訪問)"#)
    private static let promoDirectory = regex(#"(?:論壇文宣|论坛文宣|宣傳文本|宣传文本|文宣|宣傳|一键约炮|一鍵約炮|全国外围|聊天室|免费体验|限时免费|第一会所宣传|第一會所宣傳)"#)
    private static let directoryPack = regex(#"[a-z0-9][a-z0-9-]{1,30}\.[a-z]{2,10}[-_ ]+\[?[a-z]{2,6}-?\d{2,5}"#)
    private static let artworkName = regex(#"^(?:poster|fanart|fans|thumb|cover|folder|landscape|backdrop|clearlogo|clearart)(?:[-_ ]?\d+)?$"#)
    private static let shotTail = regex(#"[-_. ]?(?:s|t|pl|ps|thumb|poster|cover|fanart|big|small)$"#)
    private static let discTail = regex(#"[-_. ]?(?:bd|bdmv|bdiso|bdrip|dvd|dvdiso|iso|uhd|fhd|hd)$"#)
    private static let partMark = regex(#"(?:(?:cd|part|pt|disc|disk|dvd|vol)[-_ ]?\d{1,2}|[-_ ]\d{1,2}|\(\d+\))$"#)
    private static let adBrand = regex(#"(?:91(?:短视频|视频|国产|AV|約炮|约炮)|成人抖音|杏吧|草榴|成人头条|泡芙短视频|含羞草|成人游戏|169BBS|SEX169)"#)
    private static let adBrandForm = regex(#"(?:APP|一键|导航|聊天室|免费体验|限时免费|扫码|资源获取|网址|发布页)"#)
    private static let trailingCopyNumber = regex(#"\(\d+\)$"#)
    private static let whitespace = regex(#"\s+"#)

    private struct Facts {
        var descriptor: PeachJunkFileDescriptor
        var ext: String
        var stem: String
        var foldedStem: String
        var isVideo: Bool
        var isImage: Bool
        var isArtwork: Bool
        var isPart: Bool
    }

    private struct MutableAssessment {
        var score = 0
        var weakScore = 0
        var reasons: [String] = []

        mutating func add(_ points: Int, _ reason: String, weak: Bool = false) {
            score += points
            if weak { weakScore += points }
            if !reasons.contains(reason) { reasons.append(reason) }
        }
    }

    public static func isDeletableIdentifier(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value != "0" && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func candidates(in directories: [PeachJunkDirectorySnapshot]) -> [PeachJunkFileCandidate] {
        var factsByDirectory: [String: [Facts]] = [:]
        var videoStemsByDirectory: [String: Set<String>] = [:]
        var promoNeighboursByDirectory: [String: Int] = [:]

        for directory in directories {
            let facts = directory.files.map(makeFacts)
            factsByDirectory[directory.directoryID] = facts
            var videoStems = Set<String>()
            for fact in facts where fact.isVideo || fact.descriptor.bytes >= oneGiB {
                let key = fact.stem.lowercased()
                videoStems.insert(key)
                let trimmed = replacing(discTail, in: key)
                if !trimmed.isEmpty { videoStems.insert(trimmed) }
            }
            videoStemsByDirectory[directory.directoryID] = videoStems
            promoNeighboursByDirectory[directory.directoryID] = facts.filter { fact in
                let spoken = despaced(fact.stem)
                let residue = promoResidue(spoken)
                return containsPromotion(spoken) && residue < 14
            }.count
        }

        let repeatedCopies = repeatedCopyCounts(directories, factsByDirectory: factsByDirectory)
        var output: [PeachJunkFileCandidate] = []
        for directory in directories {
            let facts = factsByDirectory[directory.directoryID] ?? []
            let videoStems = videoStemsByDirectory[directory.directoryID] ?? []
            let bundled = facts.count >= bundleDirectoryAssets
            let promoNeighbours = promoNeighboursByDirectory[directory.directoryID] ?? 0
            for fact in facts {
                let copyCount = repeatedCopies[copyKey(fact)] ?? 0
                guard let assessment = assess(
                    fact,
                    directory: directory,
                    bundled: bundled,
                    siblingVideos: videoStems,
                    promoNeighbours: promoNeighbours,
                    repeatedCopies: copyCount
                ) else { continue }
                output.append(PeachJunkFileCandidate(
                    id: fact.descriptor.id,
                    fileID: fact.descriptor.fileID,
                    parentID: directory.directoryID,
                    name: fact.descriptor.name,
                    directoryPath: directory.path,
                    bytes: fact.descriptor.bytes,
                    score: assessment.score,
                    reasons: assessment.reasons,
                    accountID: directory.accountID
                ))
            }
        }
        return output.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func makeFacts(_ descriptor: PeachJunkFileDescriptor) -> Facts {
        let ext = (descriptor.name as NSString).pathExtension.lowercased()
        let stem = (descriptor.name as NSString).deletingPathExtension
        let folded = replacing(whitespace, in: stem.precomposedStringWithCanonicalMapping).lowercased()
        return Facts(
            descriptor: descriptor,
            ext: ext,
            stem: stem,
            foldedStem: folded,
            isVideo: videoExtensions.contains(ext),
            isImage: imageExtensions.contains(ext),
            isArtwork: fullMatch(artworkName, stem),
            isPart: fullMatch(partMark, stem) || firstMatch(partMark, stem) != nil
        )
    }

    private static func assess(
        _ fact: Facts,
        directory: PeachJunkDirectorySnapshot,
        bundled: Bool,
        siblingVideos: Set<String>,
        promoNeighbours: Int,
        repeatedCopies: Int
    ) -> MutableAssessment? {
        let file = fact.descriptor
        if protectedSidecarExtensions.contains(fact.ext) || fact.isArtwork || isSoftwareFile(fact) { return nil }
        if fact.isVideo && (!file.code.isEmpty || fact.isPart) { return nil }
        if fact.isImage && !file.code.isEmpty { return nil }
        if fact.isImage && hasSiblingOriginal(fact.stem, videos: siblingVideos) { return nil }
        if file.bytes >= oneGiB { return nil }

        let spoken = despaced(fact.stem)
        let residue = promoResidue(spoken)
        let promo = containsPromotion(spoken)
        let directoryIsPromo = contains(promoDirectory, directory.path)
        let siblingProtected = fact.isImage && hasSiblingOriginal(fact.stem, videos: siblingVideos)
        let selfEvident = !fact.isVideo && (!file.code.isEmpty || file.bytes >= oneGiB || siblingProtected)
        var result = MutableAssessment()

        if internetShortcutExtensions.contains(fact.ext) {
            result.add(60, "网页快捷方式")
        } else if pageArchiveExtensions.contains(fact.ext) {
            result.add(60, "保存的网页或网页存档")
        } else if installerExtensions.contains(fact.ext), file.bytes > 0, file.bytes < installerMaxBytes {
            result.add(60, "媒体目录中的小型安装程序")
        } else if scriptExtensions.contains(fact.ext) {
            result.add(40, "媒体目录中的脚本附件", weak: true)
        } else if temporaryExtensions.contains(fact.ext) {
            result.add(40, "临时或备份文件", weak: true)
        }

        if promo && residue < 6 && !bundled {
            result.add(60, "文件名主体几乎只有推广信息")
        } else if promo && residue < 14 && !bundled {
            result.add(30, "文件名主要是推广信息")
            if promoNeighbours >= promoClusterFiles {
                result.add(30, "同目录存在 \(promoNeighbours) 个相似推广文件")
            }
        }

        if fact.isImage && decoratedName(fact.stem) && file.bytes <= decoratedImageMaxBytes && (promo || residue < 6) {
            result.add(60, "装饰性推广图命名")
        } else if fact.isImage && file.bytes <= brandImageMaxBytes && contains(adBrand, fact.stem) && contains(adBrandForm, fact.stem) {
            result.add(60, "小型品牌推广图与下载/导航词同时出现")
        }

        if directoryIsPromo {
            if fact.isVideo {
                result.add(30, "位于明确的宣传目录", weak: true)
            } else {
                result.add(50, "位于明确的宣传目录", weak: true)
            }
        } else if contains(directoryPack, directory.path), !selfEvident {
            result.add(45, "位于推广站样式目录", weak: true)
        }

        if fact.isVideo {
            if file.bytes < junkVideoMaxBytes {
                result.add(10, "无番号视频且小于 120 MB", weak: true)
            }
        } else if fact.isImage && file.code.isEmpty {
            // 普通无番号图片只有 20 分，不会单独成为候选；避免老司机规则把全部图片一刀切。
            result.add(20, "无番号图片，需结合其他证据", weak: true)
        }

        if repeatedCopies >= repeatedCopyFolders && file.bytes <= repeatedCopyMaxBytes && file.code.isEmpty && !fact.isArtwork {
            result.add(45, "同名同体积附件出现在 \(repeatedCopies) 个作品目录", weak: true)
        }

        if result.weakScore > 0 && result.score - result.weakScore < highConfidenceThreshold {
            result.score = min(result.score, highConfidenceThreshold - 1)
        }
        guard result.score >= reviewThreshold, !result.reasons.isEmpty else { return nil }
        return result
    }

    private static func repeatedCopyCounts(
        _ directories: [PeachJunkDirectorySnapshot],
        factsByDirectory: [String: [Facts]]
    ) -> [String: Int] {
        var locations: [String: Set<String>] = [:]
        for directory in directories where !directory.releaseCode.isEmpty {
            for fact in factsByDirectory[directory.directoryID] ?? [] {
                let file = fact.descriptor
                guard file.bytes > 0, file.bytes <= repeatedCopyMaxBytes, file.code.isEmpty, !fact.isArtwork else { continue }
                if isSoftwareFile(fact) { continue }
                locations[copyKey(fact), default: []].insert(directory.directoryID)
            }
        }
        return locations.compactMapValues { $0.count >= repeatedCopyFolders ? $0.count : nil }
    }

    private static func copyKey(_ fact: Facts) -> String {
        var stem = fact.stem.precomposedStringWithCanonicalMapping.lowercased()
        stem = replacing(whitespace, in: stem)
        stem = replacing(trailingCopyNumber, in: stem)
        return stem + "." + fact.ext + "|\(fact.descriptor.bytes)"
    }

    private static func isSoftwareFile(_ fact: Facts) -> Bool {
        let lower = fact.descriptor.name.lowercased()
        if ["md", "dll"].contains(fact.ext) { return true }
        if ["json", "txt", "rst", ""].contains(fact.ext), lower.hasPrefix("readme") || lower.hasPrefix("license") || lower.hasPrefix("licence") || lower.hasPrefix("notice") {
            return true
        }
        return ["package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml"].contains(lower)
    }

    private static func hasSiblingOriginal(_ stem: String, videos: Set<String>) -> Bool {
        let key = stem.lowercased()
        guard !key.isEmpty else { return false }
        if videos.contains(key) { return true }
        let trimmed = replacing(shotTail, in: key)
        return !trimmed.isEmpty && videos.contains(trimmed)
    }

    private static func containsPromotion(_ text: String) -> Bool {
        contains(domain, text) || contains(promoPhrase, text)
    }

    private static func despaced(_ name: String) -> String {
        let tokens = name.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count >= 5 else { return name }
        let short = tokens.filter { $0.count <= 2 }.count
        return Double(short) >= Double(tokens.count) * 0.7 ? tokens.joined() : name
    }

    private static func promoResidue(_ name: String) -> Int {
        var text = replacing(domain, in: name)
        text = replacing(promoPhrase, in: text)
        text = replacing(promoFiller, in: text)
        var count = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 65...90, 97...122, 0x4E00...0x9FFF, 0x3040...0x30FF, 0xAC00...0xD7AF:
                count += 1
            default:
                break
            }
        }
        return count
    }

    private static func decoratedName(_ stem: String) -> Bool {
        let marks = ["❤", "♥", "❥", "♡", "💕", "💗", "💖", "💘", "💝"]
        return marks.reduce(0) { $0 + stem.components(separatedBy: $1).count - 1 } >= 2
    }

    private static func contains(_ regex: NSRegularExpression, _ text: String) -> Bool {
        firstMatch(regex, text) != nil
    }

    private static func firstMatch(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func fullMatch(_ regex: NSRegularExpression, _ text: String) -> Bool {
        guard let match = firstMatch(regex, text) else { return false }
        return match.range == NSRange(location: 0, length: (text as NSString).length)
    }

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String = "") -> String {
        regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }
}
