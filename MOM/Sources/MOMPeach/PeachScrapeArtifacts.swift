import Foundation
import UIKit
import ImageIO

// MARK: - 剧照清晰度排序（对齐 5.1 PeachStillRanking）

public enum PeachStillRanking {
    static func pixelSize(_ urlString: String) -> (width: Int, height: Int)? {
        let match = PeachText.firstMatch("([0-9]{3,5})[xX_]([0-9]{3,5})", in: urlString)
        guard !match.isEmpty else { return nil }
        let w = Int(PeachText.firstMatch("([0-9]{3,5})", in: match)) ?? 0
        let h = Int(PeachText.firstMatch("[xX_]([0-9]{3,5})", in: match).replacingOccurrences(of: "x", with: "").replacingOccurrences(of: "X", with: "").replacingOccurrences(of: "_", with: "")) ?? 0
        guard w >= 64, h >= 64, w <= 20000, h <= 20000 else { return nil }
        return (w, h)
    }

    public static func isLandscape(_ urlString: String) -> Bool {
        guard let size = pixelSize(urlString) else { return true }
        return size.width >= size.height
    }

    public static func clarityScore(_ urlString: String) -> Int {
        let lower = urlString.lowercased()
        if lower.isEmpty { return 0 }
        if let size = pixelSize(lower) {
            let area = size.width * size.height
            return 1000 + min(area / 10000, 800)
        }
        var score = 100
        if lower.contains("awsimgsrc") || lower.contains("pics_dig") { score += 120 }
        else if lower.contains("pics.dmm.co.jp") { score += 80 }
        if lower.contains("jp-") || lower.contains("jp_") { score += 60 }
        else if lower.contains("pl.") || lower.contains("pl_") { score += 30 }
        else if lower.contains("thumbnail") || lower.contains("thumb") || lower.contains("/tn_") || lower.contains("ps.") || lower.contains("-ps") { score -= 40 }
        if lower.contains(".gif") { score -= 20 }
        return score
    }

    public static func sortedByClarity(_ urls: [String]) -> [String] {
        urls.enumerated().sorted { left, right in
            let ls = clarityScore(left.element), rs = clarityScore(right.element)
            if ls != rs { return ls > rs }
            return left.offset < right.offset
        }.map(\.element)
    }
}

// MARK: - 刮削产物写出（NFO / 封面 / 最多 5 张达标剧照 / 可选字幕）

public final class PeachScrapeArtifacts: @unchecked Sendable {
    public static let shared = PeachScrapeArtifacts()
    private let maxStills = 5
    public static let posterMaxEdge = 2400
    private let minStillPixelArea = 640 * 360
    private let minStillEdge = 640
    private let fetchTimeout: TimeInterval = 7
    private let fetchMaxBytes = 8 * 1024 * 1024

    private init() {}

    public func safeCode(_ code: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        var safe = code.uppercased().components(separatedBy: allowed.inverted).joined(separator: "-")
        while safe.contains("--") { safe = safe.replacingOccurrences(of: "--", with: "-") }
        return safe.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
    }

    public func codeForMetadata(_ metadata: PeachMediaMetadata, record: PeachMediaRecord) -> String? {
        var code = metadata.normalizedNumber
        if code.isEmpty { code = PeachFilenameCodeRules.code(fromFileName: record.name) }
        if code.isEmpty { code = PeachFilenameCodeRules.code(fromFileName: (record.path as NSString).lastPathComponent) }
        let safe = safeCode(code)
        return safe.isEmpty ? nil : safe
    }

    public func artifactsDirectory(forCode code: String) -> URL {
        let safe = safeCode(code)
        return PeachPaths.artifactsRoot.appendingPathComponent(safe.isEmpty ? "unsorted" : safe, isDirectory: true)
    }

    public func ensureDirectory(forCode code: String) throws -> URL {
        let directory = artifactsDirectory(forCode: code)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { throw PeachError.message("刮削产物目录创建失败：\(error.localizedDescription)") }
        return directory
    }

    public func writeArtifacts(metadata: PeachMediaMetadata, record: PeachMediaRecord, config: PeachArtifactConfig) async throws -> PeachArtifactBundle {
        try Task.checkCancellation()
        guard let code = codeForMetadata(metadata, record: record) else {
            throw PeachError.notFound("未能从刮削结果或文件名确定番号，拒绝按占位名生成产物")
        }
        let directory = try ensureDirectory(forCode: code)
        var files: [PeachArtifactFile] = []
        var missing: [String] = []

        if config.scrapeNFO {
            do {
                let path = try PeachNFOWriter.write(metadata: metadata, record: record, code: code, to: directory)
                files.append(PeachArtifactFile(name: "\(code).nfo", path: path, kind: .nfo))
            } catch {
                missing.append("NFO")
                PeachLog("NFO 写出失败 code=\(code) error=\(error.localizedDescription)")
            }
        }

        var posterSource = metadata.localPosterURLString.isEmpty ? metadata.posterURLString : metadata.localPosterURLString
        if posterSource.isEmpty, let first = metadata.artworkURLStrings.first { posterSource = first }
        // 封面与首批剧照并行下载，避免串行等待多张大图。
        let resolvedPosterSource = posterSource
        async let posterDataTask: Data? = posterDataIfNeeded(enabled: config.scrapePoster, source: resolvedPosterSource)

        if config.scrapeStill {
            let ranked = PeachStillRanking.sortedByClarity(metadata.artworkURLStrings)
            var highDatas: [Data] = []
            var lowDatas: [Data] = []
            var nextIndex = 0
            let batchSize = 4
            // 候选与时间双上限：最多尝试 12 个候选、总时长约 12 秒，避免 24 张候选在超时源上
            // 一批批重试把单条刮削拖到几十秒；高清优先，高清不足时用 320×180 以上低清图补齐 5 张。
            let maxCandidateAttempts = min(ranked.count, 12)
            let deadline = Date().addingTimeInterval(12)
            while nextIndex < maxCandidateAttempts && highDatas.count < maxStills {
                try Task.checkCancellation()
                if Date() >= deadline { break }
                let end = min(nextIndex + batchSize, maxCandidateAttempts)
                let batch = Array(ranked[nextIndex..<end])
                nextIndex = end
                let datas = try await downloadBatch(batch)
                try Task.checkCancellation()
                for data in datas {
                    guard let data else { continue }
                    if stillMeetsQuality(data) {
                        if highDatas.count < maxStills { highDatas.append(data) }
                    } else if stillFallbackAcceptable(data), lowDatas.count < maxStills {
                        lowDatas.append(data)
                    }
                }
            }
            var selected = Array(highDatas.prefix(maxStills))
            let lowNeeded = maxStills - selected.count
            if lowNeeded > 0 { selected.append(contentsOf: lowDatas.prefix(lowNeeded)) }
            var saved = 0
            for data in selected {
                let name = "\(code)-\(saved + 1).jpg"
                if writeJPEG(data, directory: directory, name: name) {
                    files.append(PeachArtifactFile(name: name, path: directory.appendingPathComponent(name).path, kind: .still))
                    saved += 1
                }
            }
            if saved == 0 { missing.append("剧照") }
            else if saved < min(ranked.count, maxStills) { missing.append("剧照（仅 \(saved)/\(min(ranked.count, maxStills)) 张达标）") }
            if saved > highDatas.count && lowDatas.count > 0 {
                PeachLog("刮削剧照低清兜底 code=\(code) 高清除=\(min(highDatas.count, saved)) 低清补=\(saved - min(highDatas.count, saved))")
            }
        }

        let posterData = try await posterDataTask
        try Task.checkCancellation()
        if config.scrapePoster {
            if let posterData, writeJPEG(posterData, directory: directory, name: "\(code).jpg", maxEdge: Self.posterMaxEdge) {
                files.append(PeachArtifactFile(name: "\(code).jpg", path: directory.appendingPathComponent("\(code).jpg").path, kind: .poster))
            } else {
                missing.append("封面")
                PeachLog("封面产物落盘失败 code=\(code) 来源=\(posterSource.isEmpty ? "空" : String(posterSource.prefix(120)))")
            }
        }

        if config.scrapeSubtitle && ((UserDefaults.standard.object(forKey: "PeachSubtitleSearchEnabledKey") as? Bool) ?? true) {
            if let text = try await PeachSubtitleSearchService.shared.downloadChineseSubtitle(code: code), !text.isEmpty {
                let name = "\(code).zh.srt"
                let target = directory.appendingPathComponent(name)
                if (try? text.write(to: target, atomically: true, encoding: .utf8)) != nil {
                    files.append(PeachArtifactFile(name: name, path: target.path, kind: .subtitle))
                }
            }
        }

        PeachLog("刮削产物落盘 code=\(code) files=\(files.count) missing=\(missing.count) \(missing.joined(separator: "/"))")
        return PeachArtifactBundle(code: code, directoryPath: directory.path, files: files, createdAt: Date())
    }

    /// 统一校验当前产物配置下必须落盘的产物（NFO / 封面 / 剧照）；不完整必须抛错，不能标成已刮削。
    public func missingRequiredArtifactLabels(bundle: PeachArtifactBundle, config: PeachArtifactConfig) -> [String] {
        let kinds = Set(bundle.files.map(\.kind))
        var missing: [String] = []
        if config.scrapeNFO && !kinds.contains(.nfo) { missing.append("NFO") }
        if config.scrapePoster && !kinds.contains(.poster) { missing.append("封面") }
        if config.scrapeStill && !kinds.contains(.still) { missing.append("剧照") }
        return missing
    }

    private func posterDataIfNeeded(enabled: Bool, source: String) async throws -> Data? {
        try Task.checkCancellation()
        guard enabled else { return nil }
        return try await fetchImageData(source)
    }

    /// 115 远端命中时直接写出已下载的 NFO / 封面 / 剧照字节。
    public func writeRemoteArtifacts(
        code: String,
        nfoData: Data?,
        posterData: Data?,
        stillData: [Data],
        config: PeachArtifactConfig,
        createdAt: Date? = nil
    ) throws -> PeachArtifactBundle {
        let safe = safeCode(code)
        guard !safe.isEmpty else { throw PeachError.notFound("远端元数据缺少有效番号") }
        let directory = try ensureDirectory(forCode: safe)
        var files: [PeachArtifactFile] = []
        var missing: [String] = []

        if config.scrapeNFO {
            let name = "\(safe).nfo"
            let target = directory.appendingPathComponent(name)
            if let nfoData, !nfoData.isEmpty, (try? nfoData.write(to: target, options: .atomic)) != nil {
                files.append(PeachArtifactFile(name: name, path: target.path, kind: .nfo))
            } else {
                missing.append("NFO")
            }
        }

        if config.scrapePoster {
            let name = "\(safe).jpg"
            if let posterData, writeJPEG(posterData, directory: directory, name: name, maxEdge: Self.posterMaxEdge) {
                files.append(PeachArtifactFile(name: name, path: directory.appendingPathComponent(name).path, kind: .poster))
            } else {
                missing.append("封面")
            }
        }

        if config.scrapeStill {
            var saved = 0
            for data in stillData {
                if saved >= maxStills { break }
                guard stillMeetsQuality(data) else { continue }
                let name = "\(safe)-\(saved + 1).jpg"
                if writeJPEG(data, directory: directory, name: name) {
                    files.append(PeachArtifactFile(name: name, path: directory.appendingPathComponent(name).path, kind: .still))
                    saved += 1
                }
            }
            if saved == 0 { missing.append("剧照") }
        }

        if !missing.isEmpty { PeachLog("远端产物缺失 code=\(safe) missing=\(missing.joined(separator: "/"))") }
        return PeachArtifactBundle(code: safe, directoryPath: directory.path, files: files, createdAt: createdAt ?? Date())
    }

    // MARK: - 图片下载与解码

    public func referer(for url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        func belongs(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if belongs("javbus.com") { return "https://www.javbus.com/" }
        if belongs("jable.tv") { return "https://jable.tv/" }
        if belongs("123av.me") { return "https://123av.com/" }
        return "\(url.scheme ?? "https")://\(url.host ?? "")/"
    }

    private func downloadBatch(_ urls: [String]) async throws -> [Data?] {
        guard !urls.isEmpty else { return [] }
        return try await withThrowingTaskGroup(of: (Int, Data?).self, returning: [Data?].self) { group in
            for (index, urlString) in urls.enumerated() {
                group.addTask { [self] in
                    (index, try await fetchImageData(urlString))
                }
            }
            var results = [Data?](repeating: nil, count: urls.count)
            do {
                // 注意：绝不能把 TaskGroup 捕获进 withTaskCancellationHandler 的 onCancel 里调用 cancelAll()。
                // Swift 并发运行时的 TaskGroup 只能在所属 withTaskGroup 闭包栈帧内使用，跨栈帧调用会在
                // _swift_taskGroup_cancel_unlocked 空指针崩溃（已用 Linux Swift 复现 SIGSEGV，真机即点“停止”闪退）。
                // 父任务取消会自动取消结构化子任务；循环退出后由本闭包内统一 group.cancelAll()。
                for try await (index, data) in group where index >= 0 && index < results.count {
                    results[index] = data
                }
                if Task.isCancelled { group.cancelAll() }
            } catch {
                group.cancelAll()
                throw error
            }
            return results
        }
    }

    public func fetchImageData(_ urlString: String) async throws -> Data? {
        try Task.checkCancellation()
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        if url.isFileURL {
            try Task.checkCancellation()
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? UInt64, size > 0, size <= UInt64(fetchMaxBytes) else { return nil }
            return try? Data(contentsOf: url)
        }
        guard let host = url.host, !host.isEmpty else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: fetchTimeout)
        request.setValue("image/avif,image/webp,image/jpeg,image/png,*/*", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue(referer(for: url), forHTTPHeaderField: "Referer")
        var cookie = PeachHTTPClient.shared.cookieHeader(host: host)
        let lowerHost = host.lowercased()
        if lowerHost == "javbus.com" || lowerHost.hasSuffix(".javbus.com") {
            let base = "dv=1; existmag=all; age=verified"
            cookie = cookie.isEmpty ? base : "\(cookie); \(base)"
        }
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = fetchTimeout
        config.timeoutIntervalForResource = fetchTimeout + 2
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty, data.count <= fetchMaxBytes else { return nil }
            return data
        } catch let error as URLError where error.code == .cancelled {
            throw PeachError.cancelled
        } catch is CancellationError {
            throw PeachError.cancelled
        } catch {
            if Task.isCancelled { throw PeachError.cancelled }
            return nil
        }
    }

    private func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        defer { _ = source }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    public func stillMeetsQuality(_ data: Data) -> Bool {
        guard let size = pixelSize(data) else { return false }
        guard size.width >= minStillEdge, size.height >= 360 else { return false }
        return size.width * size.height >= minStillPixelArea
    }

    /// 低清兜底：JavBus 样本页常见 320×180 缩略图，低于原有 640×360 归档门槛，
    /// 但在没有高清剧照时仍应落盘，避免“候选 10 张、实际写入 0 张”导致整条刮削失败。
    private func stillFallbackAcceptable(_ data: Data) -> Bool {
        guard let size = pixelSize(data) else { return false }
        guard size.width >= 320, size.height >= 180 else { return false }
        return size.width * size.height >= 57_600
    }

    @discardableResult
    public func writeJPEG(_ data: Data, directory: URL, name: String, maxEdge: Int? = nil) -> Bool {
        guard !data.isEmpty, !name.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        defer { _ = source }
        let maxEdge = maxEdge ?? PeachMemoryGovernor.shared.snapshot.stillMaxEdge
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return false }
        defer { _ = thumbnail }
        let width = thumbnail.width
        let height = thumbnail.height
        PeachMemoryGovernor.shared.observeStillPixelWidth(width, height: height)
        let image = UIImage(cgImage: thumbnail)
        guard let jpeg = image.jpegData(compressionQuality: 0.92), !jpeg.isEmpty else { return false }
        let target = directory.appendingPathComponent(name)
        do { try jpeg.write(to: target, options: .atomic); return true } catch { return false }
    }
}

// MARK: - 可选字幕搜索（SubtitleCat，多语言文件名兜底；无命中不阻断入库）

public final class PeachSubtitleSearchService {
    public static let shared = PeachSubtitleSearchService()
    private init() {}

    private func fetch(_ request: URLRequest) async throws -> Data? {
        try Task.checkCancellation()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return data
        } catch let error as URLError where error.code == .cancelled {
            throw PeachError.cancelled
        } catch is CancellationError {
            throw PeachError.cancelled
        } catch {
            if Task.isCancelled { throw PeachError.cancelled }
            return nil
        }
    }

    public func downloadChineseSubtitle(code: String) async throws -> String? {
        try Task.checkCancellation()
        let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? code
        guard let searchURL = URL(string: "https://www.subtitlecat.com/index.php?search=\(encoded)") else { return nil }
        var request = URLRequest(url: searchURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue(PeachHTTPClient.desktopUA, forHTTPHeaderField: "User-Agent")
        guard let data = try await fetch(request),
              let html = String(data: data, encoding: .utf8) else { return nil }
        let rows = PeachText.allMatches("<a[^>]*href=\"([^\"]*subs/[^\"]*)\"[^>]*>([\\s\\S]*?)</a>", in: html, group: 0)
        var downloadPath = ""
        for row in rows {
            let href = PeachText.firstMatch("href=\"([^\"]+)\"", in: row)
            let text = PeachText.cleanHTMLText(row).lowercased()
            if text.contains("chinese") || text.contains("简体") || text.contains("繁体") || text.contains("zh") {
                downloadPath = href; break
            }
        }
        if downloadPath.isEmpty { downloadPath = PeachText.firstMatch("href=\"([^\"]*subs/[^\"]*)\"", in: rows.first ?? "") }
        guard !downloadPath.isEmpty, let pageURL = URL(string: downloadPath, relativeTo: searchURL)?.absoluteURL else { return nil }
        var pageRequest = URLRequest(url: pageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        pageRequest.setValue(PeachHTTPClient.desktopUA, forHTTPHeaderField: "User-Agent")
        guard let pageData = try await fetch(pageRequest),
              let pageHTML = String(data: pageData, encoding: .utf8) else { return nil }
        let srtPath = PeachText.firstMatch("href=\"([^\"]*(?:\\.srt|download[^\"]*))\"" , in: pageHTML)
        guard !srtPath.isEmpty, let srtURL = URL(string: srtPath, relativeTo: pageURL)?.absoluteURL else { return nil }
        var srtRequest = URLRequest(url: srtURL, timeoutInterval: 12)
        srtRequest.setValue(PeachHTTPClient.desktopUA, forHTTPHeaderField: "User-Agent")
        guard let srtData = try await fetch(srtRequest),
              let text = String(data: srtData, encoding: .utf8), text.contains("-->") else { return nil }
        return text
    }
}