import Foundation
import CryptoKit
import Security
import MOMDesign

// MARK: - 路径与原子存储

public enum PeachPaths {
    public static let supportRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = base.appendingPathComponent("MOMPeach", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static let documentsRoot: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    /// 与 5.1 一致的文档产物目录：Documents/Artifacts/<code>/
    public static let artifactsRoot: URL = {
        let url = documentsRoot.appendingPathComponent("Artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static let avatarsRoot: URL = {
        let url = supportRoot.appendingPathComponent("Avatars", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static let logsRoot: URL = {
        let url = supportRoot.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static let coversRoot: URL = {
        let url = supportRoot.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static let databaseRoot: URL = {
        let url = supportRoot.appendingPathComponent("Database", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static func supportFile(_ name: String) -> URL {
        supportRoot.appendingPathComponent(name)
    }

    public static func databaseFile(_ name: String) -> URL {
        databaseRoot.appendingPathComponent(name)
    }

    public static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public static func ensureDirectoryCompat(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

public enum PeachHash {
    public static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha1Hex(data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public enum PeachJSON {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }

    public static func save<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = []
        guard let data = try? encoder.encode(value) else { return }
        let temp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: temp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
        } catch {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.removeItem(at: temp)
        }
    }

    public static func dictionary(fromData data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func dictionaryArray(fromData data: Data) -> [[String: Any]]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    }
}

public enum PeachKeychain {
    private static let service = "com.hzs.mom.mompeach"

    public static func set(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(insert as CFDictionary, nil)
    }

    public static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 诊断日志

public final class PeachDiagnostics: ObservableObject {
    public static let shared = PeachDiagnostics()

    @Published public private(set) var entries: [PeachLogEntry] = []
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.hzs.mom.mompeach.diagnostics.io", qos: .utility)
    private let fileURL = PeachPaths.logsRoot.appendingPathComponent("peach.log")
    private let maxEntries = 400
    private var ring: [PeachLogEntry] = []
    private var publishScheduled = false
    private let formatter: DateFormatter

    private init() {
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        if let existing = try? String(contentsOf: fileURL, encoding: .utf8) {
            let lines = existing.components(separatedBy: .newlines).suffix(120)
            let now = Date()
            ring = lines.filter { !$0.isEmpty }.map { PeachLogEntry(date: now, level: .info, message: $0) }
            entries = ring
        }
        rotateLogIfNeeded()
    }

    /// 日志写入改为“锁内只更新内存 ring + 异步串行落盘”，任何调用线程（尤其主线程）都不会被磁盘 IO 或其它线程持锁拖住。
    public func log(_ level: PeachLogLevel, _ message: String) {
        guard !message.isEmpty else { return }
        let entry = PeachLogEntry(date: Date(), level: level, message: message)
        lock.lock()
        // DateFormatter 非线程安全：格式化必须与 ring 更新一起放进锁内，绝不能在锁外并发调用。
        let line = "\(formatter.string(from: entry.date)) [\(level.rawValue)] \(message)\n"
        ring.append(entry)
        if ring.count > maxEntries { ring.removeFirst(ring.count - maxEntries) }
        // 主线程 entries 发布合并：同一时刻最多排队一个 main.async，避免扫描/看门狗高频日志
        // 在主线程排成长队，每一条都复制 ring 并触发 SwiftUI 重排。
        let shouldPublish = !publishScheduled
        if shouldPublish { publishScheduled = true }
        lock.unlock()
        let targetURL = fileURL
        ioQueue.async {
            let directory = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: targetURL.path),
               let handle = try? FileHandle(forWritingTo: targetURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
        if shouldPublish {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let snapshot = self.ring
                self.publishScheduled = false
                self.lock.unlock()
                self.entries = snapshot
            }
        }
    }

    public func info(_ message: String) { log(.info, message) }
    public func warn(_ message: String) { log(.warn, message) }
    public func error(_ message: String) { log(.error, message) }
    public func debug(_ message: String) { log(.debug, message) }

    public func exportText() -> String {
        lock.lock()
        let copy = ring
        lock.unlock()
        return copy.map(\.formatted).joined(separator: "\n")
    }

    public func clear() {
        lock.lock()
        ring.removeAll()
        lock.unlock()
        let targetURL = fileURL
        ioQueue.async { try? FileManager.default.removeItem(at: targetURL) }
        DispatchQueue.main.async { [weak self] in self?.entries = [] }
    }

    private func rotateLogIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? NSNumber, size.intValue > 2_000_000 else { return }
        let backup = PeachPaths.logsRoot.appendingPathComponent("peach.previous.log")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: fileURL, to: backup)
    }
}

public func PeachLog(_ message: String) {
    PeachDiagnostics.shared.info(message)
    MOMRuntimeLog.log("[Peach] \(message)")
}

// MARK: - 设置持久化

public final class PeachSettingsStore: ObservableObject {
    public static let shared = PeachSettingsStore()
    public static let sourceKey = "mompeach.fileSource"
    public static let pipelineDidChangeNotification = Notification.Name("MOMPeachPipelineConfigDidChange")

    @Published public var config: PeachPipelineConfig {
        didSet {
            guard !isLoading else { return }
            save()
        }
    }

    private let fileURL = PeachPaths.databaseFile("pipeline-config.json")
    // 递归锁：旧实现 update() 持锁给 config 赋值，didSet -> save() 再次加同一把 NSLock，
    // 会永久卡死调用线程；如果发生在界面线程，整个 App 都无法操作。
    private let lock = NSRecursiveLock()
    private var isLoading = false

    private init() {
        if let saved = PeachJSON.load(PeachPipelineConfig.self, from: fileURL) {
            isLoading = true
            config = saved
            isLoading = false
        } else {
            let source = UserDefaults.standard.string(forKey: Self.sourceKey) ?? "all"
            var initial = PeachPipelineConfig()
            initial.fileSource = source
            config = initial
        }
        PeachFilenameCodeRules.patternsProvider = {
            PeachSettingsStore.shared.snapshot().codePatterns
        }
    }

    public func snapshot() -> PeachPipelineConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    public func update(_ mutate: (inout PeachPipelineConfig) -> Void) {
        lock.lock()
        var next = config
        mutate(&next)
        let changed = next != config
        lock.unlock()
        guard changed else { return }
        // 必须在锁外赋值：@Published 会在界面线程触发 objectWillChange 和 didSet -> save()。
        config = next
        NotificationCenter.default.post(name: Self.pipelineDidChangeNotification, object: self)
    }

    private func save() {
        lock.lock()
        let snapshot = config
        lock.unlock()
        PeachJSON.save(snapshot, to: fileURL)
        UserDefaults.standard.set(snapshot.fileSource, forKey: Self.sourceKey)
    }
}

// MARK: - 通用文本 / URL 工具

public enum PeachText {
    public static func fullwidthToHalfwidth(_ input: String) -> String {
        input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
    }

    public static func decodeHTMLEntities(_ input: String) -> String {
        var text = input
        let replacements: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
            ("&#39;", "'"), ("&nbsp;", " "), ("&hellip;", "…"), ("&mdash;", "—"), ("&ndash;", "–"),
        ]
        for (key, value) in replacements { text = text.replacingOccurrences(of: key, with: value) }
        guard text.contains("&#") else { return text }
        let pattern = "&#(x?[0-9A-Fa-f]+);"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var result = text
        for match in matches.reversed() where match.numberOfRanges > 1 {
            let raw = ns.substring(with: match.range(at: 1))
            let value: UInt32?
            if raw.hasPrefix("x") || raw.hasPrefix("X") { value = UInt32(raw.dropFirst(), radix: 16) }
            else { value = UInt32(raw, radix: 10) }
            if let value, let scalar = UnicodeScalar(value) {
                result = result.replacingOccurrences(of: ns.substring(with: match.range), with: String(scalar))
            }
        }
        return result
    }

    public static func cleanHTMLText(_ input: String) -> String {
        var text = input.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = decodeHTMLEntities(text)
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public static func absoluteURLString(_ raw: String, base: URL?) -> String {
        let text = decodeHTMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }
        if text.hasPrefix("//") { return "https:" + text }
        guard let base else { return text }
        return URL(string: text, relativeTo: base)?.absoluteURL.absoluteString ?? text
    }

    public static func firstMatch(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return "" }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > group else { return "" }
        let range = match.range(at: group)
        return range.location == NSNotFound ? "" : ns.substring(with: range)
    }

    public static func allMatches(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive]) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > group else { return nil }
            let range = match.range(at: group)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
    }

    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds > 0 else { return "未知" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h) 小时 \(m) 分" }
        return "\(m) 分钟"
    }

    public static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

public enum PeachError: LocalizedError, Sendable {
    case message(String)
    case cancelled
    case auth(String)
    case network(Int, String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "任务已取消"
        case .auth(let text): return text
        case .network(let status, let text): return "HTTP \(status)：\(text)"
        case .notFound(let text): return text
        }
    }

    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }

    public var isAuth: Bool {
        if case .auth = self { return true }
        return false
    }
}

/// 与 NSLock 语义一致的轻量互斥锁；避免 Swift 6 对异步上下文直接调用 NSLock.lock/unlock 的诊断。
public final class PeachLock: @unchecked Sendable {
    private let inner = NSLock()
    public init() {}
    public func lock() { inner.lock() }
    public func unlock() { inner.unlock() }
    public func withLock<T>(_ body: () throws -> T) rethrows -> T {
        inner.lock()
        defer { inner.unlock() }
        return try body()
    }
}
