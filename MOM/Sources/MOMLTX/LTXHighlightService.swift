import Foundation
import MOMCloud
import MOMDesign

public struct LTXHighlightServiceError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// 「LTX高分推荐」云端服务：只读 MOM-Cloud `/api/ltx/highlights`，
/// 数据由云端抓取 javcosmos LTX 评分榜并补齐封面、剧照、磁力 / ed2k。
@MainActor
public final class LTXHighlightService {
    public static let shared = LTXHighlightService()

    private init() {}

    public func list(limit: Int = 48, offset: Int = 0) async throws -> LTXHighlightPage {
        let safeLimit = max(1, min(limit, 60))
        let safeOffset = max(0, offset)
        let data: Data
        do {
            data = try await MOMCloudClient.getData(
                path: "/api/ltx/highlights",
                queryItems: [
                    URLQueryItem(name: "limit", value: String(safeLimit)),
                    URLQueryItem(name: "offset", value: String(safeOffset)),
                ],
                timeout: 30
            )
        } catch let error as MOMCloudError {
            throw LTXHighlightServiceError(error.localizedDescription)
        }
        let envelope: LTXHighlightListEnvelope
        do {
            envelope = try JSONDecoder().decode(LTXHighlightListEnvelope.self, from: data)
        } catch {
            throw LTXHighlightServiceError("MOM-Cloud LTX 高分推荐响应无法解析：\(error.localizedDescription)")
        }
        if envelope.ok == false {
            let message = envelope.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw LTXHighlightServiceError(message.isEmpty ? "MOM-Cloud 暂未返回 LTX 高分推荐" : message)
        }
        let items = envelope.items.filter { !$0.workID.isEmpty }
        MOMRuntimeLog.log("[LTX][Highlights] 列表 收到=\(items.count) total=\(envelope.total) linksReady=\(envelope.linksReady ?? 0)")
        return LTXHighlightPage(
            items: items,
            total: envelope.total,
            syncedAt: envelope.syncedAt,
            linksReady: envelope.linksReady ?? items.filter(\.hasLinks).count,
            stale: envelope.stale ?? false
        )
    }

    public func item(workID: String) async throws -> LTXHighlightItem {
        let normalized = workID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw LTXHighlightServiceError("LTX 高分推荐作品 ID 为空")
        }
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        let data: Data
        do {
            data = try await MOMCloudClient.getData(
                path: "/api/ltx/highlights/\(encoded)",
                timeout: 25
            )
        } catch let error as MOMCloudError {
            if error.status == 404 {
                throw LTXHighlightServiceError("MOM-Cloud 未收录该 LTX 高分作品（\(normalized)）")
            }
            throw LTXHighlightServiceError(error.localizedDescription)
        }
        let envelope: LTXHighlightItemEnvelope
        do {
            envelope = try JSONDecoder().decode(LTXHighlightItemEnvelope.self, from: data)
        } catch {
            throw LTXHighlightServiceError("MOM-Cloud LTX 高分详情响应无法解析：\(error.localizedDescription)")
        }
        guard let item = envelope.item else {
            let message = envelope.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw LTXHighlightServiceError(message.isEmpty ? "MOM-Cloud 未返回该 LTX 高分作品" : message)
        }
        MOMRuntimeLog.log("[LTX][Highlights] 详情 workID=\(item.workID) code=\(item.code) stills=\(item.stills.count) resources=\(item.resources.count) owner=\(item.ownerDisplay)")
        return item
    }
}