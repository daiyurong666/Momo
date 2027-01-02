import Foundation
import Combine

/// 扫描结果暂存（「扫描」与「入库」分离）：
/// 扫描只发现候选并写入 inbox，不写媒体库；用户点「入库」才把候选收敛进媒体库，
/// 其中 115 远端产物齐全（满足刮削配置）的条目直接计入入库数量。
public struct PeachScanInboxPayload: Codable, Sendable {
    public var savedAt: Date
    public var records: [PeachMediaRecord]

    public init(savedAt: Date = Date(), records: [PeachMediaRecord]) {
        self.savedAt = savedAt
        self.records = records
    }
}

@MainActor
public final class PeachScanInboxStore: ObservableObject {
    public static let shared = PeachScanInboxStore()

    @Published public private(set) var payload: PeachScanInboxPayload?

    private let fileURL = PeachPaths.databaseFile("scan-inbox.json")
    private let saveQueue = DispatchQueue(label: "com.hzs.mom.mompeach.scan-inbox-save", qos: .utility)

    private init() {
        payload = PeachJSON.load(PeachScanInboxPayload.self, from: fileURL)
    }

    public var count: Int { payload?.records.count ?? 0 }

    public var readyCount: Int { payload?.records.filter(\.scanArtifactsComplete).count ?? 0 }

    public var pendingScrapeCount: Int { max(0, count - readyCount) }

    public var savedAt: Date? { payload?.savedAt }

    public func replace(records: [PeachMediaRecord]) {
        let next = PeachScanInboxPayload(savedAt: Date(), records: records)
        payload = next
        save(next)
        PeachLog("扫描暂存：\(records.count) 条待入库（产物齐全 \(readyCount) 条）")
    }

    public func clear() {
        payload = nil
        saveQueue.async { [fileURL] in
            try? FileManager.default.removeItem(at: fileURL)
        }
        PeachLog("扫描暂存已清空（已写入媒体库）")
    }

    private func save(_ value: PeachScanInboxPayload) {
        let url = fileURL
        saveQueue.async {
            PeachJSON.save(value, to: url)
        }
    }
}