import Combine
import Foundation
import CFNetwork
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// GoSpeed 本机下载引擎（Gopeed 内核：HTTP Range 多连接 + HLS 分片合并 + 自定义请求头/代理）。
/// 全局唯一的网络下载出口：快闪、买瓜、One、Peach 下载中心等所有用户下载均调用此引擎，
/// 成片默认保存到 App 项目文件夹（Documents）下的 Downloads 目录，不再写入系统相册。
public enum GoSpeedDownloadError: LocalizedError, Sendable {
    case invalidURL
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "下载地址无效"
        case .failed(let message): return message
        }
    }
}

// MARK: - GoSpeed 本机下载引擎（HTTP Range 多连接 + HLS 分片合并 + 自定义请求头/代理）

public enum GoSpeedDownloadState: String, Codable, Sendable {
    case queued
    case downloading
    case paused
    case completed
    case failed

    public var title: String {
        switch self {
        case .queued: return "排队中"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "失败"
        }
    }
}

public struct GoSpeedDownloadSection: Codable, Equatable, Sendable {
    public var offset: Int64
    public var end: Int64
    public var completed: Int64

    public var length: Int64 { max(0, end - offset + 1) }
    public var isFinished: Bool { completed >= length }
}

/// HLS 媒体分片的持久化描述。每个分片完成后对应缓存文件保留在 `parts/<taskID>/`，支持暂停续传。
public struct GoSpeedHLSResource: Codable, Equatable, Sendable {
    public var url: String
    public var rangeOffset: Int64?
    public var rangeLength: Int64?
    public var completedBytes: Int64?
    public var isFinished: Bool?

    public init(url: String, rangeOffset: Int64? = nil, rangeLength: Int64? = nil, completedBytes: Int64? = nil, isFinished: Bool? = nil) {
        self.url = url
        self.rangeOffset = rangeOffset
        self.rangeLength = rangeLength
        self.completedBytes = completedBytes
        self.isFinished = isFinished
    }
}

public struct GoSpeedHLSKey: Codable, Equatable, Sendable {
    public var method: String
    public var uri: String?
    public var ivHex: String?

    public init(method: String, uri: String? = nil, ivHex: String? = nil) {
        self.method = method
        self.uri = uri
        self.ivHex = ivHex
    }
}

public struct GoSpeedHLSPlan: Codable, Equatable, Sendable {
    /// `ts`：MPEG-TS 直接拼接；`fmp4`：初始化段 + 媒体分片拼接。
    public var container: String
    public var playlistURL: String
    public var initSegment: GoSpeedHLSResource?
    public var initFinished: Bool?
    public var segments: [GoSpeedHLSResource]
    public var keys: [GoSpeedHLSKey?]?
    public var totalDuration: Double?
    public var merged: Bool?

    public var totalSegments: Int { segments.count }
    public var finishedSegments: Int { segments.filter { $0.isFinished == true }.count }
}

private actor GoSpeedHLSKeyCache {
    private var values: [String: Data] = [:]

    func value(for uri: String) -> Data? { values[uri] }

    func store(_ data: Data, for uri: String) { values[uri] = data }
}

public struct GoSpeedDownloadTask: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var urlString: String
    public var fileName: String
    public var totalBytes: Int64
    public var downloadedBytes: Int64
    public var state: GoSpeedDownloadState
    public var message: String
    public var supportsRange: Bool
    public var prepared: Bool
    public var segments: [GoSpeedDownloadSection]?
    public var createdAt: Date
    public var completedAt: Date?
    /// 每任务自定义请求头（覆盖默认 UA / Accept）。
    public var customHeaders: [String: String]?
    /// 每任务代理（http://、https:// 或 socks5://host:port）。
    public var proxyURL: String?
    /// 非空表示该任务为 HLS 分片下载；旧任务 JSON 缺省为 nil，完全向后兼容。
    public var hls: GoSpeedHLSPlan?
    /// 调用方来源（flash / buygua / buygua-image / one / manual / gospeed），旧任务 JSON 缺省为 nil。
    public var sourceTag: String? = nil
    /// 调用方指定成片文件名（可含可无扩展名）；旧任务 JSON 缺省为 nil。
    public var preferredFileName: String? = nil

    public var isHLS: Bool { hls != nil }

    public var progress: Double {
        if let hls, hls.totalSegments > 0, !(hls.merged == true) {
            let initPart = hls.initSegment == nil ? 0.0 : (hls.initFinished == true ? 1.0 : 0.0)
            let done = Double(hls.finishedSegments) + initPart
            let total = Double(hls.totalSegments) + (hls.initSegment == nil ? 0.0 : 1.0)
            return min(1, max(0, done / max(total, 1)))
        }
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(downloadedBytes) / Double(totalBytes)))
    }

    public var fileURL: URL {
        GoSpeedDownloadCenter.downloadsDirectory().appendingPathComponent(fileName)
    }

    public var partsDirectoryURL: URL {
        GoSpeedDownloadCenter.downloadsDirectory()
            .appendingPathComponent("parts", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public var bytesText: String {
        if let hls {
            let done = hls.finishedSegments
            let total = hls.totalSegments
            if hls.merged == true { return "\(total)/\(total) 分片 · \(Self.format(downloadedBytes))" }
            return "\(done)/\(total) 分片" + (downloadedBytes > 0 ? " · \(Self.format(downloadedBytes))" : "")
        }
        if totalBytes > 0 {
            return "\(Self.format(downloadedBytes)) / \(Self.format(totalBytes))"
        }
        return downloadedBytes > 0 ? Self.format(downloadedBytes) : "大小未知"
    }

    private static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

/// 单文件串行写入器：多个 Range 分片各自从不同偏移写入同一个文件。
/// 使用锁同步写入，供 URLSessionDataDelegate 的后台串行回调队列直接写盘，避免每 128KB 创建异步写任务。
private final class GoSpeedRangeFileWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()

    init(handle: FileHandle) {
        self.handle = handle
    }

    func write(_ data: Data, at offset: UInt64) throws {
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: data)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
    }
}

/// 单个 HTTP Range / 单流下载的流式接收器。
/// `URLSessionDataDelegate` 在独立后台串行队列收到块数据，攒满 `bufferSize` 后直接写入文件，
/// 不再逐字节遍历 `URLSession.AsyncBytes`，也不会在逐字节循环里创建大量异步任务。
private final class GoSpeedStreamingTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let writer: GoSpeedRangeFileWriter
    private let bufferSize: Int
    private let startOffset: UInt64
    private let requirePartial: Bool
    private let onProgress: @Sendable (Int64) -> Void
    private let lock = NSLock()

    private var buffer = Data()
    private var writeOffset: UInt64
    private var pendingProgress: Int64 = 0
    private var lastProgressAt: UInt64 = DispatchTime.now().uptimeNanoseconds
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Int64, Error>?
    private var finished = false

    init(
        writer: GoSpeedRangeFileWriter,
        bufferSize: Int,
        startOffset: UInt64,
        requirePartial: Bool,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) {
        self.writer = writer
        self.bufferSize = max(64 * 1024, bufferSize)
        self.startOffset = startOffset
        self.requirePartial = requirePartial
        self.onProgress = onProgress
        self.writeOffset = startOffset
        self.buffer.reserveCapacity(max(64 * 1024, bufferSize))
    }

    func start(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> Int64 {
        let config = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int64, Error>) in
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                let task = session.dataTask(with: request)
                lock.lock()
                if finished {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    session.invalidateAndCancel()
                    return
                }
                self.session = session
                self.task = task
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: { [weak self] in
            self?.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        let task = self.task
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(throwing: CancellationError())
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            fail(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        let accepted = requirePartial ? http.statusCode == 206 : (200...299).contains(http.statusCode)
        guard accepted else {
            fail(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isFinished() else { return }
        buffer.append(data)
        if buffer.count >= bufferSize {
            do {
                try flushBuffer()
            } catch {
                fail(error)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if isFinished() { return }
        if let error {
            fail(error)
            return
        }
        do {
            try flushBuffer()
        } catch {
            fail(error)
            return
        }
        emitProgress(force: true)
        complete(totalWritten: Int64(writeOffset - startOffset))
    }

    private func isFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    private func flushBuffer() throws {
        guard !buffer.isEmpty else { return }
        let chunk = buffer
        buffer.removeAll(keepingCapacity: true)
        let offset = writeOffset
        try writer.write(chunk, at: offset)
        writeOffset += UInt64(chunk.count)
        pendingProgress += Int64(chunk.count)
        emitProgress(force: false)
    }

    private func emitProgress(force: Bool) {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now >= lastProgressAt ? now - lastProgressAt : 0
        guard pendingProgress > 0, force || elapsed >= 200_000_000 else { return }
        let delta = pendingProgress
        pendingProgress = 0
        lastProgressAt = now
        onProgress(delta)
    }

    private func complete(totalWritten: Int64) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation?.resume(returning: totalWritten)
    }

    private func fail(_ error: Error) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        let task = self.task
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(throwing: error)
    }
}

/// HLS 下载计划解析结果。
private struct GoSpeedHLSProbeResult: Sendable {
    let plan: GoSpeedHLSPlan
    let fileName: String
}

@MainActor
public final class GoSpeedDownloadCenter: ObservableObject {
    public static let shared = GoSpeedDownloadCenter()

    @Published public private(set) var tasks: [GoSpeedDownloadTask] = []
    @Published public var inputURL: String = ""
    @Published public var inputHeadersText: String = ""
    @Published public var inputProxyText: String = ""
    @Published public var inputError: String = ""

    private var runners: [UUID: Task<Void, Never>] = [:]
    private var sessions: [UUID: URLSession] = [:]
    private var lastPersistAt = Date.distantPast
    private let connectionCount = 4
    private let flushBufferSize = 512 * 1024
    private let persistQueue = DispatchQueue(label: "com.hzs.mom.gospeed.persist", qos: .utility)

    private var waiters: [UUID: [CheckedContinuation<URL, Error>]] = [:]
    private var progressHandlers: [UUID: @MainActor @Sendable (Double) -> Void] = [:]

    private init() {
        Self.prepareStorage()
        tasks = Self.loadTasks()
        var changed = false
        for index in tasks.indices where tasks[index].state == .downloading || tasks[index].state == .queued {
            tasks[index].state = .paused
            tasks[index].message = "应用上次退出时下载中断，可继续下载"
            changed = true
        }
        if changed { persist(force: true) }
    }

    /// 默认下载目录：App 的 Documents/Downloads（系统「文件」App → 我的 iPhone → MOM → Downloads）。
    public nonisolated static func downloadsDirectory() -> URL {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let directory = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 初始化 GoSpeed 下载目录，并把旧版 Documents/MOM/Downloads 与
    /// Application Support/MOM/Downloads 里的任务与成片一次性迁移到 Documents/Downloads。
    public nonisolated static func prepareStorage() {
        let fm = FileManager.default
        let destination = downloadsDirectory()
        let marker = destination.appendingPathComponent(".gospeed-migrated-v1")
        guard !fm.fileExists(atPath: marker.path) else { return }
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        var legacyDirectories: [URL] = []
        if let documents {
            legacyDirectories.append(
                documents.appendingPathComponent("MOM", isDirectory: true).appendingPathComponent("Downloads", isDirectory: true)
            )
        }
        if let support {
            legacyDirectories.append(
                support.appendingPathComponent("MOM", isDirectory: true).appendingPathComponent("Downloads", isDirectory: true)
            )
        }
        for legacy in legacyDirectories where legacy.standardizedFileURL.path != destination.standardizedFileURL.path {
            guard let items = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil), !items.isEmpty else { continue }
            for item in items {
                let target = destination.appendingPathComponent(item.lastPathComponent)
                if fm.fileExists(atPath: target.path) { continue }
                try? fm.moveItem(at: item, to: target)
            }
        }
        _ = fm.createFile(atPath: marker.path, contents: Data("goSpeed".utf8))
    }

    private nonisolated static func tasksURL() -> URL {
        downloadsDirectory().appendingPathComponent("download-tasks.json")
    }

    private static func loadTasks() -> [GoSpeedDownloadTask] {
        guard let data = try? Data(contentsOf: tasksURL()) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([GoSpeedDownloadTask].self, from: data)) ?? []
    }

    private func persist(force: Bool = false) {
        let now = Date()
        if !force, now.timeIntervalSince(lastPersistAt) < 0.8 { return }
        lastPersistAt = now
        let snapshot = tasks
        let url = Self.tasksURL()
        persistQueue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.withoutEscapingSlashes]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: 对外操作

    public func submitInput() {
        let trimmed = inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            inputError = trimmed.lowercased().hasPrefix("magnet:")
                ? "当前版本先接入 HTTP/HTTPS 与 HLS；磁力 / ed2k 需要 BitTorrent / ed2k 协议内核，暂未移植"
                : "请输入有效的 http/https 下载地址（支持 m3u8）"
            return
        }
        var headers: [String: String] = [:]
        for line in inputHeadersText.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty, let colon = trimmedLine.firstIndex(of: ":") else { continue }
            let key = trimmedLine[..<colon].trimmingCharacters(in: .whitespaces)
            let value = trimmedLine[trimmedLine.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !value.isEmpty { headers[key] = value }
        }
        let proxy = inputProxyText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !proxy.isEmpty && Self.parseProxy(proxy) == nil {
            inputError = "代理格式应为 http://host:port、https://host:port 或 socks5://host:port"
            return
        }
        inputError = ""
        inputURL = ""
        add(url: url, headers: headers, proxyURL: proxy.isEmpty ? nil : proxy)
    }

    @discardableResult
    public func add(
        url: URL,
        headers: [String: String] = [:],
        proxyURL: String? = nil,
        fileName: String? = nil,
        tag: String = "general"
    ) -> UUID {
        Self.prepareStorage()
        // 重新添加相同 URL 且已有活跃任务时直接复用，避免重复下载。
        if let existing = tasks.first(where: { $0.urlString == url.absoluteString && $0.state != .failed && $0.state != .completed }) {
            if existing.state == .paused { resume(existing.id) }
            return existing.id
        }
        let preferred = Self.cleanPreferredName(fileName)
        let provisionalName = Self.resolvedFileName(preferred: preferred, fallback: Self.suggestedFileName(from: url))
        let task = GoSpeedDownloadTask(
            id: UUID(),
            urlString: url.absoluteString,
            fileName: provisionalName,
            totalBytes: 0,
            downloadedBytes: 0,
            state: .queued,
            message: "准备下载…",
            supportsRange: false,
            prepared: false,
            segments: nil,
            createdAt: Date(),
            completedAt: nil,
            customHeaders: headers.isEmpty ? nil : headers,
            proxyURL: proxyURL,
            hls: nil,
            sourceTag: tag,
            preferredFileName: preferred
        )
        tasks.insert(task, at: 0)
        persist(force: true)
        launch(task.id)
        return task.id
    }

    /// 所有业务下载的统一入口：调用 GoSpeed 引擎下载到本地 Documents/Downloads 并等待成片 URL。
    /// 进度回调与 `tasks` 发布同步在主线程触发。
    public func download(
        url: URL,
        headers: [String: String] = [:],
        proxyURL: String? = nil,
        fileName: String? = nil,
        tag: String = "general",
        progress: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        Self.prepareStorage()
        let id = add(url: url, headers: headers, proxyURL: proxyURL, fileName: fileName, tag: tag)
        if let progress { progressHandlers[id] = progress }
        if let task = tasks.first(where: { $0.id == id }) {
            if task.state == .completed {
                progressHandlers[id] = nil
                progress?(1.0)
                return task.fileURL
            }
            if task.state == .failed {
                progressHandlers[id] = nil
                throw GoSpeedDownloadError.failed(task.message)
            }
            progress?(task.progress)
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            waiters[id, default: []].append(continuation)
        }
    }

    public func pause(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        guard tasks[index].state == .downloading || tasks[index].state == .queued else { return }
        tasks[index].state = .paused
        tasks[index].message = tasks[index].isHLS ? "已暂停（HLS 分片缓存保留，可继续）" : "已暂停"
        runners[id]?.cancel()
        runners[id] = nil
        sessions[id]?.invalidateAndCancel()
        sessions[id] = nil
        persist(force: true)
    }

    public func resume(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        guard tasks[index].state == .paused || tasks[index].state == .failed else { return }
        tasks[index].state = .queued
        tasks[index].message = "准备继续…"
        tasks[index].completedAt = nil
        persist(force: true)
        launch(id)
    }

    public func retry(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        guard tasks[index].state == .failed else { return }
        tasks[index].state = .queued
        tasks[index].message = "准备重试…"
        persist(force: true)
        launch(id)
    }

    public func delete(_ id: UUID, removeFile: Bool = false) {
        runners[id]?.cancel()
        runners[id] = nil
        sessions[id]?.invalidateAndCancel()
        sessions[id] = nil
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let task = tasks.remove(at: index)
        if removeFile || task.state != .completed {
            try? FileManager.default.removeItem(at: task.fileURL)
        }
        try? FileManager.default.removeItem(at: task.partsDirectoryURL)
        persist(force: true)
        failWaiters(id: id, message: "下载任务已删除")
    }

    public func clearCompleted() {
        for task in tasks where task.state == .completed {
            runners[task.id]?.cancel()
            runners[task.id] = nil
            sessions[task.id]?.invalidateAndCancel()
            sessions[task.id] = nil
            try? FileManager.default.removeItem(at: task.partsDirectoryURL)
        }
        tasks.removeAll { $0.state == .completed }
        persist(force: true)
    }

    // MARK: 执行

    private func launch(_ id: UUID) {
        guard runners[id] == nil else { return }
        runners[id] = Task { [weak self] in
            guard let self else { return }
            await self.execute(id)
        }
    }

    private func execute(_ id: UUID) async {
        guard let startIndex = tasks.firstIndex(where: { $0.id == id }) else { return }
        guard let url = URL(string: tasks[startIndex].urlString) else {
            fail(id, message: "下载地址无效")
            return
        }
        let headers = tasks[startIndex].customHeaders ?? [:]
        let proxyURL = tasks[startIndex].proxyURL
        let session = Self.makeSession(proxyURL: proxyURL)
        sessions[id] = session
        tasks[startIndex].state = .downloading
        tasks[startIndex].message = tasks[startIndex].prepared ? "正在连接…" : "正在解析下载信息…"
        persist(force: true)

        do {
            let looksLikeHLS = Self.looksLikeHLS(url: url)
            if !tasks[startIndex].prepared, looksLikeHLS {
                let probe = try await Self.probeHLS(url: url, headers: headers, session: session)
                guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
                guard tasks[idx].state == .downloading else { return }
                let name = uniqueFileName(
                    Self.hlsFileName(plan: probe.plan, sourceURL: url, preferredBase: tasks[idx].preferredFileName),
                    excluding: id
                )
                tasks[idx].fileName = name
                tasks[idx].hls = probe.plan
                tasks[idx].prepared = true
                tasks[idx].supportsRange = false
                tasks[idx].downloadedBytes = 0
                tasks[idx].totalBytes = 0
                tasks[idx].message = "正在下载 HLS 分片（\(probe.plan.totalSegments) 个，4 并发）…"
                persist(force: true)
            } else if !tasks[startIndex].prepared {
                let probe = try await Self.probe(url, headers: headers, session: session)
                guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
                guard tasks[idx].state == .downloading else { return }
                if probe.isHLS, let hlsPlan = probe.hlsPlan {
                    let name = uniqueFileName(
                        Self.hlsFileName(plan: hlsPlan, sourceURL: url, preferredBase: tasks[idx].preferredFileName),
                        excluding: id
                    )
                    tasks[idx].fileName = name
                    tasks[idx].hls = hlsPlan
                    tasks[idx].prepared = true
                    tasks[idx].supportsRange = false
                    tasks[idx].message = "正在下载 HLS 分片（\(hlsPlan.totalSegments) 个，4 并发）…"
                } else {
                    let name = uniqueFileName(
                        Self.resolvedFileName(preferred: tasks[idx].preferredFileName, fallback: probe.fileName),
                        excluding: id
                    )
                    tasks[idx].fileName = name
                    tasks[idx].totalBytes = max(0, probe.totalBytes)
                    tasks[idx].supportsRange = probe.acceptsRanges && probe.totalBytes > 0
                    tasks[idx].prepared = true
                    tasks[idx].downloadedBytes = 0
                    if tasks[idx].supportsRange {
                        tasks[idx].segments = Self.makeSections(total: probe.totalBytes, count: connectionCount)
                    }
                    tasks[idx].message = tasks[idx].supportsRange ? "正在多连接下载…" : "服务器不支持分段，使用单连接下载…"
                }
                persist(force: true)
            } else if let hls = tasks[startIndex].hls, hls.merged == true {
                // 已合并但状态被意外重置：重新检查输出文件。
                if FileManager.default.fileExists(atPath: tasks[startIndex].fileURL.path) {
                    finish(id)
                    return
                }
            }

            guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
            guard tasks[idx].state == .downloading else { return }
            let snapshot = tasks[idx]

            if let hls = snapshot.hls {
                let keyCache = GoSpeedHLSKeyCache()
                try await downloadHLS(taskID: id, plan: hls, fileURL: snapshot.fileURL, headers: headers, session: session, partsDirectory: snapshot.partsDirectoryURL, keyCache: keyCache)
            } else {
                let fileURL = snapshot.fileURL
                let fm = FileManager.default
                if fm.fileExists(atPath: fileURL.path), !snapshot.supportsRange {
                    try? fm.removeItem(at: fileURL)
                }
                if !fm.fileExists(atPath: fileURL.path) {
                    fm.createFile(atPath: fileURL.path, contents: nil)
                }
                if !snapshot.supportsRange, let progressIndex = tasks.firstIndex(where: { $0.id == id }) {
                    tasks[progressIndex].downloadedBytes = 0
                }
                let handle = try FileHandle(forWritingTo: fileURL)
                if snapshot.supportsRange {
                    try handle.truncate(atOffset: UInt64(max(0, snapshot.totalBytes)))
                }
                let writer = GoSpeedRangeFileWriter(handle: handle)

                var transferred: Int64 = 0
                if snapshot.supportsRange, let initialSections = snapshot.segments, !initialSections.isEmpty {
                    let bufferChunk = flushBufferSize
                    let progressSink = self
                    try await withThrowingTaskGroup(of: Int64.self) { group in
                        for sectionIndex in initialSections.indices {
                            let section = initialSections[sectionIndex]
                            guard !section.isFinished else { continue }
                            group.addTask(priority: .utility) {
                                try await Self.downloadSection(
                                    url: url,
                                    section: section,
                                    writer: writer,
                                    bufferSize: bufferChunk,
                                    headers: headers,
                                    session: session
                                ) { delta in
                                    Task { @MainActor in
                                        progressSink.addProgress(id: id, section: sectionIndex, delta: delta)
                                    }
                                }
                            }
                        }
                        for try await count in group {
                            transferred += count
                        }
                    }
                } else {
                    if !snapshot.prepared || snapshot.state != .downloading {
                        writer.close()
                        return
                    }
                    let progressSink = self
                    transferred = try await Self.downloadSingleStream(
                        url: url,
                        writer: writer,
                        bufferSize: flushBufferSize,
                        expectedTotal: snapshot.totalBytes,
                        headers: headers,
                        session: session
                    ) { delta in
                        Task { @MainActor in
                            progressSink.addProgress(id: id, section: nil, delta: delta)
                        }
                    }
                }
                writer.close()
                if !snapshot.supportsRange, transferred > 0, let doneIndex = tasks.firstIndex(where: { $0.id == id }) {
                    tasks[doneIndex].downloadedBytes = transferred
                }
            }

            guard let finalIndex = tasks.firstIndex(where: { $0.id == id }), tasks[finalIndex].state == .downloading else { return }
            if tasks[finalIndex].hls != nil {
                try? FileManager.default.removeItem(at: tasks[finalIndex].partsDirectoryURL)
            }
            tasks[finalIndex].state = .completed
            if tasks[finalIndex].totalBytes > 0 {
                tasks[finalIndex].downloadedBytes = tasks[finalIndex].totalBytes
            }
            if let hls = tasks[finalIndex].hls {
                var updated = hls
                updated.merged = true
                tasks[finalIndex].hls = updated
                tasks[finalIndex].downloadedBytes = max(tasks[finalIndex].downloadedBytes, Self.fileSize(tasks[finalIndex].fileURL))
                tasks[finalIndex].totalBytes = tasks[finalIndex].downloadedBytes
            }
            tasks[finalIndex].message = "下载完成"
            tasks[finalIndex].completedAt = Date()
            runners[id] = nil
            sessions[id]?.finishTasksAndInvalidate()
            sessions[id] = nil
            let completedURL = tasks[finalIndex].fileURL
            persist(force: true)
            completeWaiters(id: id, url: completedURL)
        } catch is CancellationError {
            sessions[id]?.invalidateAndCancel()
            sessions[id] = nil
            return
        } catch {
            if Task.isCancelled {
                sessions[id]?.invalidateAndCancel()
                sessions[id] = nil
                return
            }
            guard let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].state == .downloading else { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            fail(id, message: error.localizedDescription)
        }
    }

    private func finish(_ id: UUID) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].state = .completed
        tasks[idx].message = "下载完成"
        tasks[idx].completedAt = Date()
        runners[id] = nil
        sessions[id]?.finishTasksAndInvalidate()
        sessions[id] = nil
        let completedURL = tasks[idx].fileURL
        persist(force: true)
        completeWaiters(id: id, url: completedURL)
    }

    private func fail(_ id: UUID, message: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].state = .failed
        tasks[idx].message = "下载失败：\(message)"
        runners[id] = nil
        sessions[id]?.invalidateAndCancel()
        sessions[id] = nil
        persist(force: true)
        failWaiters(id: id, message: "下载失败：\(message)")
    }

    private func completeWaiters(id: UUID, url: URL) {
        progressHandlers[id]?(1.0)
        progressHandlers[id] = nil
        let list = waiters.removeValue(forKey: id) ?? []
        for continuation in list {
            continuation.resume(returning: url)
        }
    }

    private func failWaiters(id: UUID, message: String) {
        progressHandlers[id] = nil
        let list = waiters.removeValue(forKey: id) ?? []
        for continuation in list {
            continuation.resume(throwing: GoSpeedDownloadError.failed(message))
        }
    }

    private func addProgress(id: UUID, section: Int?, delta: Int64) {
        guard delta > 0, let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        guard tasks[idx].state == .downloading else { return }
        if let section, var segments = tasks[idx].segments, segments.indices.contains(section) {
            let maxDelta = max(0, segments[section].length - segments[section].completed)
            segments[section].completed += min(delta, maxDelta)
            tasks[idx].segments = segments
            tasks[idx].downloadedBytes = segments.reduce(0) { $0 + $1.completed }
        } else {
            tasks[idx].downloadedBytes += delta
        }
        if let handler = progressHandlers[id] {
            handler(tasks[idx].progress)
        }
        persist()
    }

    // MARK: - HLS 执行

    private func downloadHLS(
        taskID id: UUID,
        plan: GoSpeedHLSPlan,
        fileURL: URL,
        headers: [String: String],
        session: URLSession,
        partsDirectory: URL,
        keyCache: GoSpeedHLSKeyCache
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: partsDirectory, withIntermediateDirectories: true)
        var currentPlan = plan
        if currentPlan.merged == true {
            currentPlan.merged = false
            if let idx = tasks.firstIndex(where: { $0.id == id }) { tasks[idx].hls = currentPlan }
        }

        // 初始化段（fMP4）。
        if let initSeg = plan.initSegment {
            let initURL = initSeg.url
            let partURL = partsDirectory.appendingPathComponent("init.part")
            let existing = Self.fileSize(partURL)
            let expected = initSeg.rangeLength
            let alreadyDone = plan.initFinished == true && existing > 0 && (expected == nil || existing == expected!)
            if !alreadyDone {
                let data = try await Self.fetchResource(initSeg, headers: headers, session: session)
                try data.write(to: partURL, options: .atomic)
                if let idx = tasks.firstIndex(where: { $0.id == id }), var hls = tasks[idx].hls {
                    hls.initFinished = true
                    tasks[idx].hls = hls
                    tasks[idx].downloadedBytes += Int64(data.count)
                    tasks[idx].message = "正在下载 HLS 分片（0/\(hls.totalSegments)）…"
                    if let handler = progressHandlers[id] { handler(tasks[idx].progress) }
                    persist(force: true)
                }
            } else if let idx = tasks.firstIndex(where: { $0.id == id }), var hls = tasks[idx].hls, hls.initFinished != true {
                hls.initFinished = true
                tasks[idx].hls = hls
                persist()
            }
            _ = initURL
        }

        // 4 并发分批下载。
        let allIndices = Array(plan.segments.indices)
        for batchStart in stride(from: 0, to: allIndices.count, by: connectionCount) {
            try Task.checkCancellation()
            let batchEnd = min(batchStart + connectionCount, allIndices.count)
            let batch = Array(allIndices[batchStart..<batchEnd])
            let keyMap: [Int: GoSpeedHLSKey] = Dictionary(uniqueKeysWithValues: (plan.keys ?? []).enumerated().compactMap { item in item.element.map { (item.offset, $0) } })
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in batch {
                    let segment = plan.segments[index]
                    let key = keyMap[index]
                    group.addTask(priority: .utility) {
                        if segment.isFinished == true {
                            let partURL = partsDirectory.appendingPathComponent(String(format: "seg-%06d.part", index))
                            if FileManager.default.fileExists(atPath: partURL.path) { return }
                        }
                        let data = try await Self.fetchResource(segment, headers: headers, session: session)
                        var output = data
                        if let key, key.method.uppercased() == "AES-128" {
                            output = try await Self.decryptSegment(data: data, key: key, sequence: index, headers: headers, session: session, keyCache: keyCache)
                        }
                        let partURL = partsDirectory.appendingPathComponent(String(format: "seg-%06d.part", index))
                        try output.write(to: partURL, options: .atomic)
                        let byteCount = Int64(output.count)
                        await self.markHLSSegment(taskID: id, index: index, bytes: byteCount)
                    }
                }
                try await group.waitForAll()
            }
        }

        // 合并：init + 分片顺序写入最终文件。
        try Task.checkCancellation()
        if fm.fileExists(atPath: fileURL.path) { try? fm.removeItem(at: fileURL) }
        fm.createFile(atPath: fileURL.path, contents: nil)
        let outputHandle = try FileHandle(forWritingTo: fileURL)
        defer { try? outputHandle.close() }
        var outputOffset: UInt64 = 0
        if let initSeg = plan.initSegment {
            let initURL = partsDirectory.appendingPathComponent("init.part")
            if fm.fileExists(atPath: initURL.path) {
                try Self.appendFile(initURL, to: outputHandle, offset: &outputOffset)
            }
            _ = initSeg
        }
        for index in plan.segments.indices {
            try Task.checkCancellation()
            let partURL = partsDirectory.appendingPathComponent(String(format: "seg-%06d.part", index))
            guard fm.fileExists(atPath: partURL.path) else {
                throw NSError(domain: "MOM.Download", code: 410, userInfo: [NSLocalizedDescriptionKey: "HLS 分片 \(index + 1) 缓存缺失，请重试"])
            }
            try Self.appendFile(partURL, to: outputHandle, offset: &outputOffset)
        }
        if let idx = tasks.firstIndex(where: { $0.id == id }), var hls = tasks[idx].hls {
            hls.merged = true
            tasks[idx].hls = hls
            tasks[idx].downloadedBytes = Int64(outputOffset)
            tasks[idx].totalBytes = Int64(outputOffset)
            persist(force: true)
        }
    }

    private func markHLSSegment(taskID id: UUID, index: Int, bytes: Int64) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }), var hls = tasks[idx].hls else { return }
        guard hls.segments.indices.contains(index) else { return }
        hls.segments[index].isFinished = true
        hls.segments[index].completedBytes = bytes
        tasks[idx].hls = hls
        tasks[idx].downloadedBytes += bytes
        tasks[idx].message = "正在下载 HLS 分片（\(hls.finishedSegments)/\(hls.totalSegments)）…"
        if let handler = progressHandlers[id] { handler(tasks[idx].progress) }
        persist()
    }

    private static func appendFile(_ fileURL: URL, to handle: FileHandle, offset: inout UInt64) throws {
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        while true {
            try Task.checkCancellation()
            let chunk = try input.read(upToCount: flushBufferSizeStatic) ?? Data()
            if chunk.isEmpty { break }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: chunk)
            offset += UInt64(chunk.count)
        }
    }

    private nonisolated static let flushBufferSizeStatic = 128 * 1024

    // MARK: - HLS 解析

    private nonisolated static func looksLikeHLS(url: URL) -> Bool {
        let lower = url.path.lowercased()
        return lower.hasSuffix(".m3u8") || lower.hasSuffix(".m3u")
    }

    private nonisolated static func hlsFileName(plan: GoSpeedHLSPlan, sourceURL: URL, preferredBase: String? = nil) -> String {
        let ext = plan.container == "fmp4" ? "mp4" : "ts"
        var base: String
        if let preferredBase, !preferredBase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let ns = preferredBase as NSString
            base = ns.deletingPathExtension
            if base.isEmpty { base = preferredBase }
        } else {
            let ns = suggestedFileName(from: sourceURL) as NSString
            base = ns.deletingPathExtension
        }
        if base.isEmpty { base = "hls-\(Int(Date().timeIntervalSince1970))" }
        return "\(base).\(ext)"
    }

    private static func probeHLS(url: URL, headers: [String: String], session: URLSession) async throws -> GoSpeedHLSProbeResult {
        let playlistText = try await fetchText(url: url, headers: headers, session: session)
        var resolvedURL = url
        var text = playlistText
        // 主列表：选带宽最高的一路媒体列表。
        if text.contains("#EXT-X-STREAM-INF") {
            let variant = try parseMasterPlaylist(text: text, baseURL: url)
            resolvedURL = variant
            text = try await fetchText(url: resolvedURL, headers: headers, session: session)
        }
        let plan = try parseMediaPlaylist(text: text, baseURL: resolvedURL)
        guard !plan.segments.isEmpty else {
            throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS 播放列表没有可下载分片"])
        }
        return GoSpeedHLSProbeResult(plan: plan, fileName: hlsFileName(plan: plan, sourceURL: url))
    }

    private static func fetchText(url: URL, headers: [String: String], session: URLSession) async throws -> String {
        var request = defaultRequest(url: url, headers: headers)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw URLError(.cannotDecodeRawData)
        }
        return text
    }

    private static func parseMasterPlaylist(text: String, baseURL: URL) throws -> URL {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var best: (bandwidth: Int, url: URL)?
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                let bandwidth = attribute(in: line, key: "BANDWIDTH").flatMap { Int($0) } ?? 0
                var next = index + 1
                while next < lines.count {
                    let candidate = lines[next]
                    if !candidate.isEmpty && !candidate.hasPrefix("#") {
                        if let url = URL(string: candidate, relativeTo: baseURL)?.absoluteURL {
                            if best == nil || bandwidth > best!.bandwidth { best = (bandwidth, url) }
                        }
                        break
                    }
                    next += 1
                }
            }
            index += 1
        }
        guard let best else {
            throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS 主列表没有可用媒体列表"])
        }
        return best.url
    }

    private static func parseMediaPlaylist(text: String, baseURL: URL) throws -> GoSpeedHLSPlan {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var segments: [GoSpeedHLSResource] = []
        var keys: [Int: GoSpeedHLSKey] = [:]
        var pendingKey: GoSpeedHLSKey?
        var pendingDuration: Double?
        var pendingRange: (offset: Int64?, length: Int64)?
        var pendingMap: GoSpeedHLSResource?
        var endList = false
        var totalDuration: Double = 0
        var segmentIndex = 0
        var lastRangeEnd: Int64 = 0
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#EXT-X-ENDLIST") {
                endList = true
                continue
            }
            if line.hasPrefix("#EXT-X-KEY") {
                let method = attribute(in: line, key: "METHOD") ?? "NONE"
                let uri = attribute(in: line, key: "URI")
                let iv = attribute(in: line, key: "IV")
                if method.uppercased() == "NONE" {
                    pendingKey = nil
                } else if method.uppercased() == "AES-128" {
                    guard let uri, let keyURL = URL(string: uri, relativeTo: baseURL)?.absoluteURL else {
                        throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS AES-128 缺少 key URI"])
                    }
                    pendingKey = GoSpeedHLSKey(method: "AES-128", uri: keyURL.absoluteString, ivHex: iv)
                } else {
                    throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "暂不支持 HLS 加密方式 \(method)"])
                }
                continue
            }
            if line.hasPrefix("#EXT-X-MAP") {
                let uri = attribute(in: line, key: "URI") ?? ""
                guard let mapURL = URL(string: uri, relativeTo: baseURL)?.absoluteURL else {
                    throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS 初始化段地址无效"])
                }
                let range = parseRange(attribute(in: line, key: "BYTERANGE"))
                pendingMap = GoSpeedHLSResource(url: mapURL.absoluteString, rangeOffset: range?.offset, rangeLength: range?.length)
                continue
            }
            if line.hasPrefix("#EXTINF") {
                let body = line.replacingOccurrences(of: "#EXTINF:", with: "")
                let durationText = body.split(separator: ",").first.map(String.init) ?? ""
                pendingDuration = Double(durationText.trimmingCharacters(in: .whitespaces))
                totalDuration += pendingDuration ?? 0
                continue
            }
            if line.hasPrefix("#EXT-X-BYTERANGE") {
                let value = line.replacingOccurrences(of: "#EXT-X-BYTERANGE:", with: "").trimmingCharacters(in: .whitespaces)
                let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
                if let length = Int64(parts.first ?? "") {
                    if parts.count > 1, let offset = Int64(parts[1]) {
                        pendingRange = (offset, length)
                    } else {
                        pendingRange = (lastRangeEnd, length)
                    }
                }
                continue
            }
            if line.hasPrefix("#") { continue }
            // 普通分片 URI。
            guard let segURL = URL(string: line, relativeTo: baseURL)?.absoluteURL else { continue }
            if let pendingKey, pendingKey.method.uppercased() == "AES-128" {
                keys[segmentIndex] = pendingKey
            } else {
                keys[segmentIndex] = nil
            }
            let range = pendingRange
            segments.append(GoSpeedHLSResource(url: segURL.absoluteString, rangeOffset: range?.offset, rangeLength: range?.length, completedBytes: 0, isFinished: false))
            if let range { lastRangeEnd = (range.offset ?? 0) + range.length } else { lastRangeEnd = 0 }
            segmentIndex += 1
            pendingDuration = nil
            pendingRange = nil
        }
        guard endList else {
            throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "播放列表没有 #EXT-X-ENDLIST，直播流不支持下载"])
        }
        let hasAnyKey = !keys.isEmpty
        let keyList: [GoSpeedHLSKey?]? = hasAnyKey ? (0..<segmentIndex).map { keys[$0] } : nil
        let container = pendingMap != nil ? "fmp4" : "ts"
        let plan = GoSpeedHLSPlan(
            container: container,
            playlistURL: baseURL.absoluteString,
            initSegment: pendingMap,
            initFinished: pendingMap == nil ? nil : false,
            segments: segments,
            keys: keyList,
            totalDuration: totalDuration,
            merged: false
        )
        return plan
    }

    private static func parseRange(_ value: String?) -> (offset: Int64?, length: Int64)? {
        guard let value else { return nil }
        let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
        guard let length = Int64(parts.first ?? "") else { return nil }
        if parts.count > 1, let offset = Int64(parts[1]) { return (offset, length) }
        return (nil, length)
    }

    private static func attribute(in line: String, key: String) -> String? {
        // 解析 KEY=VALUE，VALUE 可能是带引号字符串或裸数字。
        let pattern = "(?:^|,|:)\\s*\(NSRegularExpression.escapedPattern(for: key))\\s*=\\s*(\"[^\"]*\"|[^,]*)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        var value = String(line[range]).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func fetchResource(_ resource: GoSpeedHLSResource, headers: [String: String], session: URLSession) async throws -> Data {
        guard let url = URL(string: resource.url) else { throw URLError(.badURL) }
        var requestHeaders = headers
        if let offset = resource.rangeOffset, let length = resource.rangeLength {
            requestHeaders["Range"] = "bytes=\(offset)-\(offset + length - 1)"
        }
        let request = defaultRequest(url: url, headers: requestHeaders)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if resource.rangeLength != nil {
            guard http.statusCode == 206 else { throw URLError(.badServerResponse) }
        } else {
            guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        }
        if let length = resource.rangeLength, data.count < Int(length) {
            throw URLError(.cannotDecodeContentData)
        }
        return data
    }

    private static func decryptSegment(
        data: Data,
        key: GoSpeedHLSKey,
        sequence: Int,
        headers: [String: String],
        session: URLSession,
        keyCache: GoSpeedHLSKeyCache
    ) async throws -> Data {
        guard let keyURI = key.uri, let keyURL = URL(string: keyURI) else {
            throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS 加密分片缺少密钥地址"])
        }
        let keyData: Data
        if let cached = await keyCache.value(for: keyURI) {
            keyData = cached
        } else {
            let request = defaultRequest(url: keyURL, headers: headers)
            let (fetched, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), fetched.count == 16 else {
                throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS AES-128 密钥获取失败"])
            }
            keyData = fetched
            await keyCache.store(fetched, for: keyURI)
        }
        let ivData = parseIV(hex: key.ivHex, sequence: sequence)
        return try aes128CBCDecrypt(data: data, key: keyData, iv: ivData)
    }

    private static func parseIV(hex: String?, sequence: Int) -> Data {
        if var text = hex?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            if text.lowercased().hasPrefix("0x") { text = String(text.dropFirst(2)) }
            if text.count < 32 { text = String(repeating: "0", count: 32 - text.count) + text }
            var bytes: [UInt8] = []
            var index = text.startIndex
            while index < text.endIndex {
                let next = text.index(index, offsetBy: 2)
                if let byte = UInt8(text[index..<next], radix: 16) { bytes.append(byte) }
                index = next
            }
            if bytes.count == 16 { return Data(bytes) }
        }
        var be = UInt64(sequence).bigEndian
        // RFC 8216：未显式给 IV 时使用 128 位大端序列号，高 64 位补 0。
        return Data(count: 8) + Data(bytes: &be, count: 8)
    }

    private static func aes128CBCDecrypt(data: Data, key: Data, iv: Data) throws -> Data {
        guard !data.isEmpty, data.count % 16 == 0, key.count == 16, iv.count == 16 else {
            throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS AES-128 分片长度或密钥无效"])
        }
        #if canImport(CommonCrypto)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            let outPtr = outBytes.bindMemory(to: UInt8.self).baseAddress
            return data.withUnsafeBytes { dataBytes -> CCCryptorStatus in
                key.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                    iv.withUnsafeBytes { ivBytes -> CCCryptorStatus in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, kCCKeySizeAES128,
                            ivBytes.baseAddress,
                            dataBytes.baseAddress, data.count,
                            outPtr, outCapacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "HLS AES-128 解密失败（\(status)）"])
        }
        out.removeSubrange(moved..<out.count)
        return out
        #else
        throw NSError(domain: "MOM.Download", code: 422, userInfo: [NSLocalizedDescriptionKey: "当前平台缺少 CommonCrypto，无法解密 HLS AES-128"])
        #endif
    }

    // MARK: 网络

    private struct ProbeResult: Sendable {
        let fileName: String
        let totalBytes: Int64
        let acceptsRanges: Bool
        let isHLS: Bool
        let hlsPlan: GoSpeedHLSPlan?
    }

    private nonisolated static func defaultRequest(url: URL, method: String = "GET", headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        // 先用调用方提供的 UA / Accept，再补默认值，避免 setValue 顺序覆盖自定义值。
        var merged = headers
        if !merged.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            merged["User-Agent"] = "MOM/1.0 (iOS; NativeDownloader)"
        }
        if !merged.keys.contains(where: { $0.lowercased() == "accept" }) {
            merged["Accept"] = "*/*"
        }
        for (key, value) in merged { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    private nonisolated static func makeSession(proxyURL: String?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let proxyURL, let dictionary = proxyDictionary(from: proxyURL) {
            configuration.connectionProxyDictionary = dictionary
        }
        configuration.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: configuration)
    }

    private nonisolated static func parseProxy(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        guard ["http", "https", "socks5", "socks5h", "socks"].contains(scheme) else { return nil }
        guard url.port != nil else { return nil }
        return url
    }

    private nonisolated static func proxyDictionary(from raw: String) -> [AnyHashable: Any]? {
        guard let url = parseProxy(raw), let host = url.host, let port = url.port else { return nil }
        let scheme = url.scheme?.lowercased() ?? "http"
        var dict: [AnyHashable: Any] = [:]
        // 这些键在 iOS SDK 中以 CFNetwork 常量名标记为 macOS-only，但连接代理字典接受同样的字符串键。
        if scheme.hasPrefix("socks") {
            dict["SOCKSEnable"] = 1
            dict["SOCKSProxy"] = host
            dict["SOCKSPort"] = port
        } else {
            dict["HTTPEnable"] = 1
            dict["HTTPProxy"] = host
            dict["HTTPPort"] = port
            if scheme == "https" {
                dict["HTTPSEnable"] = 1
                dict["HTTPSProxy"] = host
                dict["HTTPSPort"] = port
            }
        }
        return dict
    }

    private static func probe(_ url: URL, headers: [String: String] = [:], session: URLSession) async throws -> ProbeResult {
        var finalURL = url
        var totalBytes: Int64 = 0
        var acceptsRanges = false
        var contentType = ""
        var disposition = ""
        var headStatus = 0

        var headRequest = defaultRequest(url: url, method: "HEAD", headers: headers)
        headRequest.timeoutInterval = 25
        if let (_, response) = try? await session.data(for: headRequest), let http = response as? HTTPURLResponse {
            headStatus = http.statusCode
            finalURL = http.url ?? url
            contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            disposition = http.value(forHTTPHeaderField: "Content-Disposition") ?? ""
            totalBytes = max(0, Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0)
            acceptsRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes") && totalBytes > 0
        }
        // HEAD 不可用、长度未知或内容类型无法判断时，只用 Range: bytes=0-0 探测响应头，绝不拉取整个文件。
        if headStatus == 405 || headStatus == 403 || totalBytes == 0 || contentType.isEmpty {
            var probeHeaders = headers
            probeHeaders["Range"] = "bytes=0-0"
            let rangeRequest = defaultRequest(url: finalURL, headers: probeHeaders)
            if let (probeData, response) = try? await session.data(for: rangeRequest), let http = response as? HTTPURLResponse {
                if contentType.isEmpty { contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased() }
                if disposition.isEmpty { disposition = http.value(forHTTPHeaderField: "Content-Disposition") ?? "" }
                if http.statusCode == 206,
                   let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                   let slash = contentRange.lastIndex(of: "/"),
                   let total = Int64(contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces)) {
                    totalBytes = total
                    acceptsRanges = true
                } else if totalBytes == 0 {
                    if http.statusCode == 200, let contentLength = http.value(forHTTPHeaderField: "Content-Length"), let length = Int64(contentLength) {
                        totalBytes = max(0, length)
                    } else if probeData.count <= 1 {
                        totalBytes = 0
                    }
                }
            }
        }
        if contentType.contains("mpegurl") || contentType.contains("m3u8") {
            let hlsProbe = try await probeHLS(url: finalURL, headers: headers, session: session)
            return ProbeResult(fileName: hlsProbe.fileName, totalBytes: 0, acceptsRanges: false, isHLS: true, hlsPlan: hlsProbe.plan)
        }
        let headerName = filename(fromContentDisposition: disposition)
        let urlName = finalURL.lastPathComponent.removingPercentEncoding ?? finalURL.lastPathComponent
        var name = sanitizeFileName(headerName.isEmpty ? urlName : headerName, fallbackURL: finalURL)
        if name.lowercased().hasSuffix(".m3u8") {
            name = (name as NSString).deletingPathExtension + ".ts"
        }
        return ProbeResult(fileName: name, totalBytes: totalBytes, acceptsRanges: acceptsRanges, isHLS: false, hlsPlan: nil)
    }

    private nonisolated static func downloadSection(
        url: URL,
        section: GoSpeedDownloadSection,
        writer: GoSpeedRangeFileWriter,
        bufferSize: Int,
        headers: [String: String],
        session: URLSession,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> Int64 {
        let remainingStart = section.offset + section.completed
        guard remainingStart <= section.end else { return 0 }
        var merged = headers
        merged["Range"] = "bytes=\(remainingStart)-\(section.end)"
        let request = defaultRequest(url: url, headers: merged)
        let transfer = GoSpeedStreamingTransfer(
            writer: writer,
            bufferSize: bufferSize,
            startOffset: UInt64(remainingStart),
            requirePartial: true,
            onProgress: onProgress
        )
        return try await transfer.start(request, configuration: session.configuration)
    }

    private nonisolated static func downloadSingleStream(
        url: URL,
        writer: GoSpeedRangeFileWriter,
        bufferSize: Int,
        expectedTotal: Int64,
        headers: [String: String],
        session: URLSession,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> Int64 {
        var request = defaultRequest(url: url, headers: headers)
        request.timeoutInterval = 300
        let transfer = GoSpeedStreamingTransfer(
            writer: writer,
            bufferSize: bufferSize,
            startOffset: 0,
            requirePartial: false,
            onProgress: onProgress
        )
        return try await transfer.start(request, configuration: session.configuration)
    }

    // MARK: 工具

    private nonisolated static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private static func makeSections(total: Int64, count: Int) -> [GoSpeedDownloadSection] {
        let safeCount = max(1, min(count, Int(total)))
        let base = total / Int64(safeCount)
        let remainder = total % Int64(safeCount)
        var sections: [GoSpeedDownloadSection] = []
        var cursor: Int64 = 0
        for index in 0..<safeCount {
            let length = base + (Int64(index) < remainder ? 1 : 0)
            guard length > 0 else { continue }
            sections.append(GoSpeedDownloadSection(offset: cursor, end: cursor + length - 1, completed: 0))
            cursor += length
        }
        return sections
    }

    private func uniqueFileName(_ raw: String, excluding id: UUID) -> String {
        let fm = FileManager.default
        let directory = Self.downloadsDirectory()
        let used = Set(tasks.filter { $0.id != id }.map(\.fileName))
        let clean = Self.sanitizeFileName(raw, fallbackURL: nil)
        let ns = clean as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        var candidate = clean
        var suffix = 2
        while fm.fileExists(atPath: directory.appendingPathComponent(candidate).path) || used.contains(candidate) {
            candidate = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
            suffix += 1
        }
        return candidate
    }

    private nonisolated static func cleanPreferredName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let clean = sanitizeFileName(trimmed, fallbackURL: nil)
        return clean.isEmpty ? nil : clean
    }

    private nonisolated static func resolvedFileName(preferred: String?, fallback: String) -> String {
        guard let preferred, !preferred.isEmpty else { return fallback }
        let ns = preferred as NSString
        if !ns.pathExtension.isEmpty { return preferred }
        let fallbackExt = (fallback as NSString).pathExtension
        return fallbackExt.isEmpty ? preferred : "\(preferred).\(fallbackExt)"
    }

    private nonisolated static func suggestedFileName(from url: URL) -> String {
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        return sanitizeFileName(name, fallbackURL: url)
    }

    private nonisolated static func sanitizeFileName(_ raw: String, fallbackURL: URL?) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "/" || name == "." {
            name = "download-\(Int(Date().timeIntervalSince1970))"
        }
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        name = name.components(separatedBy: invalid).joined(separator: "_")
        if name.count > 140 { name = String(name.suffix(140)) }
        return name
    }

    private nonisolated static func filename(fromContentDisposition header: String) -> String {
        guard !header.isEmpty else { return "" }
        let pattern = "filename\\*?=(?:UTF-8''|\")?([^\";]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
              let range = Range(match.range(at: 1), in: header) else { return "" }
        let raw = String(header[range]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return raw.removingPercentEncoding ?? raw
    }
}
