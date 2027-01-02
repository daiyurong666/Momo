import Foundation
import Combine

/// 垃圾识别结果的唯一界面数据源：常规媒体扫描和单独扫描都写入这里。
/// 持久化只保存候选与扫描摘要，不保存账号 Cookie，也不赋予任何自动删除权限。
@MainActor
public final class PeachJunkFileStore: ObservableObject {
    public static let shared = PeachJunkFileStore()

    @Published public private(set) var result: PeachJunkScanResult?

    public var candidates: [PeachJunkFileCandidate] { result?.candidates ?? [] }
    public var status: String { result?.status ?? "" }
    public var source: String { result?.source ?? "" }
    public var hasResult: Bool { result != nil }
    public var scanCompleted: Bool { result != nil && result?.isPartial == false }

    private let repository = PeachJunkFileResultsRepository.shared
    private var revision = 0
    private var restoreStarted = false
    private var latestStartedAt: Date = .distantPast

    private init() {}

    /// 页面首次出现时恢复最近一次扫描；恢复期间若用户已开始新扫描，旧磁盘结果不得覆盖新状态。
    public func restoreIfNeeded() async {
        guard !restoreStarted else { return }
        restoreStarted = true
        let requestRevision = revision
        let saved = await repository.load()
        guard !Task.isCancelled, revision == requestRevision, result == nil else { return }
        result = saved
        if let saved { latestStartedAt = saved.startedAt }
    }

    public func replace(with newResult: PeachJunkScanResult) {
        // 结果归属按用户启动扫描的先后决定，而非网络完成先后；旧任务晚到不得覆盖新意图。
        guard newResult.startedAt >= latestStartedAt else { return }
        latestStartedAt = newResult.startedAt
        revision += 1
        result = newResult
        let writeRevision = revision
        Task { await repository.save(newResult, revision: writeRevision) }
    }

    public func removeDeleted(candidateIDs: Set<String>) {
        guard !candidateIDs.isEmpty, var current = result else { return }
        let before = current.candidates.count
        current.candidates.removeAll { candidateIDs.contains($0.id) }
        let removed = before - current.candidates.count
        guard removed > 0 else { return }
        current.status = "已从识别结果移除 \(removed) 个确认删除成功的文件；剩余 \(current.candidates.count) 个候选"
        replace(with: current)
    }

    public func clear() {
        latestStartedAt = Date()
        revision += 1
        result = nil
        let writeRevision = revision
        Task { await repository.clear(revision: writeRevision) }
    }
}

/// 串行落盘并用单调版本拒绝旧任务迟到写入；I/O 不占用主线程。
private actor PeachJunkFileResultsRepository {
    static let shared = PeachJunkFileResultsRepository()
    private let url = PeachPaths.databaseFile("junk-file-results.json")
    private var revision = 0

    func load() -> PeachJunkScanResult? {
        PeachJSON.load(PeachJunkScanResult.self, from: url)
    }

    func save(_ result: PeachJunkScanResult, revision: Int) {
        guard revision >= self.revision else { return }
        self.revision = revision
        PeachJSON.save(result, to: url)
    }

    func clear(revision: Int) {
        guard revision >= self.revision else { return }
        self.revision = revision
        try? FileManager.default.removeItem(at: url)
    }
}
