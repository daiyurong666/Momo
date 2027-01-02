import Foundation

/// 发现 → 订阅的导入入口只做路由：先由已注册的独立模块识别自己的订阅格式，
/// 识别成功就交给该模块导入；识别不成功才交给 Hub 的 JSON 订阅导入。
/// Hub（JSON）与 BOX（WeBox）各自持有独立的存储、运行时与播放链路，禁止混用。
@MainActor
public protocol HubExternalSubscriptionImporting: AnyObject {
    /// 返回识别出的格式展示名；返回 nil 表示不属于本模块，交给 Hub。
    func recognize(_ data: Data) -> String?
    /// 完整导入并返回给用户的成功文案。
    func importData(_ data: Data, sourceHint: String) async throws -> String
}

@MainActor
public final class HubExternalImportRegistry {
    public static let shared = HubExternalImportRegistry()
    /// BOX 等独立订阅模块在 App 启动时挂入；弱引用避免模块单例被注册表反向持有。
    public weak var importer: (any HubExternalSubscriptionImporting)?

    private init() {}
}