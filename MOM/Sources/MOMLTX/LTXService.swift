import Foundation
import MOMDesign

/// LTX 专区业务服务：
/// - 目录分页与详情优先读取持久化全量目录（首次安装/断网时由内置种子兜底）；
/// - 只有用户在封面列表手动过门后才使用凭证请求加密接口；
/// - 详情解析 API 的 `resources` 数组（磁力 / ed2k 全量列表）并回写本地目录，同时合并远端新元数据；
/// - 未过门时绝不启动隐藏浏览器或自动点击。
@MainActor
public final class LTXService {
    public static let shared = LTXService()

    private var client: LTXClient?
    private var clientFingerprint = ""

    private init() {}

    public var hasStoredPass: Bool {
        LTXGateSession.shared.storedCredentials() != nil
    }

    /// 导出整站链接使用独立并发会话，但仍只读同一份手动过门凭证。
    public func exportCredentials() throws -> LTXGateCredentials {
        guard let creds = LTXGateSession.shared.storedCredentials() else {
            throw LTXError.gateFailed("请先点击「更多 → 过门」完成验证后再导出全站链接")
        }
        return creds
    }

    public func clearGate() {
        client = nil
        clientFingerprint = ""
        LTXGateSession.shared.clear()
    }

    public func catalog(offset: Int = 0, limit: Int = 60) async throws -> LTXCatalogPage {
        let store = LTXCatalogStore.shared
        await store.loadIfNeededAsync()
        guard store.total > 0 else {
            throw LTXError.invalidResponse("内置 LTXCatalog.json 为空或缺失")
        }
        return store.page(offset: offset, limit: limit)
    }

    public func search(_ query: String, limit: Int = 200) async -> [LTXItem] {
        let store = LTXCatalogStore.shared
        await store.loadIfNeededAsync()
        return store.search(query, limit: limit)
    }

    public func item(code: String) async throws -> LTXItem? {
        let store = LTXCatalogStore.shared
        await store.loadIfNeededAsync()
        let local = store.item(code: code)

        // 未手动过门时直接返回本地目录条目，绝不启动隐藏浏览器或自动点击。
        guard hasStoredPass else { return local }

        do {
            let fetched = try await fetchRemoteItem(code: code)
            guard let fetched else { return local }
            store.updateRemoteItem(fetched)
            return store.item(code: fetched.code) ?? store.item(code: code) ?? fetched
        } catch {
            MOMRuntimeLog.log("[LTX] 详情在线补链失败，回退本地目录 code=\(code) error=\(error.localizedDescription)")
            return local
        }
    }

    private func fetchRemoteItem(code: String) async throws -> LTXItem? {
        let c = try await ensureClient()
        return try await c.fetchItem(code: code)
    }

    private func ensureClient() async throws -> LTXClient {
        guard let creds = LTXGateSession.shared.storedCredentials() else {
            throw LTXError.gateFailed("请点击「过门」完成人工验证后再获取磁力 / ed2k")
        }
        if let client, clientFingerprint == creds.cookieHeader {
            return client
        }
        let newClient = LTXClient(cookieHeader: creds.cookieHeader, userAgent: creds.userAgent)
        client = newClient
        clientFingerprint = creds.cookieHeader
        MOMRuntimeLog.log("[LTX] 已创建加密客户端 cookies=\(creds.cookieHeader.split(separator: ";").count) 项")
        return newClient
    }
}
