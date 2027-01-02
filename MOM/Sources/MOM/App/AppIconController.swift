import SwiftUI
import UIKit
import MOMDesign

// MARK: - 桌面图标选项（默认深色，手动选择后固定）
enum AppIconOption: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    /// 设置页「图标」弹层中显示的模式名称。
    var title: String {
        switch self {
        case .dark: return "深色模式"
        case .light: return "浅色模式"
        }
    }

    /// 切换桌面图标时传给系统的备用图标名。
    /// 深色与浅色都显式使用备用图标（MOMDark / MOMLight），
    /// 不再用 nil 恢复主图标：TrollStore / 非商店签名环境下 nil 经常不刷新 SpringBoard 图标。
    var targetAlternateIconName: String? {
        switch self {
        case .dark: return AppIconController.darkIconName
        case .light: return AppIconController.lightIconName
        }
    }

    /// 弹层缩略图资源：复用已打入 Bundle 的 1024 图标，保证 Retina 缩略图清晰。
    var previewResourceName: String {
        switch self {
        case .dark: return "iTunesArtworkDark@2x"
        case .light: return "iTunesArtworkLight@2x"
        }
    }

    var previewImage: UIImage? {
        AppIconPreviewCache.image(named: previewResourceName)
    }

    /// 当前系统实际图标是否已属于该选项。
    /// 严格匹配：`nil` 只代表系统主图标（primary），不能再冒充 MOMDark 已生效，
    /// 否则 iOS 26/27 切换失败时会被误判成功并跳过真正的 setAlternateIconName。
    func matches(actualIconName: String?) -> Bool {
        switch self {
        case .dark:
            return actualIconName == AppIconController.darkIconName
        case .light:
            return actualIconName == AppIconController.lightIconName
        }
    }
}

private enum AppIconPreviewCache {
    private static let lock = NSLock()
    private static var cache: [String: UIImage] = [:]

    static func image(named name: String) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[name] { return cached }
        let image: UIImage?
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let loaded = UIImage(contentsOfFile: url.path) {
            image = loaded
        } else {
            image = UIImage(named: name)
        }
        if let image { cache[name] = image }
        return image
    }
}

struct AppIconSwitchError: Error {
    let message: String
}

// MARK: - 桌面图标控制器
/// 图标策略：
/// - 首次安装 / 尚未手动选择：固定使用默认深色主图标（primary 本身即深色方案，不触发备用图标切换）；
/// - 用户在「设置 - 外观 - 图标」中显式选择后：`mom.appIconManualSelection` 标记手动模式，持久化选择并保持不变；
/// - 双向切换始终在两个显式备用图标 MOMDark ↔ MOMLight 之间进行，避免 nil 主图标在非商店签名环境不刷新；
/// - 切换中收到新的目标时排队最新目标，失败按间隔有限重试，回到前台自动对账。
enum AppIconController {
    static let defaultOption: AppIconOption = .dark
    static let lightIconName = "MOMLight"
    static let darkIconName = "MOMDark"
    /// 旧版本使用过的备用图标名；仅用于识别迁移状态，不再传给 setAlternateIconName。
    static let legacyLightIconName = "AppIconLight"
    static let legacyDarkIconName = "AppIconDark"
    /// 手动选择持久化（仅在用户显式选择成功后写入）。
    static let selectionDefaultsKey = "mom.selectedAppIcon"
    /// 手动选择标记：存在且为 true 表示用户已显式选择，不再回落到默认深色。
    static let manualFlagDefaultsKey = "mom.appIconManualSelection"
    static let legacyAppliedDefaultsKey = "mom.appIconApplied"
    static let stateMigrationDefaultsKey = "mom.appIcon.stateMigration.v1"

    private static let verificationDelay: TimeInterval = 0.65
    private static let retryDelay: TimeInterval = 1.1
    private static let maxRetryCount = 2

    private static var pendingWork: DispatchWorkItem?
    private static var inFlight = false
    private static var verifying = false
    private static var desiredOption: AppIconOption? = .dark
    private static var queuedOption: AppIconOption?
    private static var manualSelectionPending = false
    private static var retryCount = 0
    private static var windowWaitCount = 0
    private static var needsRecovery = false
    private static var waiters: [(Result<AppIconOption, AppIconSwitchError>) -> Void] = []
    private static var lastErrorDescription: String?

    /// App 回到前台时按当前策略对账：
    /// 手动模式恢复已保存的手动选择；未手动选择时固定恢复默认深色图标。
    private static let foregroundObserver: NSObjectProtocol = {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            guard !AppIconController.inFlight,
                  !AppIconController.verifying,
                  !AppIconController.manualSelectionPending else { return }
            let desired = AppIconController.storedSelection()
            AppIconController.desiredOption = desired
            let actual = UIApplication.shared.alternateIconName
            if AppIconController.needsRecovery || !AppIconController.isSatisfied(option: desired, actual: actual) {
                AppIconController.schedule(option: desired, delay: 0.20)
            }
        }
    }()

    /// 默认深色模式允许直接复用 primary（主图标本身即深色方案）；显式手动选择必须严格匹配备用名。
    private static func isSatisfied(option: AppIconOption, actual: String?) -> Bool {
        if option.matches(actualIconName: actual) { return true }
        if option == .dark, actual == nil, !manualSelectionPending, storedManualSelection() == nil {
            return true
        }
        return false
    }

    /// 把旧版 rawValue（AppIconLight / AppIconDark）归一化为当前 rawValue。
    private static func option(fromStoredRaw raw: String?) -> AppIconOption? {
        guard let raw else { return nil }
        switch raw {
        case AppIconOption.dark.rawValue, legacyDarkIconName, "dark": return .dark
        case AppIconOption.light.rawValue, legacyLightIconName, "light": return .light
        default: return nil
        }
    }

    private static func option(fromActualIconName name: String?) -> AppIconOption? {
        guard let name else { return nil }
        switch name {
        case darkIconName, legacyDarkIconName: return .dark
        case lightIconName, legacyLightIconName: return .light
        default: return nil
        }
    }

    /// 一次性迁移旧备用图标名与旧 rawValue，避免升级后手动选择丢失。
    private static func migrateLegacyIconStateIfNeeded() {
        let defaults = UserDefaults.standard
        let actual = UIApplication.shared.alternateIconName

        if let raw = defaults.string(forKey: selectionDefaultsKey),
           let mapped = option(fromStoredRaw: raw), mapped.rawValue != raw {
            defaults.set(mapped.rawValue, forKey: selectionDefaultsKey)
            MOMRuntimeLog.log("[图标] 迁移旧选择 raw=\(raw) → \(mapped.rawValue)")
        }

        guard !defaults.bool(forKey: stateMigrationDefaultsKey) else { return }
        defaults.set(true, forKey: stateMigrationDefaultsKey)

        if let actual, let mapped = option(fromActualIconName: actual) {
            if actual == legacyLightIconName || actual == legacyDarkIconName {
                defaults.set(mapped.rawValue, forKey: selectionDefaultsKey)
                defaults.set(true, forKey: manualFlagDefaultsKey)
                MOMRuntimeLog.log("[图标] 迁移旧备用图标名 actual=\(actual) → \(mapped.rawValue)（下次对账写入新备用名）")
            }
        }
        if defaults.bool(forKey: manualFlagDefaultsKey), defaults.string(forKey: selectionDefaultsKey) == nil,
           let mapped = option(fromActualIconName: actual) {
            defaults.set(mapped.rawValue, forKey: selectionDefaultsKey)
            MOMRuntimeLog.log("[图标] 手动标记存在但缺少选择值，按实际图标补记 \(mapped.rawValue)")
        }
    }

    /// 读取用户显式选择；未手动选择过返回 nil（使用默认深色图标）。
    /// 兼容 0.9.11 及以前只记录了 `mom.selectedAppIcon=light` 且桌面实际为浅色图标的手动选择。
    static func storedManualSelection() -> AppIconOption? {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: manualFlagDefaultsKey) {
            if let option = option(fromStoredRaw: defaults.string(forKey: selectionDefaultsKey)) {
                if defaults.string(forKey: selectionDefaultsKey) != option.rawValue {
                    defaults.set(option.rawValue, forKey: selectionDefaultsKey)
                }
                return option
            }
            if let actualOption = option(fromActualIconName: UIApplication.shared.alternateIconName) {
                defaults.set(actualOption.rawValue, forKey: selectionDefaultsKey)
                return actualOption
            }
        }
        if let raw = defaults.string(forKey: selectionDefaultsKey), raw == AppIconOption.light.rawValue {
            let current = UIApplication.shared.alternateIconName
            if current == lightIconName || current == legacyLightIconName {
                defaults.set(true, forKey: manualFlagDefaultsKey)
                defaults.set(AppIconOption.light.rawValue, forKey: selectionDefaultsKey)
                return .light
            }
        }
        if defaults.bool(forKey: manualFlagDefaultsKey) == false,
           let legacy = defaults.string(forKey: legacyAppliedDefaultsKey),
           legacy == "light",
           UIApplication.shared.alternateIconName == legacyLightIconName {
            defaults.set(true, forKey: manualFlagDefaultsKey)
            defaults.set(AppIconOption.light.rawValue, forKey: selectionDefaultsKey)
            return .light
        }
        return nil
    }

    /// 当前应显示的图标：手动选择优先，否则固定默认深色。
    static func storedSelection() -> AppIconOption {
        if let manual = storedManualSelection() { return manual }
        return defaultOption
    }

    /// 冷启动对账：未手动选择时使用默认深色图标；手动选择过则恢复手动选择。
    static func reconcileOnLaunch() {
        _ = foregroundObserver
        migrateLegacyIconStateIfNeeded()
        manualSelectionPending = false
        let manual = storedManualSelection()
        let option = manual ?? defaultOption
        desiredOption = option
        queuedOption = nil
        retryCount = 0
        windowWaitCount = 0
        needsRecovery = true
        lastErrorDescription = nil
        let actual = UIApplication.shared.alternateIconName
        MOMRuntimeLog.log("[图标] 冷启动对账 mode=\(manual == nil ? "defaultDark" : "manual") desired=\(option.rawValue) actual=\(actual ?? "primary") satisfied=\(isSatisfied(option: option, actual: actual))")
        schedule(option: option, delay: 0.35)
    }

    /// 用户点击图标缩略图后调用；立即切换桌面图标，成功后写入手动选择。
    static func select(_ option: AppIconOption, completion: @escaping (Result<AppIconOption, AppIconSwitchError>) -> Void) {
        _ = foregroundObserver
        manualSelectionPending = true
        retryCount = 0
        windowWaitCount = 0
        queuedOption = nil
        desiredOption = option
        needsRecovery = true
        waiters.append(completion)
        MOMRuntimeLog.log("[图标] 用户选择 option=\(option.rawValue) actual=\(currentIconLabel())")
        schedule(option: option, delay: 0.12)
    }

    private static func currentIconLabel() -> String {
        UIApplication.shared.alternateIconName ?? "primary"
    }

    private static func hasForegroundKeyWindow(_ app: UIApplication) -> Bool {
        let scenes = app.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else { return false }
        return scene.windows.contains { $0.isKeyWindow && !$0.isHidden && $0.alpha > 0.01 }
    }

    private static func schedule(option: AppIconOption, delay: TimeInterval) {
        pendingWork?.cancel()
        let work = DispatchWorkItem { apply(option: option) }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static func apply(option: AppIconOption) {
        let app = UIApplication.shared

        guard app.supportsAlternateIcons else {
            lastErrorDescription = "supportsAlternateIcons=false"
            MOMRuntimeLog.log("[图标] 切换失败：supportsAlternateIcons=false（请检查 Info.plist CFBundleAlternateIcons / Assets.car）")
            fail(option: option, message: "当前系统不支持切换桌面图标")
            return
        }

        guard app.applicationState == .active else {
            lastErrorDescription = "applicationState=\(app.applicationState.rawValue)"
            needsRecovery = true
            MOMRuntimeLog.log("[图标] 延后切换：App 不在前台 state=\(app.applicationState.rawValue)，等待 didBecomeActive 对账")
            return
        }

        if inFlight || verifying {
            queuedOption = option
            MOMRuntimeLog.log("[图标] 正在处理中，排队最新目标 option=\(option.rawValue)")
            return
        }

        let current = app.alternateIconName
        if isSatisfied(option: option, actual: current) {
            // 默认深色走 primary 时也明确记录 satisfied 状态，避免误以为调用过 MOMDark。
            if option.matches(actualIconName: current) {
                complete(option: option, actual: current)
            } else {
                MOMRuntimeLog.log("[图标] 默认深色由主图标承载 actual=primary，无需切换 MOMDark")
                complete(option: option, actual: "primary(default-dark)")
            }
            return
        }

        // 冷启动早期 RootShell.onAppear 时窗口尚未成为 key window，提前调用 setAlternateIconName 会被系统静默忽略。
        guard hasForegroundKeyWindow(app) else {
            if windowWaitCount < 6 {
                windowWaitCount += 1
                needsRecovery = true
                MOMRuntimeLog.log("[图标] 延后切换：窗口尚未就绪 wait=\(windowWaitCount)/6")
                schedule(option: option, delay: 0.45)
            } else {
                needsRecovery = true
                lastErrorDescription = "keyWindow unavailable"
                MOMRuntimeLog.log("[图标] 等待 key window 超时，留待前台/下次冷启动对账")
            }
            return
        }
        windowWaitCount = 0

        let target = option.targetAlternateIconName
        let currentLabel = current ?? "primary"
        let targetLabel = target ?? "primary"
        inFlight = true
        lastErrorDescription = nil
        MOMRuntimeLog.log("[图标] 切换开始 target=\(targetLabel) current=\(currentLabel) option=\(option.rawValue) retry=\(retryCount) mode=\(manualSelectionPending ? "manual" : "defaultDark")")

        app.setAlternateIconName(target) { error in
            DispatchQueue.main.async {
                inFlight = false
                if let error {
                    let nsError = error as NSError
                    lastErrorDescription = "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
                    MOMRuntimeLog.log("[图标] 切换失败 target=\(targetLabel) attempt=\(retryCount) error=\(lastErrorDescription ?? "")")
                    retryOrFail(option: option)
                    return
                }
                // iOS 26/27 上实际图标名可能略晚于回调落盘，延迟核对，避免瞬间读到旧值。
                verifying = true
                DispatchQueue.main.asyncAfter(deadline: .now() + verificationDelay) {
                    verifying = false
                    let actual = UIApplication.shared.alternateIconName
                    if option.matches(actualIconName: actual) {
                        complete(option: option, actual: actual)
                    } else {
                        lastErrorDescription = "回调成功但实际图标为 \(actual ?? "primary")，期望 \(targetLabel)"
                        MOMRuntimeLog.log("[图标] 切换未生效 target=\(targetLabel) actual=\(actual ?? "primary") option=\(option.rawValue) retry=\(retryCount)")
                        retryOrFail(option: option)
                    }
                }
            }
        }
    }

    private static func complete(option: AppIconOption, actual: String?) {
        lastErrorDescription = nil
        needsRecovery = false
        retryCount = 0

        if let desired = desiredOption, desired != option {
            queuedOption = nil
            MOMRuntimeLog.log("[图标] \(option.rawValue) 已应用，但最新目标为 \(desired.rawValue)，继续补切")
            schedule(option: desired, delay: 0.25)
            return
        }
        if let queued = queuedOption, queued != option {
            queuedOption = nil
            MOMRuntimeLog.log("[图标] \(option.rawValue) 已应用，继续排队目标 \(queued.rawValue)")
            schedule(option: queued, delay: 0.25)
            return
        }
        queuedOption = nil

        if manualSelectionPending {
            UserDefaults.standard.set(true, forKey: manualFlagDefaultsKey)
            UserDefaults.standard.set(option.rawValue, forKey: selectionDefaultsKey)
            manualSelectionPending = false
        }
        MOMRuntimeLog.log("[图标] 切换成功 target=\(actual ?? "primary") option=\(option.rawValue) mode=\(storedManualSelection() == nil ? "defaultDark" : "manual")")

        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0(.success(option)) }
    }

    private static func retryOrFail(option: AppIconOption) {
        needsRecovery = true
        if desiredOption != option {
            if let next = queuedOption ?? desiredOption {
                queuedOption = nil
                MOMRuntimeLog.log("[图标] 目标已变更，放弃重试 \(option.rawValue)，改为 \(next.rawValue)")
                schedule(option: next, delay: 0.30)
            }
            return
        }
        if retryCount < maxRetryCount {
            retryCount += 1
            MOMRuntimeLog.log("[图标] 间隔重试 option=\(option.rawValue) retry=\(retryCount)/\(maxRetryCount)")
            schedule(option: option, delay: retryDelay)
            return
        }
        MOMRuntimeLog.log("[图标] 切换重试耗尽 option=\(option.rawValue) mode=\(manualSelectionPending ? "manual" : "defaultDark") 等待前台对账")
        fail(option: option, message: "桌面图标切换失败，请稍后重试")
    }

    private static func fail(option: AppIconOption, message: String) {
        guard desiredOption == option else { return }
        let pending = waiters
        waiters.removeAll()
        if !pending.isEmpty {
            manualSelectionPending = false
            desiredOption = storedSelection()
            pending.forEach { $0(.failure(AppIconSwitchError(message: message))) }
        } else {
            // 默认深色对账重试耗尽后先停手，避免每次回前台都弹系统确认框；下次冷启动或回到前台再对账。
            needsRecovery = false
        }
    }
}

// MARK: - 图标选择状态（设置页与半屏弹层共享）
final class AppIconSelectionStore: ObservableObject {
    static let shared = AppIconSelectionStore()

    @Published private(set) var selected: AppIconOption
    @Published var errorMessage: String?

    private var pendingSelection: AppIconOption?

    private init() {
        selected = AppIconController.storedSelection()
    }

    func reconcileOnLaunch() {
        selected = AppIconController.storedSelection()
        AppIconController.reconcileOnLaunch()
    }

    func select(_ option: AppIconOption) {
        pendingSelection = option
        selected = option
        errorMessage = nil
        AppIconController.select(option) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.pendingSelection == option else { return }
                self.pendingSelection = nil
                switch result {
                case .success(let applied):
                    self.selected = applied
                case .failure(let error):
                    self.selected = AppIconController.storedSelection()
                    self.errorMessage = error.message
                }
            }
        }
    }
}