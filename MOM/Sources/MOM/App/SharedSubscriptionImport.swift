import Combine
import Foundation
import UIKit
import MOMDesign
import MOMHub
import MOMBox

/// 分享/“用其他应用打开”进入本 App 的订阅文件导入结果。
struct SharedSubscriptionImportOutcome: Identifiable, Equatable {
    let id = UUID()
    let success: Bool
    let message: String
}

/// 分享文件导入成功后由 RootShell 直接切到底栏「订阅」标签，无需跨页路由。

/// 从系统文件管理器“分享 → MOM”或“用其他应用打开”接收 .json / .enc / .js 订阅文件。
/// 与 App 内导入按钮共用同一套识别逻辑：
/// 先交给已注册的独立模块（BOX / WeBox）按内容识别，未命中再按 Hub JSON 单源包导入。
@MainActor
final class SharedSubscriptionImportCenter: ObservableObject {
    static let shared = SharedSubscriptionImportCenter()
    nonisolated static let allowedExtensions: Set<String> = ["json", "enc", "js"]

    @Published private(set) var outcome: SharedSubscriptionImportOutcome?

    private var lastSignature: String?
    private var lastAcceptedAt = Date.distantPast
    private var isImporting = false

    private init() {}

    nonisolated static func accepts(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return allowedExtensions.contains(url.pathExtension.lowercased())
    }

    /// 场景代理与 AppDelegate 可能对同一次文件打开各回调一次，
    /// 这里按路径 + 大小 + 修改时间在 3 秒窗口内去重，避免重复导入同一个订阅。
    @discardableResult
    func accept(_ url: URL) -> Bool {
        guard Self.accepts(url) else {
            MOMRuntimeLog.log("[分享导入] 忽略非订阅文件 file=\(url.lastPathComponent) ext=\(url.pathExtension)")
            return false
        }
        let standardized = url.standardizedFileURL
        let values = try? standardized.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let signature = [
            standardized.path,
            String(values?.fileSize ?? -1),
            String(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        ].joined(separator: "|")
        let now = Date()
        if signature == lastSignature, now.timeIntervalSince(lastAcceptedAt) < 3 {
            MOMRuntimeLog.log("[分享导入] 3 秒内重复回调已去重 file=\(standardized.lastPathComponent)")
            return true
        }
        lastSignature = signature
        lastAcceptedAt = now
        MOMRuntimeLog.log("[分享导入] 已接收文件 file=\(standardized.lastPathComponent) size=\(values?.fileSize ?? -1)")
        Task { await importSharedFile(standardized) }
        return true
    }

    private struct ReadPayload: Sendable {
        let data: Data?
        let name: String
        let errorMessage: String?
    }

    nonisolated private static func readPayload(from url: URL) -> ReadPayload {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var coordinatedData: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            coordinatedData = try? Data(contentsOf: readURL)
        }
        if let coordinatedData {
            return ReadPayload(data: coordinatedData, name: url.lastPathComponent, errorMessage: nil)
        }

        do {
            let data = try Data(contentsOf: url)
            return ReadPayload(data: data, name: url.lastPathComponent, errorMessage: nil)
        } catch {
            if let fallback = FileManager.default.contents(atPath: url.path), !fallback.isEmpty {
                return ReadPayload(data: fallback, name: url.lastPathComponent, errorMessage: nil)
            }
            let message = coordinationError?.localizedDescription ?? error.localizedDescription
            return ReadPayload(data: nil, name: url.lastPathComponent, errorMessage: message)
        }
    }

    private func importSharedFile(_ url: URL) async {
        guard !isImporting else {
            MOMRuntimeLog.log("[分享导入] 已有导入进行中，忽略并行请求 file=\(url.lastPathComponent)")
            return
        }
        isImporting = true
        defer { isImporting = false }

        MOMRuntimeLog.log("[分享导入] 开始读取 file=\(url.lastPathComponent)")
        let payload: ReadPayload = await Task.detached(priority: .userInitiated) {
            Self.readPayload(from: url)
        }.value
        MOMRuntimeLog.log("[分享导入] 读取结束 file=\(payload.name) bytes=\(payload.data?.count ?? 0) error=\(payload.errorMessage ?? "none")")

        guard let data = payload.data else {
            let message = "读取「\(payload.name)」失败：\(payload.errorMessage ?? "未知错误")"
            MOMRuntimeLog.log("[分享导入] 失败 \(message)")
            outcome = SharedSubscriptionImportOutcome(success: false, message: message)
            return
        }
        guard !data.isEmpty else {
            let message = "「\(payload.name)」内容为空"
            MOMRuntimeLog.log("[分享导入] 失败 \(message)")
            outcome = SharedSubscriptionImportOutcome(success: false, message: message)
            return
        }

        do {
            let message: String
            let importer: any HubExternalSubscriptionImporting = HubExternalImportRegistry.shared.importer ?? BOXSubscriptionBridge.shared
            let recognized = importer.recognize(data)
            MOMRuntimeLog.log("[分享导入] 内容识别 file=\(payload.name) format=\(recognized ?? "Hub JSON")")
            if let format = recognized, !format.isEmpty {
                message = try await importer.importData(data, sourceHint: payload.name)
            } else {
                let item = try HubStore.shared.importData(data, sourceHint: payload.name)
                message = "已导入「\(item.name)」v\(item.version)"
            }
            MOMRuntimeLog.log("[分享导入] 成功 file=\(payload.name) message=\(message)")
            outcome = SharedSubscriptionImportOutcome(success: true, message: message)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            let message = "「\(payload.name)」导入失败：\(error.localizedDescription)"
            MOMRuntimeLog.log("[分享导入] 失败 file=\(payload.name) error=\(error.localizedDescription)")
            outcome = SharedSubscriptionImportOutcome(success: false, message: message)
        }
    }
}