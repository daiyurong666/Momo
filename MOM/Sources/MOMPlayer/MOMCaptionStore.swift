import Foundation

/// 一条可用字幕轨道。`path` 是本地文件路径；在线字幕下载后也落成文件。
public struct MOMCaptionTrack: Identifiable, Equatable, Sendable {
    public let path: String
    public let title: String
    public let language: String
    public let isOnline: Bool

    public var id: String { path }

    public init(path: String, title: String, language: String, isOnline: Bool) {
        self.path = path
        self.title = title
        self.language = language
        self.isOnline = isOnline
    }

    /// 5.1 的语言优先级：简中 5、繁中 4、中文 3、英文 1。
    public var languagePriority: Int {
        let lower = (language + " " + title).lowercased()
        if lower.contains("zh-cn") || lower.contains("chs") || lower.contains("简体") || lower.contains("简中") || lower.contains("sc") {
            return 5
        }
        if lower.contains("zh-tw") || lower.contains("cht") || lower.contains("繁体") || lower.contains("繁中") || lower.contains("tc") {
            return 4
        }
        if lower.contains("zh") || lower.contains("中文") || lower.contains("chinese") {
            return 3
        }
        if lower.contains("en") || lower.contains("英文") || lower.contains("english") {
            return 1
        }
        return 2
    }
}

/// 本地字幕库。移植 5.1 `PeachLocalCaptionStore` 的关键口径：
/// 同目录发现、按视频记忆选中轨、显式关闭、按轨记忆偏移、自动中文字幕。
public final class MOMCaptionStore: @unchecked Sendable {
    public static let shared = MOMCaptionStore()

    private let defaults = UserDefaults.standard
    private let fileManager = FileManager.default

    private init() {}

    // MARK: - 目录

    public var storageDirectory: URL {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = documents.appendingPathComponent("MOM/Subtitles", isDirectory: true)
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func keyDirectory(for videoKey: String) -> URL {
        let safe = sanitize(videoKey)
        let url = storageDirectory.appendingPathComponent(safe, isDirectory: true)
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sanitize(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "_" }
        let text = String(scalars)
        return text.isEmpty ? "video" : String(text.prefix(96))
    }

    // MARK: - 发现

    /// 本地视频同目录 + 已下载到本库的字幕。
    public func tracks(videoKey: String, localVideoPath: String? = nil) -> [MOMCaptionTrack] {
        var result: [MOMCaptionTrack] = []
        var seen = Set<String>()

        if let localVideoPath, !localVideoPath.isEmpty {
            let videoURL = URL(fileURLWithPath: localVideoPath)
            let directory = videoURL.deletingLastPathComponent()
            let stem = videoURL.deletingPathExtension().lastPathComponent.lowercased()
            let files = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for file in files {
                let ext = file.pathExtension.lowercased()
                guard ["srt", "vtt", "ass", "ssa"].contains(ext) else { continue }
                let fileStem = file.deletingPathExtension().lastPathComponent.lowercased()
                guard fileStem == stem || fileStem.hasPrefix(stem) || stem.hasPrefix(fileStem) else { continue }
                guard seen.insert(file.path).inserted else { continue }
                result.append(track(at: file, isOnline: false))
            }
        }

        let downloaded = (try? fileManager.contentsOfDirectory(
            at: keyDirectory(for: videoKey),
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for file in downloaded {
            let ext = file.pathExtension.lowercased()
            guard ["srt", "vtt", "ass", "ssa"].contains(ext) else { continue }
            guard seen.insert(file.path).inserted else { continue }
            result.append(track(at: file, isOnline: true))
        }

        return result.sorted {
            if $0.languagePriority == $1.languagePriority { return $0.title < $1.title }
            return $0.languagePriority > $1.languagePriority
        }
    }

    private func track(at url: URL, isOnline: Bool) -> MOMCaptionTrack {
        let name = url.deletingPathExtension().lastPathComponent
        let language = languageName(for: name)
        return MOMCaptionTrack(path: url.path, title: name, language: language, isOnline: isOnline)
    }

    private func languageName(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("zh-cn") || lower.contains("chs") || lower.contains("简体") || lower.contains("简中") {
            return "简体中文"
        }
        if lower.contains("zh-tw") || lower.contains("cht") || lower.contains("繁体") || lower.contains("繁中") {
            return "繁体中文"
        }
        if lower.contains("en") || lower.contains("eng") || lower.contains("english") {
            return "English"
        }
        return "中文"
    }

    // MARK: - 选中与偏移

    public func selectedTrack(videoKey: String, localVideoPath: String? = nil) -> MOMCaptionTrack? {
        let tracks = tracks(videoKey: videoKey, localVideoPath: localVideoPath)
        let stored = defaults.string(forKey: selectedKey(videoKey))
        if stored == "__none__" { return nil }
        if let stored, let match = tracks.first(where: { $0.path == stored }) {
            return match
        }
        guard defaults.object(forKey: autoChineseKey) as? Bool ?? true else { return nil }
        return tracks.first(where: { $0.languagePriority >= 3 })
    }

    public func select(_ track: MOMCaptionTrack?, videoKey: String) {
        defaults.set(track?.path ?? "__none__", forKey: selectedKey(videoKey))
    }

    public func offsetSeconds(for track: MOMCaptionTrack) -> Double {
        let value = defaults.double(forKey: offsetKey(track.path))
        return max(-60, min(60, value))
    }

    public func setOffset(_ seconds: Double, for track: MOMCaptionTrack) {
        if abs(seconds) < 0.001 {
            defaults.removeObject(forKey: offsetKey(track.path))
            return
        }
        defaults.set(max(-60, min(60, seconds)), forKey: offsetKey(track.path))
    }

    public var autoChineseEnabled: Bool {
        get { defaults.object(forKey: autoChineseKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: autoChineseKey) }
    }

    // MARK: - 保存

    @discardableResult
    public func saveSubtitle(text: String, fileName: String, videoKey: String) throws -> MOMCaptionTrack {
        guard let ext = MOMCaptionRenderer.fileExtension(for: text) else {
            throw NSError(domain: "MOM.Subtitles", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "字幕源返回的内容不是可识别的 SRT/VTT/ASS/SSA 字幕"
            ])
        }
        let base = sanitize(fileName.isEmpty ? "subtitle" : fileName)
        var fileNameWithExtension = base
        if !fileNameWithExtension.lowercased().hasSuffix(".\(ext)") {
            fileNameWithExtension += ".\(ext)"
        }
        let url = keyDirectory(for: videoKey).appendingPathComponent(fileNameWithExtension)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let track = track(at: url, isOnline: true)
        select(track, videoKey: videoKey)
        return track
    }

    /// 从文件 App / 其它 App 导入一条本地字幕。Security-scoped URL 只在读取期间持有。
    @discardableResult
    public func importSubtitle(from url: URL, videoKey: String) throws -> MOMCaptionTrack {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let text = MOMCaptionRenderer.captionText(from: data) else {
            throw NSError(domain: "MOM.Subtitles", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "这个文件不是可识别的字幕"
            ])
        }
        return try saveSubtitle(
            text: text,
            fileName: url.deletingPathExtension().lastPathComponent,
            videoKey: videoKey
        )
    }

    public func remove(_ track: MOMCaptionTrack) {
        try? fileManager.removeItem(atPath: track.path)
    }

    private func selectedKey(_ videoKey: String) -> String { "mom.caption.selected." + sanitize(videoKey) }
    private func offsetKey(_ path: String) -> String { "mom.caption.offset." + sanitize(path) }
    private let autoChineseKey = "mom.caption.autoChinese"
}