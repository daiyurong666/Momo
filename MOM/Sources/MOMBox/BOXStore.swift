import Foundation
import Combine
import MOMCloud
import MOMHub
import MOMDesign
import MOMSecurity

// MARK: - BOX 独立仓库：索引、脚本、订阅合集全部落在 Application Support/MOMBox

@MainActor
public final class BOXStore: ObservableObject {
    public static let shared = BOXStore()

    private static let verifiedNamespaceKey = "mom.box.verifiedNamespace.v1"

    @Published public private(set) var subscriptions: [BOXSubscription] = []
    @Published public private(set) var modules: [BOXInstalledModule] = []
    @Published public private(set) var lastError: String?
    @Published public private(set) var isImporting = false
    /// 覆盖安装后首次启动时的校验结果提示（脚本缺失 / 索引损坏备份），用户可关闭。
    @Published public private(set) var upgradeNotice: String?

    private let fileManager = FileManager.default
    private let directory: URL
    private let subscriptionsURL: URL
    private let modulesURL: URL
    private let scriptsDirectory: URL
    private let collectionsDirectory: URL
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private var runtimeCache: [String: BOXRuntime] = [:]
    private var recoveryMessages: [String] = []

    public init(directory: URL? = nil) {
        BOXHubImageBridge.installIfNeeded()
        let base = directory ?? Self.defaultDirectory()
        self.directory = base
        self.subscriptionsURL = base.appendingPathComponent("subscriptions.json")
        self.modulesURL = base.appendingPathComponent("modules.json")
        self.scriptsDirectory = base.appendingPathComponent("scripts", isDirectory: true)
        self.collectionsDirectory = base.appendingPathComponent("collections", isDirectory: true)
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? fileManager.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: collectionsDirectory, withIntermediateDirectories: true)
        migratePlaintextVaultFilesIfNeeded()
        load()
        reconcileInstalledSourcesAfterUpgradeIfNeeded()
    }

    public nonisolated static func defaultDirectory() -> URL {
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let directory = root.appendingPathComponent("MOMBox", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func load() {
        if let data = readVaultData(at: subscriptionsURL) {
            do {
                subscriptions = try decoder.decode([BOXSubscription].self, from: data)
            } catch {
                let backup = backupCorruptFile(subscriptionsURL, reason: "subscriptions")
                let backupName = backup?.lastPathComponent ?? "未生成备份"
                recoveryMessages.append("BOX 订阅列表解码失败，原文件已备份为 \(backupName)。请重新导入对应订阅。")
                MOMRuntimeLog.log("[BOX] subscriptions.json 解码失败 backup=\(backupName) error=\(error.localizedDescription)")
            }
        }
        if let data = readVaultData(at: modulesURL) {
            do {
                modules = try decoder.decode([BOXInstalledModule].self, from: data)
            } catch {
                let backup = backupCorruptFile(modulesURL, reason: "modules")
                let backupName = backup?.lastPathComponent ?? "未生成备份"
                recoveryMessages.append("BOX 内容源索引解码失败，原文件已备份为 \(backupName)。请重新导入对应订阅。")
                MOMRuntimeLog.log("[BOX] modules.json 解码失败 backup=\(backupName) error=\(error.localizedDescription)")
            }
        }
    }

    private func persist() {
        if let data = try? encoder.encode(subscriptions) { try? writeVaultData(data, to: subscriptionsURL) }
        if let data = try? encoder.encode(modules) { try? writeVaultData(data, to: modulesURL) }
    }

    // MARK: 查询

    public func subscription(id: String) -> BOXSubscription? {
        subscriptions.first { $0.id == id }
    }

    public func module(id: String) -> BOXInstalledModule? {
        modules.first { $0.id == id }
    }

    public func modules(for subscriptionID: String) -> [BOXInstalledModule] {
        let ids = subscription(id: subscriptionID)?.moduleIDs ?? []
        let map = Dictionary(uniqueKeysWithValues: modules.map { ($0.id, $0) })
        return ids.compactMap { map[$0] }
    }

    public func scriptURL(for module: BOXInstalledModule) -> URL {
        scriptsDirectory.appendingPathComponent(module.fileName)
    }

    public func scriptSource(for module: BOXInstalledModule) throws -> String {
        let url = scriptURL(for: module)
        guard let data = readVaultData(at: url),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            throw BOXError.invalidSource("内容源脚本文件缺失：\(module.title)")
        }
        return text
    }

    public func clearError() { lastError = nil }

    public func dismissUpgradeNotice() {
        upgradeNotice = nil
        recoveryMessages = []
    }

    // MARK: 删除

    public func deleteSubscription(id: String) {
        guard let sub = subscription(id: id) else { return }
        let removedIDs = Set(sub.moduleIDs)
        let remainingReferences = Set(subscriptions.filter { $0.id != id }.flatMap { $0.moduleIDs })
        let removable = removedIDs.subtracting(remainingReferences)
        for moduleID in removable {
            if let module = module(id: moduleID) {
                try? fileManager.removeItem(at: scriptURL(for: module))
                runtimeCache.removeValue(forKey: moduleID)
            }
        }
        modules.removeAll { removable.contains($0.id) }
        if let raw = sub.rawFileName {
            try? fileManager.removeItem(at: collectionsDirectory.appendingPathComponent(raw))
        }
        subscriptions.removeAll { $0.id == id }
        persist()
    }

    // MARK: 导入（自动识别后的 BOX 入口）

    @discardableResult
    public func install(data: Data, sourceHint: String = "", baseURL: URL? = nil) async throws -> BOXImportResult {
        isImporting = true
        defer { isImporting = false }
        do {
            let parsed = try BOXSubscriptionParser.parse(data, baseURL: baseURL, sourceHint: sourceHint)
            let result: BOXImportResult
            switch parsed {
            case .singleScript(let source, let sourceURL, let name):
                result = try await installSingleScript(source, sourceURL: sourceURL, name: name, rawData: data, sourceHint: sourceHint)
            case .collection(let collection):
                result = try await installCollection(collection, rawData: data, sourceHint: sourceHint)
            }
            lastError = nil
            persist()
            return result
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    private func installSingleScript(_ rawSource: String, sourceURL: String?, name: String?, rawData: Data, sourceHint: String) async throws -> BOXImportResult {
        let plain = try decryptIfNeeded(rawSource)
        let manifest = try BOXRuntime.inspect(source: plain, moduleID: "inspect.\(BOXHash.short(plain, length: 12))")
        let subscriptionID = "box.single.\(manifest.id)"
        let module = try saveModule(manifest: manifest, plainSource: plain, subscriptionID: subscriptionID, sourceURL: sourceURL ?? sourceHint)
        let displayName = (name?.isEmpty == false ? name! : manifest.title)
        var moduleIDs = subscription(id: subscriptionID)?.moduleIDs ?? []
        if !moduleIDs.contains(module.id) { moduleIDs.append(module.id) }
        let item = BOXSubscription(
            id: subscriptionID,
            name: displayName,
            version: manifest.version,
            summary: "\(manifest.categoryLabel) · WeBox \(manifest.apiVersion)",
            moduleIDs: moduleIDs,
            sourceCount: 1,
            importedAt: Date(),
            rawFileName: nil
        )
        upsert(item)
        runtimeCache.removeValue(forKey: module.id)
        return BOXImportResult(subscription: item, installed: [module], skipped: [])
    }

    private func installCollection(_ collection: BOXSourceCollection, rawData: Data, sourceHint: String) async throws -> BOXImportResult {
        // 先过滤明确不可导入的类别；仍保留提示，不静默吞掉。
        var skipped: [String] = collection.warnings ?? []
        var candidates: [BOXSourceEntry] = []
        for entry in collection.sources {
            let type = entry.type.lowercased()
            if entry.enabled == false {
                skipped.append("\(entry.name)：已停用")
                continue
            }
            if type == "podcast" || type == "radio" {
                skipped.append("\(entry.name)：播客/电台仅提供内置内容，不支持导入")
                continue
            }
            if type != "js" {
                skipped.append("\(entry.name)：暂未接入 \(type.uppercased()) 来源，仅导入 JS 内容源")
                continue
            }
            candidates.append(entry)
        }
        guard !candidates.isEmpty else { throw BOXError.noSources }

        struct Inspected: Sendable {
            let entry: BOXSourceEntry
            let plain: String
            let manifest: BOXModuleManifest
        }
        var inspected: [Inspected] = []
        var failures: [String] = []
        // 最多 6 个来源并发下载与校验。
        let batchSize = 6
        for batchStart in stride(from: 0, to: candidates.count, by: batchSize) {
            let batch = Array(candidates[batchStart..<min(batchStart + batchSize, candidates.count)])
            let results = await withTaskGroup(of: Result<Inspected, BOXSourceFailure>.self) { group -> [Result<Inspected, BOXSourceFailure>] in
                for entry in batch {
                    group.addTask {
                        do {
                            let data = try await BOXStore.downloadSource(entry)
                            guard data.count <= BOXModuleInfo.maxSourceBytes else {
                                throw BOXError.tooLarge("超过 3 MB 上限")
                            }
                            guard let raw = String(data: data, encoding: .utf8) else {
                                throw BOXError.invalidSource("不是 UTF-8 文本")
                            }
                            let plain = try BOXStore.decryptIfNeededStatic(raw)
                            let manifest = try BOXRuntime.inspect(source: plain, moduleID: "inspect.\(BOXHash.short(plain, length: 12))")
                            return .success(Inspected(entry: entry, plain: plain, manifest: manifest))
                        } catch {
                            return .failure(BOXSourceFailure(name: entry.name, message: error.localizedDescription))
                        }
                    }
                }
                var out: [Result<Inspected, BOXSourceFailure>] = []
                for await result in group { out.append(result) }
                return out
            }
            for result in results {
                switch result {
                case .success(let item): inspected.append(item)
                case .failure(let failure): failures.append("\(failure.name)：\(failure.message)")
                }
            }
        }
        skipped.append(contentsOf: failures)
        guard !inspected.isEmpty else { throw BOXError.noSources }

        let subscriptionID = "box.collection.\(BOXHash.short(rawData.base64EncodedString(), length: 16))"
        let rawFileName = subscriptionID + ".json"
        let rawURL = collectionsDirectory.appendingPathComponent(rawFileName)
        try? writeVaultData(rawData, to: rawURL)
        var installed: [BOXInstalledModule] = []
        var moduleIDs: [String] = []
        for item in inspected {
            let module = try saveModule(manifest: item.manifest, plainSource: item.plain, subscriptionID: subscriptionID, sourceURL: item.entry.url)
            if !moduleIDs.contains(module.id) { moduleIDs.append(module.id) }
            installed.append(module)
            runtimeCache.removeValue(forKey: module.id)
        }
        let name = collection.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BOXSubscription(
            id: subscriptionID,
            name: (name?.isEmpty == false ? name! : "WeBox 来源合集"),
            version: "1",
            summary: "\(installed.count) 个 JS 内容源 · WeBox 来源合集",
            moduleIDs: moduleIDs,
            sourceCount: collection.sources.count,
            importedAt: Date(),
            rawFileName: rawFileName
        )
        upsert(item)
        return BOXImportResult(subscription: item, installed: installed, skipped: skipped)
    }

    private func saveModule(manifest: BOXModuleManifest, plainSource: String, subscriptionID: String, sourceURL: String) throws -> BOXInstalledModule {
        let fileName = BOXHash.stable(manifest.id) + ".js"
        let fileURL = scriptsDirectory.appendingPathComponent(fileName)
        guard let scriptData = plainSource.data(using: .utf8) else {
            throw BOXError.invalidSource("内容源脚本不是 UTF-8 文本")
        }
        try writeVaultData(scriptData, to: fileURL)
        let module = BOXInstalledModule(manifest: manifest, fileName: fileName, subscriptionID: subscriptionID, sourceURL: sourceURL)
        if let index = modules.firstIndex(where: { $0.id == module.id }) {
            modules[index] = module
        } else {
            modules.append(module)
        }
        return module
    }

    private func upsert(_ item: BOXSubscription) {
        if let index = subscriptions.firstIndex(where: { $0.id == item.id }) {
            subscriptions[index] = item
        } else {
            subscriptions.insert(item, at: 0)
        }
    }

    private func decryptIfNeeded(_ source: String) throws -> String {
        try Self.decryptIfNeededStatic(source)
    }

    private nonisolated static func decryptIfNeededStatic(_ source: String) throws -> String {
        if BOXDecryptor.isEncryptedScript(source) {
            return try BOXDecryptor.decryptScriptSource(source)
        }
        return source
    }

    // MARK: 下载来源脚本

    private struct BOXSourceFailure: Error, Sendable {
        let name: String
        let message: String
    }

    private nonisolated static func downloadSource(_ entry: BOXSourceEntry) async throws -> Data {
        guard let url = URL(string: entry.url) else { throw BOXError.network("\(entry.name)：地址无效") }
        let userAgent = entry.userAgent ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        let cloudKey = "box:source"
        if MOMCloudFeatureFlags.isEnabled(.box), !MOMCloudCircuitBreaker.shouldSkip(cloudKey) {
            do {
                let data = try await MOMCloudClient.getData(
                    path: "/api/box/source",
                    queryItems: [URLQueryItem(name: "url", value: entry.url)],
                    timeout: 40,
                    headers: ["X-MOM-Box-UA": userAgent]
                )
                guard !data.isEmpty else { throw BOXError.network("\(entry.name)：返回空内容") }
                MOMCloudCircuitBreaker.recordSuccess(cloudKey)
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                MOMCloudCircuitBreaker.recordFailure(cloudKey, cooldown: 120, threshold: 1)
                // 云端下载失败后继续走本机下载。
            }
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                throw BOXError.network("\(entry.name)：HTTP \(http.statusCode)")
            }
        }
        guard !data.isEmpty else { throw BOXError.network("\(entry.name)：返回空内容") }
        return data
    }

    // MARK: 运行时缓存

    public func runtime(for module: BOXInstalledModule) throws -> BOXRuntime {
        if let cached = runtimeCache[module.id] { return cached }
        let source = try scriptSource(for: module)
        let runtime = try BOXRuntime(module: module, source: source)
        runtimeCache[module.id] = runtime
        return runtime
    }

    // MARK: - 升级后校验与损坏备份

    private func reconcileInstalledSourcesAfterUpgradeIfNeeded() {
        let defaults = UserDefaults.standard
        let current = MOMCacheNamespace.token
        let previous = defaults.string(forKey: Self.verifiedNamespaceKey)
        guard previous != current else {
            upgradeNotice = recoveryMessages.isEmpty ? nil : recoveryMessages.joined(separator: "\n")
            return
        }
        defaults.set(current, forKey: Self.verifiedNamespaceKey)

        if previous == nil && subscriptions.isEmpty && modules.isEmpty && recoveryMessages.isEmpty {
            upgradeNotice = nil
            return
        }

        // 版本切换后清空内存运行时缓存，强制按当前版本重新 inspect/运行脚本；用户订阅与脚本文件保持不动。
        runtimeCache.removeAll()

        var missingScripts: [String] = []
        var validScripts = 0
        for module in modules {
            let url = scriptURL(for: module)
            if let data = readVaultData(at: url),
               let text = String(data: data, encoding: .utf8), !text.isEmpty {
                validScripts += 1
            } else {
                missingScripts.append(module.title)
                MOMRuntimeLog.log("[BOX] 脚本缺失或不可读 module=\(module.id) file=\(module.fileName)")
            }
        }

        var lines = recoveryMessages
        if !subscriptions.isEmpty || !modules.isEmpty {
            if missingScripts.isEmpty {
                lines.append("版本升级已重新校验 \(subscriptions.count) 个 BOX 订阅、\(validScripts) 个内容源脚本（全部可用），运行时将按当前版本重新解析。")
            } else {
                lines.append("版本升级已校验 \(subscriptions.count) 个 BOX 订阅、\(modules.count) 个内容源：\(validScripts) 个脚本可用，\(missingScripts.count) 个脚本缺失或损坏（\(missingScripts.joined(separator: "、"))），请重新导入对应订阅。")
            }
        }
        upgradeNotice = lines.isEmpty ? nil : lines.joined(separator: "\n")
        MOMRuntimeLog.log("[BOX] 升级校验 previous=\(previous ?? "nil") current=\(current) subscriptions=\(subscriptions.count) modules=\(modules.count) validScripts=\(validScripts) missingScripts=\(missingScripts.count)")
    }

    // MARK: - 落盘密封

    private func readVaultData(at url: URL) -> Data? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        if MOMAtRestVault.isSealed(raw) { return try? MOMAtRestVault.open(raw) }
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
        let fm = fileManager
        var urls: [URL] = [subscriptionsURL, modulesURL]
        for dir in [scriptsDirectory, collectionsDirectory] {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                urls.append(contentsOf: items)
            }
        }
        for url in urls where fm.fileExists(atPath: url.path) {
            guard let raw = try? Data(contentsOf: url), !MOMAtRestVault.isSealed(raw) else { continue }
            if let sealed = try? MOMAtRestVault.seal(raw) {
                try? sealed.write(to: url, options: [.atomic, .completeFileProtection])
            }
        }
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
            MOMRuntimeLog.log("[BOX] 损坏文件备份失败 path=\(url.lastPathComponent) error=\(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Hub 导入入口的外部格式桥（由 App 启动时注册）

@MainActor
public final class BOXSubscriptionBridge: HubExternalSubscriptionImporting {
    public static let shared = BOXSubscriptionBridge()
    private init() {}

    public func recognize(_ data: Data) -> String? {
        BOXSubscriptionParser.detect(data) == nil ? nil : BOXModuleInfo.format
    }

    public func importData(_ data: Data, sourceHint: String) async throws -> String {
        BOXHubImageBridge.installIfNeeded()
        let baseURL: URL? = {
            guard let url = URL(string: sourceHint), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return nil }
            return url
        }()
        let result = try await BOXStore.shared.install(data: data, sourceHint: sourceHint, baseURL: baseURL)
        var message = "已导入 BOX「\(result.subscription.name)」，安装 \(result.installed.count) 个内容源"
        if !result.skipped.isEmpty {
            message += "；跳过 \(result.skipped.count) 项"
        }
        return message
    }
}