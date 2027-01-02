import Foundation
import Combine
import MOMDesign
import MOMSecurity

/// hub 独立仓库：只接受 JSON 格式订阅包，索引与原始包落在独立目录。
/// 与 `MOMHuangguo` 模块及其图片、网关、收藏、历史状态完全隔离。
///
/// 0.6.5 起记录每个已导入订阅在源广场的目录身份与上次同步的远端更新时间，
/// 用于在 App 运行期间实时发现源广场更新、自动重新下载并标记“已更新”。
/// “已更新”标记仅保存在内存中的 `sessionUpdatedIDs`，下次冷启动自动清空。
@MainActor
public final class HubStore: ObservableObject {
    public static let shared = HubStore()

    /// 覆盖安装后重新校验已导入源使用的命名空间键（按 CFBundleVersion / MOMSourceHash 递增）。
    private static let verifiedNamespaceKey = "mom.hub.verifiedNamespace.v1"

    @Published public private(set) var packages: [ImportedSubscription] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var lastError: String?
    /// 覆盖安装后首次启动时的校验结果提示（损坏备份 / 重新解析说明），用户可关闭。
    @Published public private(set) var upgradeNotice: String?
    /// 本次 App 运行期间被源广场更新过的订阅 id；冷启动后为空。
    @Published public private(set) var sessionUpdatedIDs: Set<String> = []
    /// 正在从源广场同步更新的订阅 id（供 UI 显示进度）。
    @Published public private(set) var syncingCatalogIDs: Set<String> = []
    /// 最近一次拿到源广场目录的时间。
    @Published public private(set) var lastCatalogRefresh: Date?

    private let fileManager = FileManager.default
    private let directory: URL
    private let indexURL: URL
    private let catalogLinksURL: URL
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    private struct CatalogLink: Codable, Equatable {
        var sourceID: String
        var manifestID: String?
        var remoteUpdatedAt: Date?
        var syncedVersion: String?
    }

    private var catalogLinks: [String: CatalogLink] = [:]
    private var indexRecoveryMessage: String?

    public init(directory: URL? = nil) {
        let base = directory ?? Self.defaultDirectory()
        self.directory = base
        self.indexURL = base.appendingPathComponent("index.json")
        self.catalogLinksURL = base.appendingPathComponent("catalog-links.json")
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        createDirectoryIfNeeded()
        migrateLegacyIfNeeded()
        migratePlaintextVaultFilesIfNeeded()
        loadIndex()
        loadCatalogLinks()
        reconcileInstalledSourcesAfterUpgradeIfNeeded()
    }

    // MARK: - 查询

    public func hasPackage(id: String) -> Bool {
        packages.contains { $0.id == id }
    }

    public func package(id: String) -> ImportedSubscription? {
        packages.first { $0.id == id }
    }

    public func isSessionUpdated(id: String) -> Bool {
        sessionUpdatedIDs.contains(id)
    }

    public func isSyncingCatalog(id: String) -> Bool {
        syncingCatalogIDs.contains(id)
    }

    /// 供界面按源广场条目匹配本地已导入订阅（slug / manifestID / 包 id / 源名回退）。
    public func importedPackageID(matching source: HubSource) -> String? {
        linkedPackageID(for: source)
    }

    public func rawPackageData(id: String) throws -> Data {
        guard let item = package(id: id) else { throw SubscriptionError.notImported(id) }
        let url = directory.appendingPathComponent(item.packageFileName)
        guard let data = readVaultData(at: url) else { throw SubscriptionError.notImported(id) }
        return data
    }

    public func decodedPackage(id: String) throws -> SubscriptionPackage {
        let data = try rawPackageData(id: id)
        return try decodePackage(data)
    }

    public func shareFileURL(id: String) throws -> URL {
        guard let item = package(id: id) else { throw SubscriptionError.notImported(id) }
        let data = try rawPackageData(id: id)
        let target = fileManager.temporaryDirectory.appendingPathComponent("\(item.id).json")
        try? fileManager.removeItem(at: target)
        try data.write(to: target, options: [.atomic, .completeFileProtection])
        return target
    }

    // MARK: - 格式检测（JSON 由 hub 处理，其他格式交给未来独立模块）

    public static func detectFormat(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        var text = String(data: data, encoding: .utf8) ?? ""
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if object["proxies"] != nil || object["proxy-providers"] != nil { return "Clash YAML/JSON 代理订阅" }
                if object["outbounds"] != nil { return "V2Ray 代理配置" }
            }
            return HubModuleInfo.format
        }
        if trimmed.contains("proxies:") || trimmed.contains("proxy-groups:") || trimmed.contains("mixed-port:") {
            return "Clash YAML"
        }
        if trimmed.hasPrefix("ss://") || trimmed.hasPrefix("vmess://") || trimmed.hasPrefix("vless://") || trimmed.hasPrefix("trojan://") {
            return "代理节点 URI 列表"
        }
        if let decoded = Data(base64Encoded: trimmed.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")),
           let plain = String(data: decoded, encoding: .utf8),
           plain.contains("ss://") || plain.contains("vmess://") || plain.contains("vless://") || plain.contains("trojan://") {
            return "Base64 代理节点订阅"
        }
        return nil
    }

    // MARK: - 导入

    @discardableResult
    public func importData(
        _ data: Data,
        sourceHint: String = "",
        catalogSource: HubSource? = nil,
        markSessionUpdated: Bool = false
    ) throws -> ImportedSubscription {
        let package = try decodePackage(data)
        let item = makeImported(package)
        try persist(data, item: item, package: package)
        if let catalogSource {
            catalogLinks[item.id] = CatalogLink(
                sourceID: catalogSource.id,
                manifestID: catalogSource.manifestID,
                remoteUpdatedAt: catalogSource.updatedAt,
                syncedVersion: item.version
            )
            saveCatalogLinks()
        }
        if markSessionUpdated {
            sessionUpdatedIDs.insert(item.id)
        } else {
            sessionUpdatedIDs.remove(item.id)
        }
        lastError = nil
        return item
    }

    @discardableResult
    public func importFile(at url: URL) throws -> ImportedSubscription {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try importData(data, sourceHint: url.lastPathComponent)
    }

    @discardableResult
    public func importURL(_ url: URL) async throws -> ImportedSubscription {
        isLoading = true
        defer { isLoading = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 25
            request.setValue("MOM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw SubscriptionError.network("HTTP \(http.statusCode)，订阅地址拒绝访问")
                }
                guard (200...299).contains(http.statusCode) else {
                    throw SubscriptionError.network("HTTP \(http.statusCode)")
                }
            }
            return try importData(data, sourceHint: url.absoluteString)
        } catch let error as SubscriptionError {
            lastError = error.localizedDescription
            throw error
        } catch {
            lastError = error.localizedDescription
            throw SubscriptionError.network(error.localizedDescription)
        }
    }

    public func delete(id: String) {
        guard let item = package(id: id) else { return }
        let file = directory.appendingPathComponent(item.packageFileName)
        try? fileManager.removeItem(at: file)
        packages.removeAll { $0.id == id }
        catalogLinks.removeValue(forKey: id)
        sessionUpdatedIDs.remove(id)
        syncingCatalogIDs.remove(id)
        saveCatalogLinks()
        saveIndex()
    }

    public func clearError() {
        lastError = nil
    }

    public func dismissUpgradeNotice() {
        upgradeNotice = nil
        indexRecoveryMessage = nil
    }

    // MARK: - 源广场实时更新

    /// 用最新的源广场目录做一次同步：
    /// 1. 为历史已导入订阅补记目录身份（slug / manifestID / 远端更新时间）；
    /// 2. 远端更新时间或版本比本地新时下载新包、覆盖本地订阅并标记本次会话“已更新”。
    /// 已删除/不在目录里的订阅保持原样，不改动。
    @discardableResult
    public func synchronizeCatalog(_ sources: [HubSource], force: Bool = false) async -> Int {
        lastCatalogRefresh = Date()
        var updatedCount = 0
        for source in sources {
            guard let packageID = linkedPackageID(for: source) else { continue }
            guard let local = package(id: packageID) else { continue }
            let link = catalogLinks[packageID]
            let remoteUpdated = source.updatedAt ?? link?.remoteUpdatedAt
            let remoteVersion = source.version?.trimmingCharacters(in: .whitespacesAndNewlines)

            let hasNewRemoteDate: Bool = {
                guard let remoteUpdated else { return false }
                let baseline: Date = link?.remoteUpdatedAt ?? local.importedAt
                return remoteUpdated.timeIntervalSince(baseline) > 1.0
            }()
            let hasDifferentVersion: Bool = {
                guard let remoteVersion, !remoteVersion.isEmpty else { return false }
                let localVersion = (link?.syncedVersion ?? local.version).trimmingCharacters(in: .whitespacesAndNewlines)
                return !localVersion.isEmpty && remoteVersion != localVersion
            }()

            let needsUpdate = force || hasNewRemoteDate || hasDifferentVersion
            if !needsUpdate {
                if catalogLinks[packageID] == nil || catalogLinks[packageID]?.sourceID != source.id || catalogLinks[packageID]?.remoteUpdatedAt != source.updatedAt {
                    catalogLinks[packageID] = CatalogLink(
                        sourceID: source.id,
                        manifestID: source.manifestID ?? local.id,
                        remoteUpdatedAt: source.updatedAt,
                        syncedVersion: local.version
                    )
                    saveCatalogLinks()
                }
                continue
            }

            if syncingCatalogIDs.contains(packageID) { continue }
            syncingCatalogIDs.insert(packageID)
            defer { syncingCatalogIDs.remove(packageID) }
            if await applyCatalogUpdate(source: source, expectedPackageID: packageID, markSessionUpdated: true) {
                updatedCount += 1
            }
        }
        return updatedCount
    }

    /// 从源广场单条订阅强制下载并覆盖本地（用于广场行的“更新”动作或手动刷新）。
    @discardableResult
    public func updateFromCatalog(_ source: HubSource) async -> Bool {
        guard let packageID = linkedPackageID(for: source) else { return false }
        if syncingCatalogIDs.contains(packageID) { return false }
        syncingCatalogIDs.insert(packageID)
        defer { syncingCatalogIDs.remove(packageID) }
        return await applyCatalogUpdate(source: source, expectedPackageID: packageID, markSessionUpdated: true)
    }

    private func applyCatalogUpdate(source: HubSource, expectedPackageID: String, markSessionUpdated: Bool) async -> Bool {
        do {
            let data = try await HubCatalogClient.shared.downloadPackage(for: source)
            let decoded = try decodePackage(data)
            let item = makeImported(decoded)
            var updatedItem = item
            if let existing = self.package(id: expectedPackageID) {
                updatedItem.importedAt = existing.importedAt
            }
            if item.id != expectedPackageID, let oldItem = self.package(id: expectedPackageID) {
                let oldFile = directory.appendingPathComponent(oldItem.packageFileName)
                try? fileManager.removeItem(at: oldFile)
                packages.removeAll { $0.id == expectedPackageID }
                sessionUpdatedIDs.remove(expectedPackageID)
                catalogLinks.removeValue(forKey: expectedPackageID)
            }
            try persist(data, item: updatedItem, package: decoded)
            catalogLinks[item.id] = CatalogLink(
                sourceID: source.id,
                manifestID: source.manifestID ?? item.id,
                remoteUpdatedAt: source.updatedAt ?? Date(),
                syncedVersion: item.version
            )
            if markSessionUpdated {
                sessionUpdatedIDs.insert(item.id)
            }
            saveCatalogLinks()
            return true
        } catch {
            lastError = "更新「\(source.name)」失败：\(error.localizedDescription)"
            return false
        }
    }

    private func linkedPackageID(for source: HubSource) -> String? {
        if let linked = catalogLinks.first(where: { $0.value.sourceID == source.id })?.key, hasPackage(id: linked) {
            return linked
        }
        if let manifestID = source.manifestID, !manifestID.isEmpty, hasPackage(id: manifestID) {
            return manifestID
        }
        if hasPackage(id: source.id) {
            return source.id
        }
        let sourceName = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sourceName.isEmpty,
           let byName = packages.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(sourceName) == .orderedSame }) {
            return byName.id
        }
        return nil
    }

    // MARK: - 内置示例

    public struct SeedSource: Identifiable, Sendable {
        public var id: String
        public var name: String
        public var summary: String
        public var fileName: String
    }

    public static let seedSources: [SeedSource] = [
        .init(
            id: "com.hghubx.huangguo",
            name: "黄果短剧",
            summary: "JSON 源 · 分类 / 排行 / 专题 / 线路 / 账号",
            fileName: "com.hghubx.huangguo"
        ),
        .init(
            id: "com.hghubx.jable.tv",
            name: "Jable",
            summary: "JSON 源 · 浏览器模式 / 首页 / 分类 / 榜单 / 搜索 / HLS",
            fileName: "com.hghubx.jable.tv"
        ),
    ]

    public func seedURL(_ seed: SeedSource) -> URL? {
        Bundle.main.url(forResource: seed.fileName, withExtension: "json", subdirectory: "SeedSources")
            ?? Bundle.main.url(forResource: seed.fileName, withExtension: "json")
    }

    @discardableResult
    public func importSeed(_ seed: SeedSource) throws -> ImportedSubscription {
        if let data = MOMResourceVault.data("seed/\(seed.fileName)") {
            return try importData(data, sourceHint: "\(seed.fileName).json")
        }
        guard let url = seedURL(seed) else {
            throw SubscriptionError.network("内置示例源缺失：\(seed.fileName).json")
        }
        return try importFile(at: url)
    }

    // MARK: - 解码

    private func decodePackage(_ data: Data) throws -> SubscriptionPackage {
        guard !data.isEmpty else { throw SubscriptionError.notJSON }
        if let format = Self.detectFormat(data), format != HubModuleInfo.format {
            throw SubscriptionError.unsupportedFormat(format)
        }
        let package: SubscriptionPackage
        do {
            package = try JSONDecoder().decode(SubscriptionPackage.self, from: data)
        } catch {
            throw SubscriptionError.notJSON
        }
        guard package.schemaVersion == 1 else {
            throw SubscriptionError.unsupportedSchema(package.schemaVersion)
        }
        guard !package.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SubscriptionError.missingIdentifier
        }
        guard !package.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SubscriptionError.missingManifest
        }
        guard let code = package.code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SubscriptionError.missingCode
        }
        if let kind = package.runtime?.kind, kind != "quickjs" {
            throw SubscriptionError.unsupportedRuntime(kind)
        }
        return package
    }

    private func makeImported(_ package: SubscriptionPackage) -> ImportedSubscription {
        ImportedSubscription(
            id: package.id,
            name: package.name,
            version: package.version ?? "1.0",
            summary: package.description ?? "JSON 订阅源 · hub 独立运行时",
            author: package.author ?? "未署名",
            tags: package.tags,
            packageFileName: "\(safeFileName(package.id)).json",
            isPlayableNatively: package.isPlayableNatively,
            format: HubModuleInfo.format
        )
    }

    // MARK: - 持久化

    private func persist(_ data: Data, item: ImportedSubscription, package: SubscriptionPackage) throws {
        createDirectoryIfNeeded()
        let file = directory.appendingPathComponent(item.packageFileName)
        try writeVaultData(data, to: file)
        if let index = packages.firstIndex(where: { $0.id == item.id }) {
            packages[index] = item
        } else {
            packages.append(item)
        }
        packages.sort { $0.importedAt > $1.importedAt }
        saveIndex()
    }

    private func loadIndex() {
        guard let data = readVaultData(at: indexURL) else {
            packages = []
            return
        }
        do {
            let list = try decoder.decode([ImportedSubscription].self, from: data)
            packages = list.sorted { $0.importedAt > $1.importedAt }
            return
        } catch {
            let backup = backupCorruptFile(indexURL, reason: "index")
            let backupName = backup?.lastPathComponent ?? "未生成备份"
            var recovered: [ImportedSubscription] = []
            if let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] {
                for object in raw {
                    guard let objectData = try? JSONSerialization.data(withJSONObject: object),
                          let item = try? decoder.decode(ImportedSubscription.self, from: objectData) else { continue }
                    if !recovered.contains(where: { $0.id == item.id }) {
                        recovered.append(item)
                    }
                }
            }
            packages = recovered.sorted { $0.importedAt > $1.importedAt }
            if recovered.isEmpty {
                indexRecoveryMessage = "升级后检测到 Hub 订阅索引损坏，原文件已备份为 \(backupName)。请重新导入对应订阅源。"
            } else {
                indexRecoveryMessage = "升级后检测到 Hub 订阅索引部分损坏：已保留 \(recovered.count) 个可用订阅，原文件已备份为 \(backupName)。"
            }
            MOMRuntimeLog.log("[Hub] 索引解码失败 recovered=\(recovered.count) backup=\(backupName) error=\(error.localizedDescription)")
        }
    }

    private func saveIndex() {
        guard let data = try? encoder.encode(packages) else { return }
        try? writeVaultData(data, to: indexURL)
    }

    private func loadCatalogLinks() {
        guard let data = readVaultData(at: catalogLinksURL) else {
            catalogLinks = [:]
            return
        }
        do {
            catalogLinks = try decoder.decode([String: CatalogLink].self, from: data)
        } catch {
            let backup = backupCorruptFile(catalogLinksURL, reason: "catalog-links")
            catalogLinks = [:]
            MOMRuntimeLog.log("[Hub] 源广场链接索引解码失败 backup=\(backup?.lastPathComponent ?? "无") error=\(error.localizedDescription)")
        }
    }

    private func saveCatalogLinks() {
        guard let data = try? encoder.encode(catalogLinks) else { return }
        try? writeVaultData(data, to: catalogLinksURL)
    }

    // MARK: - 升级后校验与损坏备份

    private func reconcileInstalledSourcesAfterUpgradeIfNeeded() {
        let defaults = UserDefaults.standard
        let current = MOMCacheNamespace.token
        let previous = defaults.string(forKey: Self.verifiedNamespaceKey)
        guard previous != current else {
            upgradeNotice = indexRecoveryMessage
            return
        }
        defaults.set(current, forKey: Self.verifiedNamespaceKey)

        // 全新安装且没有任何历史包：无需提示。
        if previous == nil && packages.isEmpty && indexRecoveryMessage == nil {
            upgradeNotice = nil
            return
        }

        var validCount = 0
        var brokenNames: [String] = []
        for item in packages {
            let file = directory.appendingPathComponent(item.packageFileName)
            guard let data = readVaultData(at: file) else {
                brokenNames.append("\(item.name)（文件缺失）")
                continue
            }
            do {
                _ = try decodePackage(data)
                validCount += 1
            } catch {
                let backup = backupCorruptFile(file, reason: "package-\(item.id)")
                let backupName = backup?.lastPathComponent ?? "无备份"
                brokenNames.append("\(item.name)（已备份 \(backupName)）")
                MOMRuntimeLog.log("[Hub] 订阅包校验失败 id=\(item.id) backup=\(backupName) error=\(error.localizedDescription)")
            }
        }

        var lines: [String] = []
        if let indexRecoveryMessage {
            lines.append(indexRecoveryMessage)
        }
        if !packages.isEmpty {
            if brokenNames.isEmpty {
                lines.append("版本升级已重新校验 \(packages.count) 个 Hub 订阅（全部可用），运行时将按当前版本重新解析脚本。")
            } else {
                lines.append("版本升级已重新校验 \(packages.count) 个 Hub 订阅：\(validCount) 个可用，\(brokenNames.count) 个异常。异常项：\(brokenNames.joined(separator: "、"))。原文件已保留备份，请重新导入对应订阅。")
            }
        }
        upgradeNotice = lines.isEmpty ? nil : lines.joined(separator: "\n")
        MOMRuntimeLog.log("[Hub] 升级校验 previous=\(previous ?? "nil") current=\(current) packages=\(packages.count) valid=\(validCount) broken=\(brokenNames.count)")
    }

    @discardableResult
    private func backupCorruptFile(_ url: URL, reason: String) -> URL? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let formatter = ISO8601DateFormatter()
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        let destination = directory.appendingPathComponent("\(base).corrupt-\(stamp)-\(reason).\(ext)")
        do {
            try? fileManager.removeItem(at: destination)
            try fileManager.copyItem(at: url, to: destination)
            return destination
        } catch {
            MOMRuntimeLog.log("[Hub] 损坏文件备份失败 path=\(url.lastPathComponent) error=\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - 落盘密封

    private func readVaultData(at url: URL) -> Data? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        if MOMAtRestVault.isSealed(raw) {
            return try? MOMAtRestVault.open(raw)
        }
        // 旧版本明文文件读取时原地迁移为密文，避免升级后残留明文。
        if let sealed = try? MOMAtRestVault.seal(raw) {
            try? sealed.write(to: url, options: [.atomic, .completeFileProtection])
        }
        return raw
    }

    private func writeVaultData(_ data: Data, to url: URL) throws {
        let sealed = try MOMAtRestVault.seal(data)
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func migratePlaintextVaultFilesIfNeeded() {
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in items where url.pathExtension.lowercased() == "json" {
            guard let raw = try? Data(contentsOf: url), !MOMAtRestVault.isSealed(raw) else { continue }
            if let sealed = try? MOMAtRestVault.seal(raw) {
                try? sealed.write(to: url, options: [.atomic, .completeFileProtection])
            }
        }
    }

    private func createDirectoryIfNeeded() {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func migrateLegacyIfNeeded() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let legacy = base.appendingPathComponent("MOMSubscriptions", isDirectory: true)
        guard directory.lastPathComponent == "MOMHub",
              !fileManager.fileExists(atPath: indexURL.path),
              fileManager.fileExists(atPath: legacy.path) else { return }
        try? fileManager.copyItem(at: legacy, to: directory)
    }

    private func safeFileName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return id.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MOMHub", isDirectory: true)
    }
}