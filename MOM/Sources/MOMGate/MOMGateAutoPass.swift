import Foundation
import MOMDesign
import Combine

/// 冷启动 / 联网权限就绪后的自动过门调度。
/// 核心源优先，按 host 逐一交给 Cloudflare 通道；一旦 Vault 中有有效凭据则直接复用，不重复开浏览器。
/// 扫描/刮削等重任务期间自动暂停，并销毁全部隐藏 WKWebView，防止与扫描/液态玻璃渲染叠加卡死主线程。
@MainActor
public final class MOMGateAutoPass: ObservableObject {
    public static let shared = MOMGateAutoPass()

    /// 当前版本实际使用的站点；顺序按业务优先级排列。
    public static let defaultHosts: [String] = [
        "javranking.cc",
        "javplaypro.cc",
        "www.javday.one",
        "jable.tv",
        "javlibrary.com",
    ]

    @Published public private(set) var isRunning = false
    @Published public private(set) var lastCompletedAt: Date?
    @Published public private(set) var lastPassedHosts: [String] = []

    private var runTask: Task<Void, Never>?
    private var needsFollowUp = false
    private var lastStartedAt: Date?
    private var generation = 0
    private var suspendedForHeavyWork = false
    private let minimumInterval: TimeInterval = 15

    private init() {
        NotificationCenter.default.addObserver(
            forName: MOMBackgroundWorkGovernor.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let active = note.userInfo?["active"] as? Bool ?? false
            Task { @MainActor [weak self] in
                guard let self else { return }
                if active {
                    self.suspendForHeavyWorkIfNeeded()
                } else if self.suspendedForHeavyWork {
                    self.suspendedForHeavyWork = false
                    self.lastStartedAt = nil
                    MOMRuntimeLog.log("[Gate] 后台重任务结束，恢复自动过门")
                    self.warmUpOnColdStart(reason: "后台重任务结束")
                }
            }
        }
    }

    /// 冷启动或系统联网权限到位后调用；重复触发会合并，不会并发打开多组隐藏 WebView。
    public func warmUpOnColdStart(reason: String) {
        if MOMBackgroundWorkGovernor.shared.isHeavyWorkActive {
            suspendedForHeavyWork = true
            MOMRuntimeLog.log("[Gate] 自动过门暂缓 reason=\(reason) 原因=扫描/刮削任务占用")
            return
        }
        if isRunning {
            needsFollowUp = true
            return
        }
        if let lastStartedAt, Date().timeIntervalSince(lastStartedAt) < minimumInterval {
            return
        }
        lastStartedAt = Date()
        isRunning = true
        generation &+= 1
        let currentGeneration = generation
        MOMRuntimeLog.log("[Gate] 自动过门调度开始 reason=\(reason) hosts=\(Self.defaultHosts.joined(separator: ","))")

        runTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if reason.contains("冷启动") {
                // 等根窗口与首帧稳定后再挂载隐藏 WKWebView。
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
            var passedHosts: [String] = []
            for host in Self.defaultHosts {
                if Task.isCancelled || currentGeneration != self.generation { break }
                if MOMBackgroundWorkGovernor.shared.isHeavyWorkActive {
                    MOMRuntimeLog.log("[Gate] 自动过门暂停 host=\(host) 原因=扫描/刮削任务占用")
                    self.suspendedForHeavyWork = true
                    break
                }
                let started = Date()
                let passed = await MOMCloudflareBypass.shared.ensurePass(host: host)
                // 每过完一个 host 立刻销毁隐藏 WKWebView：Cookie/12h 凭据已入 Vault，
                // 不需要把多张仍在跑页面脚本/广告的 WebView 常驻窗口。
                MOMCloudflareBypass.shared.dropSession(host: host)
                if passed { passedHosts.append(host) }
                let cost = String(format: "%.1f", Date().timeIntervalSince(started))
                MOMRuntimeLog.log("[Gate] 自动过门 host=\(host) success=\(passed) cost=\(cost)s")
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            guard currentGeneration == self.generation else { return }
            self.lastPassedHosts = passedHosts
            if !self.suspendedForHeavyWork {
                self.lastCompletedAt = Date()
            }
            self.isRunning = false
            self.runTask = nil
            MOMRuntimeLog.log("[Gate] 自动过门调度完成 passed=\(passedHosts.count)/\(Self.defaultHosts.count) suspended=\(self.suspendedForHeavyWork)")
            if self.needsFollowUp && !self.suspendedForHeavyWork {
                self.needsFollowUp = false
                self.lastStartedAt = nil
                self.warmUpOnColdStart(reason: "联网权限就绪")
            }
        }
    }

    /// 扫描/刮削开始时立刻中止正在跑的隐藏 WebView 过门并销毁全部会话。
    private func suspendForHeavyWorkIfNeeded() {
        guard MOMBackgroundWorkGovernor.shared.isHeavyWorkActive else { return }
        suspendedForHeavyWork = true
        if isRunning || runTask != nil {
            generation &+= 1
            runTask?.cancel()
            runTask = nil
            isRunning = false
            needsFollowUp = false
            lastStartedAt = nil
            MOMCloudflareBypass.shared.cancelAllPasses()
            MOMCloudflareBypass.shared.dropAllSessions()
            MOMRuntimeLog.log("[Gate] 扫描/刮削占用：已中止自动过门并销毁隐藏浏览器会话")
        } else {
            MOMCloudflareBypass.shared.dropAllSessions()
        }
    }

    public func cancel() {
        generation &+= 1
        runTask?.cancel()
        runTask = nil
        isRunning = false
        needsFollowUp = false
        MOMCloudflareBypass.shared.cancelAllPasses()
        MOMCloudflareBypass.shared.dropAllSessions()
    }
}