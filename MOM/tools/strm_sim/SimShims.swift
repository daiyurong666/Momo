import Foundation

// Linux 仿真桩：只替代网络、路径、Keychain、日志；STRM 解析/生成/计划/限速/读取器/上传传输均使用项目真实源码。

public enum PeachText {
    public static func fullwidthToHalfwidth(_ input: String) -> String {
        input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
    }
    public static func firstMatch(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return "" }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > group else { return "" }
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
}

public enum PeachHash {
    // Linux 桩不含 CryptoKit：使用稳定 64 位 FNV-1a 十六进制；真实 App 走 PeachSupport.swift 的 CryptoKit SHA-256/SHA-1。
    private static func stableHex(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data { hash ^= UInt64(byte); hash = hash &* 0x100000001b3 }
        return String(format: "%016llx", hash)
    }
    public static func sha256Hex(_ string: String) -> String { stableHex(Data(string.utf8)) }
    public static func sha256Hex(data: Data) -> String { stableHex(data) }
    public static func sha1Hex(data: Data) -> String { stableHex(data) }
}

public enum PeachPerformerRules {
    public static func sanitizedNames(_ names: [String]) -> [String] {
        names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    public static func foldHonorificName(_ name: String?) -> String? {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        for suffix in ["ちゃん", "さん"] where raw.hasSuffix(suffix) && raw.count > suffix.count {
            return raw.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}

public struct Peach115ClientIdentity {
    public static func name(for app: String) -> String { app.isEmpty ? "115 已登录账号" : app }
}

public enum PeachError: LocalizedError {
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
    public var isCancellation: Bool { if case .cancelled = self { return true }; return false }
    public var isAuth: Bool { if case .auth = self { return true }; return false }
}

public enum Peach115UploadFailure: Error, LocalizedError {
    case refreshTicket(String)
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .refreshTicket(let text): return "上传票据已失效：\(text)"
        case .failed(let text): return text
        }
    }
}

public enum PeachJSON {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(T.self, from: data)
    }
    public static func save<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

public enum PeachPaths {
    public static let root: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mom-strm-sim-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    public static let documentsRoot: URL = {
        let url = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    public static let artifactsRoot: URL = {
        let url = documentsRoot.appendingPathComponent("Artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    public static func databaseFile(_ name: String) -> URL {
        let dir = root.appendingPathComponent("Database", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }
}

public final class SimLogCounter: @unchecked Sendable {
    public static let shared = SimLogCounter()
    private let lock = NSLock()
    private var count = 0
    private var lines: [String] = []
    public func add(_ message: String) { lock.lock(); count += 1; if lines.count < 12 { lines.append(message) }; lock.unlock() }
    public var total: Int { lock.lock(); defer { lock.unlock() }; return count }
    public var sample: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
public func PeachLog(_ message: String) { SimLogCounter.shared.add(message) }

// MARK: - 3000 STRM 仿真世界

public enum SimSTRMMode { case read, upload }

public final class SimSTRMWorld: @unchecked Sendable {
    public static let shared = SimSTRMWorld()
    public let remoteDirectoryID = "900001"
    public let rootID = "0"
    public let accountID = "acc-sim"
    public let accountUID = "uid-sim"
    public let sourceMountID = "3553222009745835539"
    private let lock = NSLock()
    public private(set) var mode: SimSTRMMode = .read
    private var strmEntries: [Peach115Entry] = []
    private var strmDataByFileID: [String: Data] = [:]
    private var originalDirByCode: [String: String] = [:]
    private var remoteFiles: [Peach115Entry] = []
    private var nextFileID: Int = 1_000_000
    private var browseCalls = 0
    private var batchResolveCalls = 0
    private var singleResolveCalls = 0
    private var downloadCalls = 0
    private var prepareCalls = 0
    private var commitCalls = 0
    private var deleteCalls = 0
    private var deletedItems = 0
    private var rootBrowseCalls = 0
    private var rateLimitPrepareOnCall: Int? = nil
    private var rateLimitCommitOnCall: Int? = nil

    public func reset(_ mode: SimSTRMMode) {
        lock.lock()
        self.mode = mode
        strmEntries = []; strmDataByFileID = [:]; originalDirByCode = [:]; remoteFiles = []
        nextFileID = 1_000_000
        browseCalls = 0; batchResolveCalls = 0; singleResolveCalls = 0; downloadCalls = 0
        prepareCalls = 0; commitCalls = 0; deleteCalls = 0; deletedItems = 0; rootBrowseCalls = 0
        rateLimitPrepareOnCall = nil; rateLimitCommitOnCall = nil
        lock.unlock()
    }

    public func seedSTRM(count: Int, completeCount: Int, invalidCount: Int = 0) {
        var entries: [Peach115Entry] = []
        var dataByID: [String: Data] = [:]
        var dirs: [String: String] = [:]
        entries.reserveCapacity(count)
        for i in 0..<count {
            let code = String(format: "SIM-%04d", i + 1001)
            let entryID = String(format: "strm-%05d", i + 1)
            let pick = "pc-strm-\(i + 1)"
            let originalDir = String(700_000_000 + i)
            let complete = i < completeCount
            let mapping = PeachSTRMMapping(
                code: code,
                originalDirectoryID: originalDir,
                nfo: true,
                poster: true,
                stills: complete ? 3 : 0,
                complete: complete,
                accountUID: accountUID
            )
            let data = Data(mapping.text.utf8)
            let entry = Peach115Entry(id: entryID, entryID: entryID, name: "\(code).strm", isDirectory: false, pickCode: pick, parentID: remoteDirectoryID, fileID: entryID, bytes: UInt64(data.count), accountID: accountID)
            entries.append(entry)
            dataByID[entryID] = data
            dirs[code] = originalDir
        }
        for j in 0..<invalidCount {
            let name = String(format: "BAD-%04d.strm", j + 1)
            let entryID = "bad-\(j + 1)"
            entries.append(Peach115Entry(id: entryID, entryID: entryID, name: name, isDirectory: false, pickCode: "pc-bad-\(j + 1)", parentID: remoteDirectoryID, fileID: entryID, bytes: 20, accountID: accountID))
            dataByID[entryID] = Data("code=\noriginal_dir=abc\n".utf8)
        }
        lock.lock()
        strmEntries = entries
        strmDataByFileID = dataByID
        originalDirByCode = dirs
        lock.unlock()
    }

    public func originalDirectory(code: String) -> String {
        lock.lock(); defer { lock.unlock() }; return originalDirByCode[code] ?? ""
    }

    /// 增量测试：向远端 /MOM_STRM 追加一条新映射单（模拟用户生成并上传新条目）。
    public func appendSTRM(code: String, originalDir: String, complete: Bool) {
        let mapping = PeachSTRMMapping(
            code: code,
            originalDirectoryID: originalDir,
            nfo: true,
            poster: true,
            stills: complete ? 3 : 0,
            complete: complete,
            accountUID: accountUID
        )
        let data = Data(mapping.text.utf8)
        let fileID = "strm-new-\(code)"
        let entry = Peach115Entry(
            id: fileID,
            entryID: fileID,
            name: "\(code).strm",
            isDirectory: false,
            pickCode: "pc-\(code)",
            parentID: remoteDirectoryID,
            fileID: fileID,
            sha1: "sha-\(code)",
            bytes: UInt64(data.count),
            modifiedAt: 1,
            accountID: accountID
        )
        lock.lock()
        strmEntries.append(entry)
        strmDataByFileID[fileID] = data
        originalDirByCode[code] = originalDir
        lock.unlock()
    }

    public func seedRemote(_ files: [Peach115Entry]) {
        lock.lock(); remoteFiles = files; lock.unlock()
    }

    public func remoteSnapshot() -> [Peach115Entry] {
        lock.lock(); defer { lock.unlock() }; return remoteFiles
    }

    public func setRateLimit(prepareOnCall: Int? = nil, commitOnCall: Int? = nil) {
        lock.lock(); rateLimitPrepareOnCall = prepareOnCall; rateLimitCommitOnCall = commitOnCall; lock.unlock()
    }

    public struct Metrics: Sendable {
        public var browseCalls: Int
        public var rootBrowseCalls: Int
        public var batchResolveCalls: Int
        public var singleResolveCalls: Int
        public var downloadCalls: Int
        public var prepareCalls: Int
        public var commitCalls: Int
        public var deleteCalls: Int
        public var deletedItems: Int
        public var remoteFileCount: Int
    }

    public func metrics() -> Metrics {
        lock.lock(); defer { lock.unlock() }
        return Metrics(browseCalls: browseCalls, rootBrowseCalls: rootBrowseCalls, batchResolveCalls: batchResolveCalls, singleResolveCalls: singleResolveCalls, downloadCalls: downloadCalls, prepareCalls: prepareCalls, commitCalls: commitCalls, deleteCalls: deleteCalls, deletedItems: deletedItems, remoteFileCount: remoteFiles.count)
    }

    public func page(cid: String, offset: Int, limit: Int) -> Peach115BrowsePage {
        lock.lock()
        if cid == rootID {
            rootBrowseCalls += 1
            let dir = Peach115Entry(id: "MOM_STRM", entryID: remoteDirectoryID, name: "MOM_STRM", isDirectory: true, parentID: rootID, fileID: remoteDirectoryID, accountID: accountID)
            lock.unlock()
            return Peach115BrowsePage(entries: [dir], totalCount: 1, receivedCount: 1, path: "/", offset: 0, limit: limit, reachedEnd: true)
        }
        guard cid == remoteDirectoryID else {
            lock.unlock()
            return Peach115BrowsePage(entries: [], totalCount: 0, receivedCount: 0, path: "/MOM_STRM", offset: offset, limit: limit, reachedEnd: true)
        }
        browseCalls += 1
        let source = mode == .read ? strmEntries : remoteFiles
        let safeLimit = max(1, limit)
        let start = min(max(0, offset), source.count)
        let end = min(source.count, start + safeLimit)
        let slice = Array(source[start..<end])
        lock.unlock()
        return Peach115BrowsePage(entries: slice, totalCount: source.count, receivedCount: slice.count, path: "/MOM_STRM", offset: start, limit: safeLimit, reachedEnd: end >= source.count)
    }

    public func batchResolve(pickCodes: [String], fileIDs: [String]) -> [String: [Peach115PlaybackSource]] {
        lock.lock(); batchResolveCalls += 1; lock.unlock()
        var map: [String: [Peach115PlaybackSource]] = [:]
        for (index, pick) in pickCodes.enumerated() {
            let fid = index < fileIDs.count ? fileIDs[index] : pick
            let key = fid.isEmpty ? pick : fid
            let src = Peach115PlaybackSource(urlString: "sim://strm/\(fid)", headers: ["X-Sim": "1"])
            map[key] = [src]
            if !pick.isEmpty { map[pick] = [src] }
        }
        return map
    }

    public func singleResolve(pick: String, fallbackFileID: String = "") -> [Peach115PlaybackSource] {
        lock.lock(); singleResolveCalls += 1; lock.unlock()
        let key = fallbackFileID.isEmpty ? pick : fallbackFileID
        return [Peach115PlaybackSource(urlString: "sim://strm/\(key)", headers: ["X-Sim": "1"])]
    }

    public func download(urlString: String) throws -> Data {
        lock.lock()
        downloadCalls += 1
        guard let id = urlString.components(separatedBy: "/").last else { lock.unlock(); throw PeachError.notFound("bad sim url") }
        if let data = strmDataByFileID[id] { lock.unlock(); return data }
        // 也允许用 pickcode 查（批量取链 map 的两个 key 都可用）
        if let entry = strmEntries.first(where: { $0.pickCode == id }), let data = strmDataByFileID[entry.fileID] {
            lock.unlock(); return data
        }
        lock.unlock()
        throw PeachError.notFound("sim strm not found \(id)")
    }

    public func createDirectory(name: String, parentID: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return remoteDirectoryID
    }

    public func deleteItems(itemIDs: [String]) throws {
        lock.lock()
        deleteCalls += 1
        let set = Set(itemIDs)
        let before = remoteFiles.count
        remoteFiles.removeAll { set.contains($0.fileID) || set.contains($0.entryID) }
        deletedItems += before - remoteFiles.count
        lock.unlock()
    }

    public func prepareUpload(fileName: String, fileSize: UInt64) throws -> Peach115UploadTicket {
        lock.lock()
        prepareCalls += 1
        let call = prepareCalls
        let rateLimit = rateLimitPrepareOnCall == call
        lock.unlock()
        if rateLimit { throw PeachError.network(429, "sim rate limit on prepare #\(call)") }
        var ticket = Peach115UploadTicket(host: "https://sim-oss.invalid", objectKey: "strm/\(fileName)", callback: "https://sim-callback.invalid", accessID: "sim-ak", policy: "sim-policy", signature: "sim-sig", fileName: fileName)
        ticket.reusable = true
        ticket.keyPrefix = "strm/"
        return ticket
    }

    public func commitUpload(ticket: Peach115UploadTicket, fileData: Data, fileName: String) throws {
        lock.lock()
        commitCalls += 1
        let call = commitCalls
        let rateLimit = rateLimitCommitOnCall == call
        let idNum = nextFileID + 1
        if !rateLimit { nextFileID = idNum }
        lock.unlock()
        if rateLimit { throw Peach115UploadFailure.failed("OSS HTTP 429 sim rate limit on commit #\(call)") }
        let digest = PeachHash.sha1Hex(data: fileData)
        let fileID = String(idNum)
        let entry = Peach115Entry(id: fileID, entryID: fileID, name: fileName, isDirectory: false, pickCode: "pc-up-\(idNum)", parentID: remoteDirectoryID, fileID: fileID, sha1: digest, bytes: UInt64(fileData.count), accountID: accountID)
        lock.lock()
        if let index = remoteFiles.firstIndex(where: { $0.name.lowercased() == fileName.lowercased() }) {
            remoteFiles[index] = entry
        } else {
            remoteFiles.append(entry)
        }
        lock.unlock()
    }
}

public final class Peach115AccountStore {
    public static let shared = Peach115AccountStore()
    public let accounts: [Peach115Account] = [Peach115Account(id: "acc-sim", nickname: "SIM", userID: "uid-sim")]
    /// true 时只挂业务目录 4567（用于验证严格按挂载扫描、不自动扫描 /MOM_STRM）。
    public var simulateOnlyBusinessMount = false
    public func mounts(for accountID: String) -> [Peach115Mount] {
        guard accountID == "acc-sim" else { return [] }
        let business = Peach115Mount(accountID: "acc-sim", directoryID: "3553222009745835539", name: "4567")
        if simulateOnlyBusinessMount { return [business] }
        return [business, Peach115Mount(accountID: "acc-sim", directoryID: SimSTRMWorld.shared.remoteDirectoryID, name: "MOM_STRM")]
    }
    public func cookie(for accountID: String) -> String { accountID == "acc-sim" ? "sim-cookie" : "" }
}

public final class Peach115RateGate {
    public static let shared = Peach115RateGate()
    public func configureListRate(qps: Double, qpm: Double) {}
}

public final class Peach115Client: @unchecked Sendable {
    public static let shared = Peach115Client()
    public func browseDirectory(cid: String, offset: Int = 0, limit: Int = 1000, accountID: String = "", order: String = "user_ptime", ascending: Bool = false) async throws -> Peach115BrowsePage {
        try Task.checkCancellation()
        return SimSTRMWorld.shared.page(cid: cid, offset: offset, limit: limit)
    }
    public func createDirectory(name: String, parentID: String, accountID: String = "") async throws -> String {
        SimSTRMWorld.shared.createDirectory(name: name, parentID: parentID)
    }
    public func deleteItems(itemIDs: [String], accountID: String = "") async throws {
        try SimSTRMWorld.shared.deleteItems(itemIDs: itemIDs)
    }
    public func prepareUpload(fileName: String, fileSize: UInt64, directoryID: String, accountID: String = "") async throws -> Peach115UploadTicket {
        try SimSTRMWorld.shared.prepareUpload(fileName: fileName, fileSize: fileSize)
    }
    public func commitUpload(ticket: Peach115UploadTicket, fileData: Data, fileName: String, reuse: Bool) async throws {
        try SimSTRMWorld.shared.commitUpload(ticket: ticket, fileData: fileData, fileName: fileName)
    }
    public func resolvePlaybackSources(pickCode: String, accountID: String = "", fallbackCookie: String = "") async throws -> [Peach115PlaybackSource] {
        SimSTRMWorld.shared.singleResolve(pick: pickCode)
    }
    public func resolvePlaybackSources(pickCodes: [String], fileIDs: [String], accountID: String = "", fallbackCookie: String = "") async throws -> [String: [Peach115PlaybackSource]] {
        SimSTRMWorld.shared.batchResolve(pickCodes: pickCodes, fileIDs: fileIDs)
    }
    public func downloadData(urlString: String, headers: [String: String], timeout: TimeInterval = 15, maxBytes: Int = 8 * 1024 * 1024) async throws -> Data {
        try SimSTRMWorld.shared.download(urlString: urlString)
    }
}
