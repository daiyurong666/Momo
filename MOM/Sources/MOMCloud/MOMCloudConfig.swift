import Foundation
import MOMSecurity

/// MOM-Cloud 接入配置。
/// 开关只保存在本机 UserDefaults，首次安装默认开启；用户手动关闭后继续走原项目本机代码。
/// 关键域名由构建期加密配置模块提供，不在源码或 IPA 明文中保留静态常量。
public enum MOMCloudConfig {
    public static var baseURLString: String {
        MOMSecureConfig.cloudBaseURLString()
    }
    /// 自定义域名与 Worker 同源，HTTP 也直接可用且不会跳回 HTTPS。
    /// 仅在 HTTPS 发生 TLS/证书类失败时作为同域回退，不改变默认主地址。
    public static var cleartextFallbackURLString: String {
        MOMSecureConfig.cloudFallbackURLString()
    }
    public static let enabledDefaultsKey = "mom.cloud.enabled"

    public static var baseURL: URL {
        if let url = URL(string: baseURLString), !baseURLString.isEmpty { return url }
        return URL(string: "https://localhost")!
    }

    public static var cleartextFallbackBaseURL: URL {
        if let url = URL(string: cleartextFallbackURLString), !cleartextFallbackURLString.isEmpty { return url }
        return URL(string: "http://localhost")!
    }

    /// 当前是否启用 MOM-Cloud；所有服务在发请求前统一读取，保证开关即时生效。
    /// 首次安装未写入任何值时默认开启；用户明确关闭后保持关闭。
    public static var isEnabled: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: enabledDefaultsKey) == nil {
            return true
        }
        return defaults.bool(forKey: enabledDefaultsKey)
    }

    public static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledDefaultsKey)
    }
}
