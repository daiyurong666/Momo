import SwiftUI
import UIKit
import MOMDesign

// MARK: - 版本与更新模型

struct AppVersionInfo: Equatable {
    let version: String
    let build: Int
    let buildTimestamp: Date?
    let sourceHash: String

    /// 对外只显示版本号，不带括号与构建号。
    var display: String { version }

    static let current: AppVersionInfo = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let buildString = (info["CFBundleVersion"] as? String) ?? "0"
        let build = Int(buildString) ?? 0
        let timestampString = info["MOMBuildTimestamp"] as? String
        var timestamp = timestampString.flatMap(UpdateDateParser.parse)
        if timestamp == nil,
           let executableURL = Bundle.main.executableURL,
           let attributes = try? FileManager.default.attributesOfItem(atPath: executableURL.path),
           let modified = attributes[.modificationDate] as? Date {
            timestamp = modified
        }
        let sourceHash = (info["MOMSourceHash"] as? String) ?? ""
        return AppVersionInfo(
            version: version,
            build: build,
            buildTimestamp: timestamp,
            sourceHash: sourceHash
        )
    }()
}

struct AppUpdateInfo: Equatable {
    let version: String
    let build: Int
    let notes: String
    let downloadURL: URL?
    /// 可用 IPA 下载线路（首项为主线路，其余为同包镜像）；打开 LCSign 前并发测速选最快一条。
    let downloadCandidates: [URL]
    let releaseURL: URL?
    let publishedAt: Date?
    let sourceHash: String?
    let ipaSHA256: String?
    let isContentUpdate: Bool

    var displayVersion: String { version }
}

enum UpdateCheckState: Equatable {
    case idle
    case checking
    case upToDate
    case available(AppUpdateInfo)
    case failed(String)
}

// MARK: - LCSign loadcontroller:// 导入协议

enum LCSignImport {
    static let scheme = "loadcontroller"

    static func normalizedSHA256(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count == 64 else { return nil }
        let lower = raw.lowercased()
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")
        guard lower.unicodeScalars.allSatisfy({ hexDigits.contains($0) }) else { return nil }
        return lower
    }

    static func fileName(version: String, build: Int = 0, sourceHash: String? = nil) -> String {
        let raw = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._-")
        var cleaned = ""
        for scalar in raw.unicodeScalars {
            cleaned.append(allowed.contains(scalar) ? Character(scalar) : "-")
        }
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        var identity = trimmed.isEmpty ? "update" : trimmed
        if build > 0 { identity += "-b\(build)" }
        if let hash = normalizedSHA256(sourceHash) {
            identity += "-\(hash.prefix(12))"
        }
        return "MOM-\(identity).ipa"
    }

    /// loadcontroller://import?url=<http(s)>&name=<file.ipa>&sha256=<64hex>
    static func importURL(ipaURL: URL, version: String, build: Int = 0, sha256: String?) -> URL? {
        let schemeName = ipaURL.scheme?.lowercased() ?? ""
        guard schemeName == "http" || schemeName == "https" else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "import"
        var items = [URLQueryItem(name: "url", value: ipaURL.absoluteString)]
        items.append(URLQueryItem(name: "name", value: fileName(version: version, build: build, sourceHash: sha256)))
        if let hash = normalizedSHA256(sha256) {
            items.append(URLQueryItem(name: "sha256", value: hash))
        }
        components.queryItems = items
        return components.url
    }
}

// MARK: - 多线路并发测速（MOM 侧）

/// LCSign 的 loadcontroller://import 只接收单个 http(s) 地址，且由 LCSign 自己用系统 URLSession 下载。
/// MOM 无法让 LCSign 多连接并发，但可以在唤起 LCSign 前同时探测清单里的每条候选线路，
/// 按「读取 64KB 抽样耗时」选出当下最快的线路，再交给 LCSign 单连接下载。
enum UpdateRouteSelector {
    static let probeByteCount = 65_536
    static let probeTimeout: TimeInterval = 4

    struct Measurement: Sendable {
        let url: URL
        let bytesPerSecond: Double
        let elapsed: TimeInterval
    }

    /// 去重、并发测速并选最快线路；全部失败时回退第一条候选。
    static func chooseFastest(from candidates: [URL]) async -> URL? {
        var seen = Set<String>()
        var unique: [URL] = []
        for url in candidates {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            if seen.insert(url.absoluteString).inserted { unique.append(url) }
        }
        guard !unique.isEmpty else { return nil }
        guard unique.count > 1 else { return unique[0] }

        let measurements = await withTaskGroup(of: Measurement?.self) { group in
            for url in unique {
                group.addTask { await Self.probe(url) }
            }
            var results: [Measurement] = []
            for await measurement in group {
                if let measurement { results.append(measurement) }
            }
            return results
        }
        guard !measurements.isEmpty else { return unique[0] }
        let fastest = measurements.max { lhs, rhs in
            if abs(lhs.bytesPerSecond - rhs.bytesPerSecond) > 0.001 {
                return lhs.bytesPerSecond < rhs.bytesPerSecond
            }
            return lhs.elapsed > rhs.elapsed
        }
        return fastest?.url ?? unique[0]
    }

    private static func probe(_ url: URL) async -> Measurement? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = probeTimeout
        configuration.timeoutIntervalForResource = probeTimeout + 1
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = probeTimeout
        request.setValue("bytes=0-\(probeByteCount - 1)", forHTTPHeaderField: "Range")
        request.setValue("MOM-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let started = Date()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 || http.statusCode == 206 else { return nil }
            var received = 0
            for try await _ in bytes {
                received += 1
                if received >= probeByteCount { break }
                if received % 1024 == 0, Date().timeIntervalSince(started) >= probeTimeout { break }
            }
            guard received > 0 else { return nil }
            let elapsed = max(Date().timeIntervalSince(started), 0.001)
            return Measurement(url: url,
                               bytesPerSecond: Double(received) / elapsed,
                               elapsed: elapsed)
        } catch {
            return nil
        }
    }
}

// MARK: - GitHub Releases 检查器

@MainActor
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()

    @Published private(set) var state: UpdateCheckState = .idle

    private init() {}

    /// 每次打开「检查更新」页都强制联网刷新；不复用进程内的旧检查结果。
    func checkIfNeeded() async {
        await check()
    }

    func check() async {
        if case .checking = state { return }
        let local = AppVersionInfo.current
        state = .checking
        Diagnostics.log("[更新] 开始检查 local=\(local.display)(\(local.build)) hash=\(Self.shortHash(local.sourceHash)) fullHash=\(local.sourceHash.isEmpty ? "none" : local.sourceHash) repo=\(Self.repository)")
        do {
            let session = Self.makeSession()
            let remote = try await fetchRemote(session: session)
            let remoteVersionText = remote.manifest?.version ?? remote.release.tagName
            let remoteBuildValue = remote.manifest?.buildValue ?? 0
            let remoteHashText = remote.manifest?.sourceHash ?? ""
            Diagnostics.log("[更新] 远端 source=\(remote.manifest == nil ? "Release API" : "MOMUpdate.json") version=\(remoteVersionText) build=\(remoteBuildValue) hash=\(Self.shortHash(remoteHashText)) fullHash=\(remoteHashText.isEmpty ? "none" : remoteHashText)")
            let decision = Self.evaluate(local: local, remote: remote, now: Date())
            state = decision
            switch decision {
            case .upToDate:
                Diagnostics.log("[更新] 结果=已是最新版本 local=\(local.display)(\(local.build)) localHash=\(Self.shortHash(local.sourceHash)) remote=\(remoteVersionText) remoteBuild=\(remoteBuildValue) remoteHash=\(Self.shortHash(remoteHashText))")
            case .available(let info):
                let kind = info.isContentUpdate ? "发现同版本内容更新" : "发现新版本"
                Diagnostics.log("[更新] 结果=\(kind) local=\(local.display)(\(local.build)) localHash=\(Self.shortHash(local.sourceHash)) remote=\(info.version)(\(info.build)) remoteHash=\(Self.shortHash(info.sourceHash ?? ""))")
            case .failed(let message):
                Diagnostics.log("[更新] 结果=检查失败 error=\(message)")
            case .idle, .checking:
                break
            }
        } catch {
            let message = Self.userMessage(for: error)
            state = .failed(message)
            Diagnostics.log("[更新] 结果=检查失败 error=\(message)")
        }
    }

    private static func shortHash(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "none" }
        return String(trimmed.prefix(12))
    }

    private static func userMessage(for error: Error) -> String {
        if let e = error as? UpdateCheckError { return e.message }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "网络未连接，请联网后重试。"
            case NSURLErrorTimedOut: return "连接 GitHub 超时，请稍后重试。"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "无法连接 GitHub，请检查网络或代理。"
            default: return "网络请求失败（\(ns.localizedDescription)）。"
            }
        }
        return error.localizedDescription
    }

    // MARK: 网络

    /// 优先拉取仓库内 MOMUpdate.json：一次请求即可拿到同版本修复指纹与 IPA 直链，
    /// 不再先消耗一次 Releases API 配额；清单不可用时才回退 Releases API。
    private func fetchRemote(session: URLSession) async throws -> RemoteRelease {
        let repo = Self.repository
        if let manifest = await fetchRepoManifest(repo: repo, session: session) {
            return Self.releaseFromManifest(repo: repo, manifest: manifest)
        }
        Diagnostics.log("[更新] 仓库清单不可用，回退 GitHub Releases API")
        return try await fetchLatestRelease(session: session)
    }

    private func fetchLatestRelease(session: URLSession) async throws -> RemoteRelease {
        let repo = Self.repository
        guard let encodedRepo = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.github.com/repos/\(encodedRepo)/releases?per_page=10") else {
            throw UpdateCheckError("更新仓库配置无效：\(repo)")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 18
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MOM-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 {
                throw UpdateCheckError("GitHub 仓库 \(repo) 返回 404；请确认仓库已公开或检查当前网络代理。")
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                throw UpdateCheckError("GitHub API 访问受限（\(http.statusCode)），请稍后重试。")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw UpdateCheckError("GitHub 返回异常状态码 \(http.statusCode)。")
            }
        }
        let releases: [GitHubRelease]
        do {
            releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
        } catch {
            throw UpdateCheckError("GitHub Release 数据解析失败。")
        }
        let candidates = releases.filter { !($0.draft ?? false) }
        guard let chosen = candidates.first(where: { !($0.prerelease ?? false) }) ?? candidates.first else {
            throw UpdateCheckError("GitHub 尚未发布可用 Release，也未找到仓库内 MOMUpdate.json。")
        }

        let assets = chosen.assets ?? []
        let ipaAsset = assets
            .filter { $0.name.lowercased().hasSuffix(".ipa") }
            .sorted { ($0.updatedAtDate ?? .distantPast) > ($1.updatedAtDate ?? .distantPast) }
            .first
        let manifestAsset = assets.first {
            let lower = $0.name.lowercased()
            return lower == "momupdate.json" || lower == "update.json" || lower.hasSuffix("-update.json")
        }
        var manifest: GitHubManifest?
        if let manifestAsset, let manifestURL = URL(string: manifestAsset.browserDownloadURL) {
            manifest = await fetchManifest(url: manifestURL, session: session)
        }
        return RemoteRelease(release: chosen, ipaAsset: ipaAsset, manifest: manifest)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 18
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let proxy = UpdateProxyConfiguration.endpoint() {
            var dictionary: [AnyHashable: Any]
            if proxy.isSOCKS {
                dictionary = [
                    AnyHashable("SOCKSEnable"): 1,
                    AnyHashable("SOCKSProxy"): proxy.host,
                    AnyHashable("SOCKSPort"): proxy.port,
                ]
            } else {
                dictionary = [
                    AnyHashable("HTTPEnable"): 1,
                    AnyHashable("HTTPProxy"): proxy.host,
                    AnyHashable("HTTPPort"): proxy.port,
                    AnyHashable("HTTPSEnable"): 1,
                    AnyHashable("HTTPSProxy"): proxy.host,
                    AnyHashable("HTTPSPort"): proxy.port,
                ]
            }
            if let username = proxy.username, !username.isEmpty {
                dictionary[AnyHashable("ProxyUsername")] = username
                dictionary[AnyHashable("ProxyPassword")] = proxy.password ?? ""
            }
            configuration.connectionProxyDictionary = dictionary
        }
        return URLSession(configuration: configuration)
    }

    private func fetchManifest(url: URL, session: URLSession, timeout: TimeInterval = 6) async -> GitHubManifest? {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("MOM-iOS", forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        guard let (md, mr) = try? await session.data(for: req),
              let http = mr as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let manifest = try? JSONDecoder().decode(GitHubManifest.self, from: md),
              let version = manifest.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return manifest
    }

    /// 直连 raw 在部分地区会超时或命中 CDN 旧缓存；追加时间戳参数绕开缓存，
    /// 并按项目既定更新通道只使用 GitHub 与 gh-proxy / ghproxy / jsDelivr 镜像。
    private func manifestMirrorURLs(repo: String, branch: String, name: String, stamp: Int) -> [URL] {
        let raw = "https://raw.githubusercontent.com/\(repo)/\(branch)/\(name)"
        let candidates = [
            "\(raw)?momts=\(stamp)",
            "https://cdn.jsdelivr.net/gh/\(repo)@\(branch)/\(name)?momts=\(stamp)",
            "https://gh-proxy.com/\(raw)?momts=\(stamp)",
            "https://ghproxy.net/\(raw)?momts=\(stamp)"
        ]
        return candidates.compactMap { URL(string: $0) }
    }

    private func fetchRepoManifest(repo: String, session: URLSession) async -> GitHubManifest? {
        let names = ["MOMUpdate.json", "momupdate.json", "update.json"]
        // 正常路径只发 1 次 GitHub Contents API 请求；遇到 403/429 或网络错误不再重复枚举，
        // 直接尝试 raw.githubusercontent.com，避免一次检查发出十余次无效请求。
        apiLoop: for branch in ["main", "master"] {
            for name in names {
                guard let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let url = URL(string: "https://api.github.com/repos/\(repo)/contents/\(encodedName)?ref=\(branch)") else { continue }
                var req = URLRequest(url: url)
                req.timeoutInterval = 10
                req.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
                req.setValue("MOM-iOS", forHTTPHeaderField: "User-Agent")
                req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                guard let (md, mr) = try? await session.data(for: req),
                      let http = mr as? HTTPURLResponse else {
                    Diagnostics.log("[更新] GitHub Contents API 网络不可达，尝试 raw 清单")
                    break apiLoop
                }
                if http.statusCode == 403 || http.statusCode == 429 {
                    Diagnostics.log("[更新] GitHub Contents API 受限 status=\(http.statusCode)，尝试 raw 清单")
                    break apiLoop
                }
                if http.statusCode == 404 { continue }
                guard (200..<300).contains(http.statusCode),
                      let manifest = try? JSONDecoder().decode(GitHubManifest.self, from: md),
                      let version = manifest.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    break apiLoop
                }
                Diagnostics.log("[更新] 仓库清单命中 api branch=\(branch) file=\(name) version=\(version) build=\(manifest.buildValue.map { String($0) } ?? "-") hash=\(Self.shortHash(manifest.sourceHash ?? ""))")
                return manifest
            }
        }
        let stamp = Int(Date().timeIntervalSince1970)
        for branch in ["main", "master"] {
            for url in manifestMirrorURLs(repo: repo, branch: branch, name: "MOMUpdate.json", stamp: stamp) {
                if let manifest = await fetchManifest(url: url, session: session) {
                    Diagnostics.log("[更新] 仓库清单命中镜像 host=\(url.host ?? "-") branch=\(branch) version=\(manifest.version ?? "") build=\(manifest.buildValue.map { String($0) } ?? "-") hash=\(Self.shortHash(manifest.sourceHash ?? ""))")
                    return manifest
                }
            }
        }
        return nil
    }

    private static func releaseFromManifest(repo: String, manifest: GitHubManifest) -> RemoteRelease {
        let version = manifest.version ?? "0.0.0"
        let tag = "v\(version)"
        let release = GitHubRelease(
            tagName: tag,
            name: "MOM \(version)",
            body: manifest.notes,
            htmlURL: "https://github.com/\(repo)/releases/tag/\(tag)",
            publishedAt: manifest.updatedAt ?? manifest.publishedAt,
            updatedAt: manifest.updatedAt ?? manifest.publishedAt,
            draft: false,
            prerelease: false,
            assets: []
        )
        return RemoteRelease(release: release, ipaAsset: nil, manifest: manifest)
    }

    private static var repository: String {
        let override = UserDefaults.standard.string(forKey: "MOMUpdateRepositoryOverride")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let configured = override.flatMap { $0.isEmpty ? nil : $0 }
            ?? (Bundle.main.object(forInfoDictionaryKey: "MOMUpdateRepository") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = (configured?.isEmpty == false) ? configured! : "daiyurong666/Momo"
        return repo.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: 版本比较（纯函数，便于测试）

    static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv ? 1 : -1 }
        }
        return 0
    }

    static func evaluate(local: AppVersionInfo, remote: RemoteRelease, now: Date = Date()) -> UpdateCheckState {
        let manifest = remote.manifest
        let versionCandidate = manifest?.version
            ?? extractVersion(from: remote.release.tagName)
            ?? extractVersion(from: remote.release.name ?? "")
            ?? extractVersion(from: remote.release.body ?? "")
        guard let remoteVersion = versionCandidate, !remoteVersion.isEmpty else {
            return .failed("GitHub Release 未包含可识别的版本号。")
        }
        let remoteBuild = manifest?.buildValue
            ?? extractBuild(from: remote.release.body ?? "")
            ?? extractBuild(from: remote.ipaAsset?.name ?? "")
            ?? 0
        let releaseDate = remote.release.publishedAtDate
        let releaseUpdatedDate = remote.release.updatedAtDate
        let assetDate = [remote.ipaAsset?.updatedAtDate, remote.ipaAsset?.createdAtDate].compactMap { $0 }.max()
        let manifestDate = [manifest?.publishedAtDate, manifest?.updatedAtDate].compactMap { $0 }.max()
        let remoteDate = [releaseDate, releaseUpdatedDate, assetDate, manifestDate].compactMap { $0 }.max()
        let rawNotes = (manifest?.notes?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (remote.release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 检查更新只展示目标版本自己的内容，历史版本段落和同版本累积条目都不带到界面。
        let notes = ReleaseNotesFilter.notesOnlyForVersion(rawNotes, version: remoteVersion)
        let downloadString = manifest?.ipaURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryIPAURL = (downloadString?.isEmpty == false ? URL(string: downloadString!) : nil)
            ?? remote.ipaAsset.flatMap { URL(string: $0.browserDownloadURL) }
        let downloadURL = primaryIPAURL ?? URL(string: remote.release.htmlURL)
        let releaseURL = URL(string: remote.release.htmlURL)
        let ipaSHA256 = manifest?.ipaSHA256Value

        var seenCandidates = Set<String>()
        var downloadCandidates: [URL] = []
        func appendCandidate(_ url: URL?) {
            guard let url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return }
            if seenCandidates.insert(url.absoluteString).inserted {
                downloadCandidates.append(url)
            }
        }
        appendCandidate(primaryIPAURL)
        for raw in manifest?.ipaURLs ?? [] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            appendCandidate(URL(string: trimmed))
        }

        func makeInfo(sourceHash: String?, contentUpdate: Bool) -> AppUpdateInfo {
            AppUpdateInfo(
                version: remoteVersion,
                build: remoteBuild,
                notes: notes,
                downloadURL: downloadURL,
                downloadCandidates: downloadCandidates,
                releaseURL: releaseURL,
                publishedAt: remoteDate,
                sourceHash: sourceHash,
                ipaSHA256: ipaSHA256,
                isContentUpdate: contentUpdate
            )
        }

        let versionOrder = compareVersions(remoteVersion, local.version)
        if versionOrder < 0 {
            return .upToDate
        }
        if versionOrder > 0 {
            return .available(makeInfo(sourceHash: manifest?.sourceHash, contentUpdate: false))
        }

        // 版本号相同：先比内部构建号，再看内容指纹/发布时间（覆盖不滚版本号的修复包）。
        if remoteBuild > local.build {
            return .available(makeInfo(sourceHash: manifest?.sourceHash, contentUpdate: false))
        }
        if remoteBuild > 0, remoteBuild < local.build {
            return .upToDate
        }

        let manifestHash = manifest?.sourceHash?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let manifestHash, !manifestHash.isEmpty, !local.sourceHash.isEmpty {
            // 双方都有源码指纹时以指纹为最终裁决：一致即已是最新，不受发布时间影响；
            // 指纹不同即为“未滚版本号的修复包”。只有指纹缺失时才退回发布时间判断。
            if manifestHash == local.sourceHash { return .upToDate }
            return .available(makeInfo(sourceHash: manifestHash, contentUpdate: true))
        }
        if let remoteDate, let localDate = local.buildTimestamp,
           remoteDate.timeIntervalSince(localDate) > 60 {
            return .available(makeInfo(sourceHash: manifest?.sourceHash, contentUpdate: true))
        }
        return .upToDate
    }

    static func extractVersion(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"v?(\d+(?:\.\d+){1,3})"#) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    static func extractBuild(from text: String) -> Int? {
        let patterns = [
            #"(?i)(?:build|构建号|内部构建|构建)\s*[:：#]?\s*(\d+)"#,
            #"(?i)build[-_.]?(\d+)"#,
            #"\((\d+)\)"#
        ]
        let ns = text as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges > 1 {
                let value = ns.substring(with: match.range(at: 1))
                if let number = Int(value), number > 0 { return number }
            }
        }
        return nil
    }
}

// MARK: - 检查更新代理配置（与项目 http-proxies.json / MOM_HTTP_PROXIES 对齐）

private enum UpdateProxyConfiguration {
    struct Endpoint {
        let host: String
        let port: Int
        let isSOCKS: Bool
        let username: String?
        let password: String?
    }

    static func endpoint() -> Endpoint? {
        for raw in configuredStrings() {
            var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty else { continue }
            if !input.contains("://") { input = "http://" + input }
            guard let components = URLComponents(string: input), let host = components.host, !host.isEmpty else { continue }
            let scheme = (components.scheme ?? "http").lowercased()
            guard scheme == "http" || scheme == "https" || scheme == "socks5" || scheme == "socks5h" || scheme == "socks" else { continue }
            let port = components.port ?? (scheme == "https" ? 443 : (scheme.hasPrefix("socks") ? 1080 : 80))
            guard port > 0, port <= 65535 else { continue }
            return Endpoint(
                host: host.lowercased(),
                port: port,
                isSOCKS: scheme.hasPrefix("socks"),
                username: components.user?.removingPercentEncoding,
                password: components.password?.removingPercentEncoding
            )
        }
        return nil
    }

    private static func configuredStrings() -> [String] {
        if let raw = ProcessInfo.processInfo.environment["MOM_HTTP_PROXIES"], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }).map(String.init)
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return [] }
        let url = support.appendingPathComponent("MOM/http-proxies.json")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        if let array = try? JSONDecoder().decode([String].self, from: data) { return array }
        if let object = try? JSONDecoder().decode([String: [String]].self, from: data) { return object["proxies"] ?? [] }
        return []
    }
}

// MARK: - 解码与错误类型

enum UpdateCheckError: Error {
    case message(String)
    init(_ message: String) { self = .message(message) }
    var message: String {
        switch self { case .message(let text): return text }
    }
}

enum UpdateDateParser {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ text: String) -> Date? {
        fractional.date(from: text) ?? plain.date(from: text)
    }
}

struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: String
    let size: Int64?
    let updatedAt: String?
    let createdAt: String?
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name, size, digest
        case browserDownloadURL = "browser_download_url"
        case updatedAt = "updated_at"
        case createdAt = "created_at"
    }

    var updatedAtDate: Date? { updatedAt.flatMap(UpdateDateParser.parse) }
    var createdAtDate: Date? { createdAt.flatMap(UpdateDateParser.parse) }
}

struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String
    let publishedAt: String?
    let updatedAt: String?
    let draft: Bool?
    let prerelease: Bool?
    let assets: [GitHubAsset]?

    enum CodingKeys: String, CodingKey {
        case name, body, draft, prerelease, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case updatedAt = "updated_at"
    }

    var publishedAtDate: Date? { publishedAt.flatMap(UpdateDateParser.parse) }
    var updatedAtDate: Date? { updatedAt.flatMap(UpdateDateParser.parse) }
}

struct FlexibleBuild: Decodable {
    let value: Int
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = int
        } else if let string = try? container.decode(String.self), let int = Int(string) {
            value = int
        } else {
            value = 0
        }
    }
}

struct GitHubManifest: Decodable {
    let version: String?
    let build: FlexibleBuild?
    let sourceHash: String?
    let ipaSHA256: String?
    let notes: String?
    let ipaURL: String?
    let ipaURLs: [String]?
    let publishedAt: String?
    let updatedAt: String?

    var buildValue: Int? {
        guard let value = build?.value, value > 0 else { return nil }
        return value
    }
    var ipaSHA256Value: String? { LCSignImport.normalizedSHA256(ipaSHA256) }
    var publishedAtDate: Date? { publishedAt.flatMap(UpdateDateParser.parse) }
    var updatedAtDate: Date? { updatedAt.flatMap(UpdateDateParser.parse) }

    enum CodingKeys: String, CodingKey {
        case version, build, notes
        case sourceHash = "source_hash"
        case ipaSHA256 = "ipa_sha256"
        case ipaURL = "ipa_url"
        case ipaURLs = "ipa_urls"
        case publishedAt = "published_at"
        case updatedAt = "updated_at"
    }
}

struct RemoteRelease {
    let release: GitHubRelease
    let ipaAsset: GitHubAsset?
    let manifest: GitHubManifest?
}

// MARK: - 检查更新半屏 UI

struct UpdateCheckSheet: View {
    @StateObject private var center = UpdateCenter.shared
    @Environment(\.openURL) private var openURL
    @State private var alertMessage: String?
    @State private var pendingFallbackURL: URL?
    @State private var selectingRoute = false

    private var currentBuildIdentity: String {
        let current = AppVersionInfo.current
        let hash = current.sourceHash.isEmpty ? "未注入" : String(current.sourceHash.prefix(12))
        return "构建 \(current.build) · 内容指纹 \(hash)"
    }

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            Text("当前版本")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(TextColor.secondary)
                            Text(AppVersionInfo.current.display)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.primary)
                            Text(currentBuildIdentity)
                                .font(.caption2)
                                .foregroundStyle(TextColor.secondary)
                            stateContent
                        }
                    }

                    if case .available(let info) = center.state {
                        VStack(spacing: Space.sm) {
                            Button {
                                Task { await openInLCSign(info) }
                            } label: {
                                if selectingRoute {
                                    HStack(spacing: Space.xs) {
                                        ProgressView()
                                        Text("正在选择最快下载线路…")
                                    }
                                } else {
                                    Label("通过 LCSign 安装更新", systemImage: "arrow.down.app")
                                }
                            }
                            .buttonStyle(NativeLiquidGlassButtonStyle(.prominent))
                            .disabled(info.downloadCandidates.isEmpty || selectingRoute)

                            Text(info.downloadCandidates.count > 1
                                 ? "将先并发测速，自动选择最快线路交给 LCSign 下载 IPA；签名与安装由 LCSign 完成。"
                                 : "LCSign 将下载 IPA 并导入「项目」，签名与安装由 LCSign 完成。")
                                .font(.caption2)
                                .foregroundStyle(TextColor.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, alignment: .center)

                            Button {
                                if let url = info.releaseURL { openURL(url) }
                            } label: {
                                Label("前往 GitHub 查看发布", systemImage: "link")
                            }
                            .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                            .disabled(info.releaseURL == nil)

                            if let downloadURL = info.downloadURL {
                                Button {
                                    openURL(downloadURL)
                                } label: {
                                    Label("在浏览器中打开 IPA 下载页", systemImage: "safari")
                                }
                                .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                            }

                            Button {
                                Task { await center.check() }
                            } label: {
                                Label("重新检查", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                        }
                    } else {
                        Button {
                            Task { await center.check() }
                        } label: {
                            Label("重新检查", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                        .disabled(center.state == .checking)
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .task { await center.check() }
        .alert("无法通过 LCSign 安装", isPresented: Binding(
            get: { alertMessage != nil },
            set: { newValue in
                if !newValue {
                    alertMessage = nil
                    pendingFallbackURL = nil
                }
            }
        )) {
            if let fallback = pendingFallbackURL {
                Button("在浏览器中下载") {
                    openURL(fallback)
                    alertMessage = nil
                    pendingFallbackURL = nil
                }
            }
            Button("取消", role: .cancel) {
                alertMessage = nil
                pendingFallbackURL = nil
            }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    @MainActor
    private func openInLCSign(_ info: AppUpdateInfo) async {
        let candidates = info.downloadCandidates
        guard !candidates.isEmpty else {
            alertMessage = "当前更新清单未提供可用的 HTTP(S) 更新包地址。"
            pendingFallbackURL = nil
            return
        }
        selectingRoute = true
        let ipaURL: URL
        if candidates.count > 1 {
            let started = Date()
            ipaURL = await UpdateRouteSelector.chooseFastest(from: candidates) ?? candidates[0]
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            Diagnostics.log("[更新] LCSign 线路测速 host=\(ipaURL.host ?? "-") 候选=\(candidates.count) 耗时=\(elapsed)ms")
        } else {
            ipaURL = candidates[0]
        }
        selectingRoute = false
        guard let scheme = ipaURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            alertMessage = "当前更新清单未提供可用的 HTTP(S) 更新包地址。"
            pendingFallbackURL = nil
            return
        }
        guard let lcsignURL = LCSignImport.importURL(ipaURL: ipaURL, version: info.version, build: info.build, sha256: info.ipaSHA256) else {
            alertMessage = "生成 LCSign 导入链接失败，请改用浏览器下载。"
            pendingFallbackURL = ipaURL
            return
        }
        guard UIApplication.shared.canOpenURL(lcsignURL) else {
            alertMessage = "未检测到 LCSign。请先安装 LCSign，或在浏览器中打开下载页。"
            pendingFallbackURL = ipaURL
            return
        }
        UIApplication.shared.open(lcsignURL, options: [:]) { accepted in
            guard !accepted else { return }
            DispatchQueue.main.async {
                alertMessage = "未能唤起 LCSign，请确认已安装并允许打开外部应用。"
                pendingFallbackURL = ipaURL
            }
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch center.state {
        case .idle, .checking:
            HStack(spacing: Space.sm) {
                ProgressView()
                Text("正在连接 GitHub 检查更新…")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
            }
        case .upToDate:
            HStack(alignment: .top, spacing: Space.sm) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(StateColor.success)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已是最新版本")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("GitHub 最新发布与当前版本一致。")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                }
            }
        case .available(let info):
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .top, spacing: Space.sm) {
                    Image(systemName: info.isContentUpdate ? "wrench.and.screwdriver.fill" : "arrow.up.circle.fill")
                        .foregroundStyle(StateColor.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.isContentUpdate ? "发现同版本内容更新" : "发现新版本")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(info.isContentUpdate
                             ? "版本号仍为 \(info.displayVersion)，GitHub 发布包含新增内容或 Bug 修复。"
                             : "最新版本 \(info.displayVersion)")
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                    }
                }
                if !info.notes.isEmpty {
                    Text(info.notes)
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(Space.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        case .failed(let message):
            HStack(alignment: .top, spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(StateColor.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("检查失败")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}