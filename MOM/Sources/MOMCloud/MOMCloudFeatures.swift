import Foundation
import Combine

// MARK: - 云端功能开关

public enum MOMCloudFeature: String, CaseIterable, Sendable {
    case peach
    case flash
    case hub
    case box
    case one
    case huangguo
    case buygua
    case images

    public var defaultsKey: String { "mom.cloud.feature.\(rawValue)" }
}

/// 业务模块统一入口：总开关 MOMCloudConfig.isEnabled 关闭时一律走本机；
/// 开启时再读取远程配置下发的单项开关（缺省为 true）。
public enum MOMCloudFeatureFlags {
    public static func isEnabled(_ feature: MOMCloudFeature) -> Bool {
        guard MOMCloudConfig.isEnabled else { return false }
        let key = feature.defaultsKey
        if let value = UserDefaults.standard.object(forKey: key) as? Bool {
            return value
        }
        return true
    }

    public static func isEnabled(key: String) -> Bool {
        guard MOMCloudConfig.isEnabled else { return false }
        let defaultsKey = "mom.remote.module.\(key)"
        if let value = UserDefaults.standard.object(forKey: defaultsKey) as? Bool {
            return value
        }
        return true
    }

    public static func override(_ feature: MOMCloudFeature, enabled: Bool?) {
        let key = feature.defaultsKey
        if let enabled {
            UserDefaults.standard.set(enabled, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

// MARK: - 远程配置

public struct MOMRemoteConfigSnapshot: Codable, Sendable {
    public struct UIPayload: Codable, Sendable {
        public var cloud_toggle_subtitle: String?
        public var announcement_banner: String?
        public var update_hint: String?

        public init(
            cloud_toggle_subtitle: String? = nil,
            announcement_banner: String? = nil,
            update_hint: String? = nil
        ) {
            self.cloud_toggle_subtitle = cloud_toggle_subtitle
            self.announcement_banner = announcement_banner
            self.update_hint = update_hint
        }
    }

    public var version: Int?
    public var updated_at: Int?
    public var cloud_features: [String: Bool]?
    public var modules: [String: Bool]?
    public var limits: [String: Double]?
    public var ui: UIPayload?

    public init(
        version: Int? = nil,
        updated_at: Int? = nil,
        cloud_features: [String: Bool]? = nil,
        modules: [String: Bool]? = nil,
        limits: [String: Double]? = nil,
        ui: UIPayload? = nil
    ) {
        self.version = version
        self.updated_at = updated_at
        self.cloud_features = cloud_features
        self.modules = modules
        self.limits = limits
        self.ui = ui
    }
}

public extension Notification.Name {
    static let momRemoteConfigDidUpdate = Notification.Name("mom.remote.config.did.update")
    static let momCloudFeatureFlagDidChange = Notification.Name("mom.cloud.feature.flag.did.change")
}

/// 远程配置缓存：启动时拉取一次 `/api/remote-config` 并落 UserDefaults；
/// 关闭 MOM-Cloud 时不影响任何本机路径。
@MainActor
public final class MOMRemoteConfigStore: ObservableObject {
    public static let shared = MOMRemoteConfigStore()

    public static let snapshotDefaultsKey = "mom.remote.config.snapshot.v1"
    public static let fetchedAtDefaultsKey = "mom.remote.config.fetched_at.v1"

    @Published public private(set) var snapshot: MOMRemoteConfigSnapshot?
    public var lastError: String?

    private var loadingTask: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.snapshotDefaultsKey),
           let saved = try? JSONDecoder().decode(MOMRemoteConfigSnapshot.self, from: data) {
            snapshot = saved
            apply(saved, notify: false)
        }
    }

    public func refreshIfNeeded(force: Bool = false) async {
        guard MOMCloudConfig.isEnabled else { return }
        if !force, let snapshot, snapshot.cloud_features != nil,
           Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: Self.fetchedAtDefaultsKey) < 300 {
            apply(snapshot, notify: false)
            return
        }
        if let loadingTask, !force {
            await loadingTask.value
            return
        }
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performRefresh()
        }
        loadingTask = task
        await task.value
        loadingTask = nil
    }

    private func performRefresh() async {
        struct Envelope: Decodable {
            let ok: Bool?
            let item: MOMRemoteConfigSnapshot?
        }
        do {
            let envelope = try await MOMCloudClient.getJSON(
                Envelope.self,
                path: "/api/remote-config",
                timeout: 15
            )
            guard let item = envelope.item else { return }
            snapshot = item
            lastError = nil
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.fetchedAtDefaultsKey)
            if let data = try? JSONEncoder().encode(item) {
                UserDefaults.standard.set(data, forKey: Self.snapshotDefaultsKey)
            }
            apply(item, notify: true)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func apply(_ config: MOMRemoteConfigSnapshot, notify: Bool) {
        let defaults = UserDefaults.standard
        if let features = config.cloud_features {
            for feature in MOMCloudFeature.allCases {
                if let value = features[feature.rawValue] {
                    defaults.set(value, forKey: feature.defaultsKey)
                }
            }
        }
        if let modules = config.modules {
            for (key, value) in modules {
                defaults.set(value, forKey: "mom.remote.module.\(key)")
            }
        }
        if let limits = config.limits {
            for (key, value) in limits {
                defaults.set(value, forKey: "mom.remote.limit.\(key)")
            }
        }
        if let ui = config.ui {
            if let value = ui.cloud_toggle_subtitle { defaults.set(value, forKey: "mom.remote.ui.cloud_toggle_subtitle") }
            if let value = ui.announcement_banner { defaults.set(value, forKey: "mom.remote.ui.announcement_banner") }
            if let value = ui.update_hint { defaults.set(value, forKey: "mom.remote.ui.update_hint") }
        }
        if notify {
            NotificationCenter.default.post(name: .momRemoteConfigDidUpdate, object: nil)
            NotificationCenter.default.post(name: .momCloudFeatureFlagDidChange, object: nil)
        }
    }

    public var announcementBanner: String {
        UserDefaults.standard.string(forKey: "mom.remote.ui.announcement_banner") ?? ""
    }

    public var cloudToggleSubtitle: String {
        let remote = UserDefaults.standard.string(forKey: "mom.remote.ui.cloud_toggle_subtitle") ?? ""
        return remote.isEmpty ? "刮削 / 快闪 / 目录 / 图片走云端" : remote
    }
}

// MARK: - 图片代理 URL

public enum MOMCloudImage {
    /// 把原始图片地址改写为 MOM-Cloud `/api/image`：统一补 Referer、尺寸与格式并走边缘缓存。
    /// 未开启云端或非 http(s) 地址时原样返回。
    public static func proxyURLString(
        for raw: String,
        maxPixel: Int? = nil,
        rawData: Bool = false,
        referer: String? = nil
    ) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MOMCloudFeatureFlags.isEnabled(.images),
              let sourceURL = URL(string: value),
              let scheme = sourceURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = sourceURL.host, !host.isEmpty else {
            return raw
        }
        if host.lowercased() == MOMCloudConfig.baseURL.host?.lowercased(),
           sourceURL.path.hasPrefix("/api/cover") || sourceURL.path.hasPrefix("/api/image") {
            return raw
        }
        guard var components = URLComponents(url: MOMCloudConfig.baseURL, resolvingAgainstBaseURL: false) else {
            return raw
        }
        let basePath = components.path == "/" ? "" : components.path
        components.path = basePath + "/api/image"
        var items: [URLQueryItem] = [URLQueryItem(name: "url", value: value)]
        if let maxPixel, maxPixel > 0 {
            items.append(URLQueryItem(name: "w", value: String(min(maxPixel, 2000))))
            items.append(URLQueryItem(name: "fmt", value: "webp"))
            items.append(URLQueryItem(name: "q", value: "82"))
        }
        if rawData {
            items.append(URLQueryItem(name: "raw", value: "1"))
        }
        if let referer, !referer.isEmpty {
            items.append(URLQueryItem(name: "referer", value: referer))
        }
        components.queryItems = items
        return components.url?.absoluteString ?? raw
    }

    public static func proxyURL(
        for raw: String,
        maxPixel: Int? = nil,
        rawData: Bool = false,
        referer: String? = nil
    ) -> URL? {
        URL(string: proxyURLString(for: raw, maxPixel: maxPixel, rawData: rawData, referer: referer))
    }
}