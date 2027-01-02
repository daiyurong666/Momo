import Foundation
import MOMDesign

/// LTX 精选数据服务：直接走本机 javcosmos 榜单链路（访客过门 + Cookie + HTML 解析），
/// 完全本机运行，关闭云端开关时依然可以完整浏览三个榜单并进入 JAV 详情/播放链路。
@MainActor
public final class LTXSelectService {
    public static let shared = LTXSelectService()

    private var cache: [LTXSelectCategory: (response: LTXSelectResponse, at: Date)] = [:]
    private var inFlight: [LTXSelectCategory: Task<LTXSelectResponse, Error>] = [:]
    private let cacheTTL: TimeInterval = 120

    private init() {}

    public func cached(category: LTXSelectCategory) -> LTXSelectResponse? {
        guard let entry = cache[category], Date().timeIntervalSince(entry.at) < cacheTTL else { return nil }
        return entry.response
    }

    public func clearCache() {
        cache.removeAll()
        inFlight.removeAll()
    }

    public func fetch(category: LTXSelectCategory, forceRefresh: Bool = false) async throws -> LTXSelectResponse {
        if !forceRefresh, let entry = cache[category], Date().timeIntervalSince(entry.at) < cacheTTL {
            return entry.response
        }
        if let task = inFlight[category] {
            return try await task.value
        }
        let startedAt = Date()
        let task = Task<LTXSelectResponse, Error> {
            try await LTXSelectLocalClient.fetchRanking(category: category, limit: 120)
        }
        inFlight[category] = task
        defer { inFlight[category] = nil }
        do {
            let response = try await task.value
            cache[category] = (response, Date())
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            MOMRuntimeLog.log("[LTXSelect] 本机榜单加载成功 category=\(category.rawValue) count=\(response.items.count) ms=\(ms)")
            return response
        } catch {
            if let stale = cache[category] {
                MOMRuntimeLog.log("[LTXSelect] 本机榜单刷新失败，回退缓存 category=\(category.rawValue) error=\(error.localizedDescription)")
                return stale.response
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            MOMRuntimeLog.log("[LTXSelect] 本机榜单加载失败 category=\(category.rawValue) error=\(message)")
            throw LTXSelectError.notReady(message)
        }
    }
}
