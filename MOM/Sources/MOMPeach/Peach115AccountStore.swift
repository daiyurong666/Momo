import Foundation
import Combine

/// 115 账号、Cookie（Keychain）与挂载目录持久化（对齐 5.1 Cloud115Store/AccountStore）。
public final class Peach115AccountStore: ObservableObject {
    public static let shared = Peach115AccountStore()

    @Published public private(set) var accounts: [Peach115Account] = []
    @Published public private(set) var mounts: [Peach115Mount] = []
    @Published public var activeAccountID: String = "" {
        didSet {
            guard !activeAccountID.isEmpty else { return }
            UserDefaults.standard.set(activeAccountID, forKey: "mompeach.active115Account")
        }
    }

    private let accountsURL = PeachPaths.databaseFile("accounts-115.json")
    private let mountsURL = PeachPaths.databaseFile("mounts-115.json")
    private let lock = PeachLock()

    private init() {
        accounts = PeachJSON.load([Peach115Account].self, from: accountsURL) ?? []
        mounts = PeachJSON.load([Peach115Mount].self, from: mountsURL) ?? []
        let saved = UserDefaults.standard.string(forKey: "mompeach.active115Account") ?? ""
        if accounts.contains(where: { $0.id == saved }) {
            activeAccountID = saved
        } else {
            activeAccountID = accounts.first?.id ?? ""
        }
    }

    public var activeAccount: Peach115Account? {
        accounts.first { $0.id == activeAccountID } ?? accounts.first
    }

    public var activeCookie: String {
        guard let account = activeAccount else { return "" }
        return cookie(for: account.id)
    }

    public func cookie(for accountID: String) -> String {
        guard !accountID.isEmpty else { return activeCookieCompat() }
        return PeachKeychain.get(account: "115.cookie.\(accountID)") ?? ""
    }

    private func activeCookieCompat() -> String {
        let id = activeAccount?.id ?? activeAccountID
        guard !id.isEmpty else { return "" }
        return PeachKeychain.get(account: "115.cookie.\(id)") ?? ""
    }

    public func validateAccountID(_ accountID: String) -> String {
        if accounts.contains(where: { $0.id == accountID }) { return accountID }
        return activeAccount?.id ?? ""
    }

    @discardableResult
    public func addOrUpdateAccount(nickname: String, userID: String, cookie: String) -> Peach115Account {
        var account = accounts.first { (!userID.isEmpty && $0.userID == userID) || ($0.nickname == nickname && $0.userID.isEmpty) }
            ?? Peach115Account(nickname: nickname.isEmpty ? "115 账号" : nickname, userID: userID)
        account.nickname = nickname.isEmpty ? account.nickname : nickname
        if !userID.isEmpty { account.userID = userID }
        account.lastVerifiedAt = Date()
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        PeachKeychain.set(cookie, account: "115.cookie.\(account.id)")
        if activeAccountID.isEmpty || activeAccount == nil { activeAccountID = account.id }
        save()
        PeachLog("115 账号已保存：\(account.nickname) id=\(account.id.prefix(8))")
        return account
    }

    public func updateCookie(accountID: String, cookie: String) {
        guard accounts.contains(where: { $0.id == accountID }) else { return }
        PeachKeychain.set(cookie, account: "115.cookie.\(accountID)")
        if let index = accounts.firstIndex(where: { $0.id == accountID }) {
            accounts[index].lastVerifiedAt = Date()
            save()
        }
    }

    /// 对齐 5.1 Cloud115LoginViewController.saveValidatedCookie：
    /// 指定 targetAccountID 时只替换该网盘凭证并完整保留挂载；否则追加新网盘。
    @discardableResult
    public func saveValidatedAccount(targetAccountID: String, nickname: String, userID: String, cookie: String, clientApp: String) -> Peach115Account {
        if !targetAccountID.isEmpty, let index = accounts.firstIndex(where: { $0.id == targetAccountID }) {
            accounts[index].nickname = nickname.isEmpty ? accounts[index].nickname : nickname
            if !userID.isEmpty { accounts[index].userID = userID }
            accounts[index].lastVerifiedAt = Date()
            accounts[index].rateLimitedUntil = nil
            if !clientApp.isEmpty { accounts[index].clientApp = clientApp }
            PeachKeychain.set(cookie, account: "115.cookie.\(targetAccountID)")
            save()
            PeachLog("115 账号已更新凭证：\(accounts[index].nickname) client=\(clientApp) id=\(targetAccountID.prefix(8))")
            return accounts[index]
        }
        let created = addOrUpdateAccount(nickname: nickname, userID: userID, cookie: cookie)
        if let index = accounts.firstIndex(where: { $0.id == created.id }), !clientApp.isEmpty {
            accounts[index].clientApp = clientApp
            save()
        }
        return accounts.first(where: { $0.id == created.id }) ?? created
    }

    public func markRateLimited(accountID: String, until: Date) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.markRateLimited(accountID: accountID, until: until) }
            return
        }
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else { return }
        accounts[index].rateLimitedUntil = until
        save()
    }

    public func clearRateLimit(accountID: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.clearRateLimit(accountID: accountID) }
            return
        }
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else { return }
        accounts[index].rateLimitedUntil = nil
        save()
    }

    public func removeAccount(_ accountID: String) {
        PeachKeychain.delete(account: "115.cookie.\(accountID)")
        accounts.removeAll { $0.id == accountID }
        mounts.removeAll { $0.accountID == accountID }
        if activeAccountID == accountID { activeAccountID = accounts.first?.id ?? "" }
        save()
        PeachJSON.save(mounts, to: mountsURL)
    }

    public func mounts(for accountID: String? = nil) -> [Peach115Mount] {
        let target = accountID ?? activeAccount?.id ?? ""
        guard !target.isEmpty else { return [] }
        return mounts.filter { $0.accountID == target }
    }

    public func addMount(accountID: String, directoryID: String, name: String, path: String = "") {
        guard !accountID.isEmpty, !directoryID.isEmpty else { return }
        if mounts.contains(where: { $0.accountID == accountID && $0.directoryID == directoryID }) { return }
        mounts.append(Peach115Mount(accountID: accountID, directoryID: directoryID, name: name, path: path))
        PeachJSON.save(mounts, to: mountsURL)
        PeachLog("115 挂载目录已保存：\(name) cid=\(directoryID)")
    }

    public func removeMount(_ mount: Peach115Mount) {
        mounts.removeAll { $0.accountID == mount.accountID && $0.directoryID == mount.directoryID }
        PeachJSON.save(mounts, to: mountsURL)
    }

    public func clearAll() {
        for account in accounts { PeachKeychain.delete(account: "115.cookie.\(account.id)") }
        accounts = []
        mounts = []
        activeAccountID = ""
        save()
        PeachJSON.save(mounts, to: mountsURL)
    }

    private func save() {
        lock.lock()
        let copy = accounts
        lock.unlock()
        PeachJSON.save(copy, to: accountsURL)
    }
}

/// 115 请求限流与看门狗：downurl 令牌桶 + 列目录自适应闸门（90→120→150 次/分钟、最多 2 路、±10% 抖动、405/429/403 冷却 120s）。
public final class Peach115RateGate {
    public static let shared = Peach115RateGate()

    private let lock = PeachLock()
    private var downurlNextAllowed: TimeInterval = 0
    private var downurlWindowStart: TimeInterval = 0
    private var downurlWindowCount = 0
    private var downurlRejectStreak = 0
    private var downurlCooldownUntil: TimeInterval = 0
    private let downurlRate = 0.7
    private let downurlWindowBudget = 42
    private let maxBackoffStreak = 4

    // 列目录：纯状态机负责发起节奏、在途上限、自适应升档与异常降档；票号保证 FIFO。
    private var listState = Peach115ListRateState()

    private init() {}

    // MARK: downurl

    public func reserveDownurlSlot() async throws -> TimeInterval {
        let wait: TimeInterval = {
            lock.lock()
            defer { lock.unlock() }
            let now = ProcessInfo.processInfo.systemUptime
            let window: TimeInterval = 60
            if downurlWindowStart <= 0 || now - downurlWindowStart >= window {
                downurlWindowStart = now
                downurlWindowCount = 0
            }
            var result: TimeInterval = 0
            if downurlWindowCount >= downurlWindowBudget {
                let remain = window - (now - downurlWindowStart)
                result = max(result, remain + 0.05)
                downurlWindowStart = now + remain + 0.05
                downurlWindowCount = 0
            }
            let baseGap = 1.0 / max(0.5, downurlRate)
            let jitter = (Double.random(in: 0...1) - 0.5) * baseGap * 0.4
            let gap = max(0.2, baseGap + jitter)
            let slot = max(now, downurlNextAllowed)
            result = max(result, slot - now)
            downurlNextAllowed = slot + gap
            downurlWindowCount += 1
            let nowEpoch = Date().timeIntervalSince1970
            let cooldownWait = max(0, downurlCooldownUntil - nowEpoch)
            return result + cooldownWait
        }()
        if wait > 0 {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        return wait
    }

    public func enterDownurlCooldown(retryAfter: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        downurlRejectStreak += 1
        let capped = min(downurlRejectStreak, maxBackoffStreak)
        var backoff = min(12.0, 2.0 * pow(2.0, Double(capped - 1)))
        if retryAfter > 0 { backoff = min(12.0, max(backoff, retryAfter)) }
        let until = Date().timeIntervalSince1970 + backoff
        if until > downurlCooldownUntil { downurlCooldownUntil = until }
        let now = ProcessInfo.processInfo.systemUptime
        downurlNextAllowed = max(downurlNextAllowed, now + backoff)
        PeachLog("115 downurl 风控有界退避 \(Int(backoff))s")
    }

    public func noteDownurlSuccess() {
        lock.lock()
        downurlRejectStreak = 0
        lock.unlock()
    }

    public var downurlCooldownRemaining: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return max(0, downurlCooldownUntil - Date().timeIntervalSince1970)
    }

    // MARK: /files list gate

    public func configureListRate(qps: Double, qpm: Double) {
        let snapshot: Peach115ListRateSnapshot
        lock.lock()
        listState.configure(qps: qps, qpm: qpm)
        snapshot = listState.snapshot(now: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        PeachLog("115 列目录限速配置：QPM=\(Int(snapshot.qpm.rounded()))/min QPS=\(String(format: "%.2f", snapshot.qps)) 间隔=\(String(format: "%.2f", snapshot.intervalSeconds))s 在途上限=\(snapshot.maxInFlight) 自适应=\(snapshot.adaptiveEnabled ? "开" : "关")")
    }

    /// 取得列目录令牌：按“发起时间”错峰；最多 2 路在途；任务取消时释放排队票号。
    public func acquireListSlot() async throws -> UInt64 {
        let ticket: UInt64 = {
            lock.lock()
            defer { lock.unlock() }
            return listState.nextTicket()
        }()
        do {
            while true {
                try Task.checkCancellation()
                var acquired = false
                var waitSeconds: TimeInterval = 0.03
                var snapshot: Peach115ListRateSnapshot?
                lock.lock()
                let now = ProcessInfo.processInfo.systemUptime
                let jitter = Double.random(in: 0.9...1.1)
                if listState.acquire(ticket: ticket, now: now, jitterFactor: jitter) {
                    acquired = true
                    snapshot = listState.snapshot(now: now)
                } else {
                    waitSeconds = listState.suggestedWait(ticket: ticket, now: now)
                }
                lock.unlock()
                if acquired, let snapshot {
                    PeachLog("115 列目录放行 ticket=\(ticket) active=\(snapshot.activeCount) stage=\(snapshot.stage) rate=\(Int(snapshot.qpm.rounded()))/min cooldown=\(Int(snapshot.cooldownRemaining.rounded()))s")
                    return ticket
                }
                try await Task.sleep(nanoseconds: UInt64(max(0.02, waitSeconds) * 1_000_000_000))
            }
        } catch {
            lock.lock()
            let released = listState.cancelWaiting(ticket: ticket)
            lock.unlock()
            if released {
                PeachLog("115 列目录排队已取消 ticket=\(ticket)，释放票号")
            }
            throw error
        }
    }

    /// 列目录任务完成：正常成功累加晋升计数；405/429/403 立即降回 90/min 单路并冷却 120s；传输失败降档退避。
    public func listTaskDidFinish(token: UInt64, status: Int, transportFailed: Bool, rateLimited: Bool = false, cancelled: Bool = false) {
        let outcome: Peach115ListFinishOutcome
        let snapshot: Peach115ListRateSnapshot
        let rateLimitCooldown: TimeInterval
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        outcome = listState.finish(
            ticket: token,
            now: now,
            status: status,
            transportFailed: transportFailed,
            rateLimited: rateLimited,
            cancelled: cancelled
        )
        snapshot = listState.snapshot(now: now)
        rateLimitCooldown = listState.rateLimitCooldown
        lock.unlock()

        var logLines: [String] = []
        if outcome.rateLimited {
            logLines.append("115 列目录触发全局冷却 \(Int(rateLimitCooldown))s ticket=\(token)，已降回单路 90/min")
        } else if outcome.promoted {
            logLines.append("115 列目录自适应升档 stage=\(outcome.stageAfter) rate=\(Int(snapshot.qpm.rounded()))/min 并发=\(snapshot.maxInFlight)")
        } else if transportFailed && outcome.wasActive {
            logLines.append("115 列目录传输失败降档 stage=0 单路 rate=\(Int(snapshot.qpm.rounded()))/min 退避=\(Int(outcome.transportBackoff.rounded()))s")
        }
        logLines.append("115 列目录完成 ticket=\(token) active=\(snapshot.activeCount) status=\(status) transportFailed=\(transportFailed) cancelled=\(cancelled) stage=\(snapshot.stage) interval=\(String(format: "%.2f", snapshot.intervalSeconds))s")
        for line in logLines { PeachLog(line) }
    }

    /// 45s 看门狗：释放僵尸在途、降回单路并退避，防止旧版占位永挂。
    public func expireListTask(token: UInt64) {
        var expired = false
        var snapshot: Peach115ListRateSnapshot?
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        expired = listState.expire(ticket: token, now: now)
        if expired { snapshot = listState.snapshot(now: now) }
        lock.unlock()
        if expired, let snapshot {
            PeachLog("115 列目录 45s 看门狗超时，释放僵尸占位 ticket=\(token) active=\(snapshot.activeCount) stage=\(snapshot.stage)，已降回单路")
        }
    }

    public var listWatchdogInterval: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return listState.watchdogTimeout
    }

    public var listCooldownRemaining: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return listState.cooldownRemaining(now: ProcessInfo.processInfo.systemUptime)
    }

    public var listRateSnapshot: Peach115ListRateSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return listState.snapshot(now: ProcessInfo.processInfo.systemUptime)
    }
}