import Foundation
import Combine

public struct PeachActressWork: Identifiable, Hashable, Sendable {
    public var id: String { code + "|" + detailURL }
    public var code: String
    public var title: String
    public var detailURL: String
    public var coverURL: String

    public init(code: String, title: String = "", detailURL: String = "", coverURL: String = "") {
        self.code = code
        self.title = title
        self.detailURL = detailURL
        self.coverURL = coverURL
    }
}

/// 女优资料库（对齐 5.1 PeachActressService）：本地资料持久化、人物汇补全、头像库联动、别名账本与作品检索。
public final class PeachActressService: ObservableObject {
    public static let shared = PeachActressService()

    @Published public private(set) var savedProfiles: [PeachActressProfile] = []

    private let lock = PeachLock()
    private var cache: [String: PeachActressProfile] = [:]
    private let libraryURL: URL

    private init() {
        libraryURL = PeachPaths.supportFile("PeachActressLibrary.json")
        if let loaded = PeachJSON.load([PeachActressProfile].self, from: libraryURL) {
            for profile in loaded {
                let key = profile.slug.isEmpty ? (PeachPerformerRules.identityKey(profile.name) ?? profile.name) : profile.slug
                cache[key] = profile
                if profile.saved { savedProfiles.append(profile) }
            }
        }
    }

    private func key(for profile: PeachActressProfile) -> String {
        profile.slug.isEmpty ? (PeachPerformerRules.identityKey(profile.name) ?? profile.name) : profile.slug
    }

    private func persist() {
        lock.lock()
        let all = Array(cache.values).filter { $0.saved || !$0.name.isEmpty }
        lock.unlock()
        PeachJSON.save(all, to: libraryURL)
    }

    public func library() -> [PeachActressProfile] {
        lock.lock(); defer { lock.unlock() }
        return cache.values.filter { $0.saved }.sorted { $0.name < $1.name }
    }

    public func cachedProfile(for name: String) -> PeachActressProfile? {
        guard let idKey = PeachPerformerRules.identityKey(name) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let exact = cache.values.first(where: { $0.slug == idKey || PeachPerformerRules.identityKey($0.name) == idKey || $0.aliases.contains(where: { PeachPerformerRules.identityKey($0) == idKey }) }) {
            return exact
        }
        return nil
    }

    public func lookup(name rawName: String, forceRefresh: Bool = false) async -> PeachActressProfile? {
        let name = PeachPerformerRules.trimmedName(rawName) ?? rawName
        guard !name.isEmpty else { return nil }
        if !forceRefresh, let cached = cachedProfile(for: name), !cached.avatarURL.isEmpty, !cached.birthday.isEmpty {
            return cached
        }
        let existing = cachedProfile(for: name)
        var remote = cachedProfile(for: name)
        if let renwuhb = await PeachRenwuhbService.shared.profile(forName: name) {
            if remote == nil { remote = renwuhb } else {
                if remote?.avatarURL.isEmpty == true { remote?.avatarURL = renwuhb.avatarURL }
                if remote?.birthday.isEmpty == true { remote?.birthday = renwuhb.birthday }
                if remote?.height.isEmpty == true { remote?.height = renwuhb.height }
                if remote?.measurements.isEmpty == true { remote?.measurements = renwuhb.measurements }
                if remote?.bio.isEmpty == true { remote?.bio = renwuhb.bio }
                if remote?.slug.isEmpty == true { remote?.slug = renwuhb.slug }
                for alias in renwuhb.aliases where !(remote?.aliases.contains(alias) ?? false) { remote?.aliases.append(alias) }
            }
        }
        var profile = remote ?? existing ?? PeachActressProfile(slug: PeachPerformerRules.identityKey(name) ?? "", name: name, aliases: [])
        if profile.source.isEmpty { profile.source = "renwuhb" }
        let avatars = await PeachPerformerAvatarService.shared.avatars(for: [name] + profile.aliases)
        if let avatar = avatars[name] ?? profile.aliases.compactMap({ avatars[$0] }).first, !avatar.isEmpty {
            if profile.customAvatarPath.isEmpty { profile.avatarURL = avatar }
        }
        if let existing, existing.saved {
            profile.saved = true
            profile.customAvatarPath = existing.customAvatarPath
            if !existing.customAvatarPath.isEmpty { profile.avatarURL = URL(fileURLWithPath: existing.customAvatarPath).absoluteString }
        }
        profile.updatedAt = Date()
        let id = key(for: profile)
        lock.lock(); cache[id] = profile; lock.unlock()
        persist()
        await MainActor.run { self.refreshPublished() }
        return profile
    }

    private func refreshPublished() {
        lock.lock()
        let saved = cache.values.filter { $0.saved }.sorted { $0.name < $1.name }
        lock.unlock()
        savedProfiles = saved
    }

    public func save(_ profile: PeachActressProfile) {
        var item = profile
        item.saved = true
        item.updatedAt = Date()
        let id = key(for: item)
        lock.lock(); cache[id] = item; lock.unlock()
        persist()
        if Thread.isMainThread { refreshPublished() } else { DispatchQueue.main.async { self.refreshPublished() } }
    }

    public func toggleSaved(_ profile: PeachActressProfile) {
        if profile.saved { remove(profile) } else { save(profile) }
    }

    public func remove(_ profile: PeachActressProfile) {
        let id = key(for: profile)
        lock.lock()
        if var item = cache[id] { item.saved = false; cache[id] = item }
        lock.unlock()
        persist()
        if Thread.isMainThread { refreshPublished() } else { DispatchQueue.main.async { self.refreshPublished() } }
    }

    public func searchLibrary(_ keyword: String) -> [PeachActressProfile] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.lock(); defer { lock.unlock() }
        let all = cache.values
        guard !q.isEmpty else { return all.filter { $0.saved }.sorted { $0.name < $1.name } }
        return all.filter { $0.searchableText.contains(q) }.sorted { ($0.saved ? 0 : 1, $0.name) < ($1.saved ? 0 : 1, $1.name) }
    }

    /// 为一批演员名补全头像 URL（供刮削入库后回填）。
    /// 刮削热路径只同步读取本地头像目录缓存：零网络、零重解析；缓存冷时由头像库在后台轻量补拉，
    /// 绝不阻塞刮削结果落盘。详情页按需调用 profile(forName:) 即可补齐头像资料。
    public func resolveActorAvatars(names: [String]) -> [String: String] {
        guard !names.isEmpty else { return [:] }
        return PeachPerformerAvatarService.shared.cachedAvatars(for: names)
    }

    /// 通过 JavBus 搜索女优作品（对齐 5.1 worksForActress 的轻量版）。
    public func works(for rawName: String) async -> [PeachActressWork] {
        let name = PeachPerformerRules.trimmedName(rawName) ?? rawName
        guard !name.isEmpty else { return [] }
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let url = "https://www.javbus.com/search/\(encoded)/"
        guard let response = try? await PeachHTTPClient.shared.fetch(urlString: url, headers: ["Cookie": "existmag=all; age=verified"], timeout: 15), response.statusCode == 200 else { return [] }
        let html = response.text
        var works: [PeachActressWork] = []
        if let regex = try? NSRegularExpression(pattern: "<a[^>]+class=\"movie-box\"[^>]+href=\"([^\"]+)\"[^>]*>([\\s\\S]*?)</a>", options: [.caseInsensitive]) {
            let ns = html as NSString
            for match in regex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges >= 3 {
                let href = ns.substring(with: match.range(at: 1))
                let block = ns.substring(with: match.range(at: 2))
                let code = PeachText.firstMatch("<date>([^<]+)</date>", in: block).trimmingCharacters(in: .whitespacesAndNewlines)
                let title = PeachText.firstMatch("title=\"([^\"]+)\"", in: block)
                let cover = PeachText.firstMatch("<img[^>]+src=\"([^\"]+)\"", in: block)
                guard !code.isEmpty else { continue }
                works.append(PeachActressWork(code: code, title: title, detailURL: href, coverURL: cover))
                if works.count >= 40 { break }
            }
        }
        return works
    }

    // MARK: - 别名账本桥接

    public func mergeAlias(_ from: String, into to: String) {
        guard let a = PeachPerformerRules.identityKey(from), let b = PeachPerformerRules.identityKey(to) else { return }
        PeachPerformerAliasLedger.shared.mergeKey(a, intoKey: b)
    }

    public func unmergeAlias(_ from: String) {
        guard let a = PeachPerformerRules.identityKey(from) else { return }
        PeachPerformerAliasLedger.shared.unmergeKey(a)
    }

    public func setDisplayName(_ name: String?, for alias: String) {
        guard let key = PeachPerformerRules.identityKey(alias) else { return }
        PeachPerformerAliasLedger.shared.setPreferredDisplayName(name, forKey: key)
    }
}