import Foundation
import UIKit
import Darwin
import os

// MARK: - 内存守卫（移植 5.1 PeachDeviceMemoryProfile 的预算/降级/恢复逻辑）

public final class PeachMemoryGovernor: ObservableObject {
    public static let shared = PeachMemoryGovernor()
    public static let memoryControlDidChange = Notification.Name("MOMPeachMemoryControlDidChange")
    public static let memoryWarningDidFire = Notification.Name("MOMPeachMemoryWarning")

    @Published public private(set) var snapshot = PeachMemorySnapshot()
    @Published public private(set) var history: [PeachMemorySnapshot] = []
    @Published public var pressureOverride = false {
        didSet { queue.async { [weak self] in self?.evaluate(reason: "手动切换") } }
    }

    private let queue = DispatchQueue(label: "com.hzs.mom.mompeach.memory-governor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var pressure = false
    private var warningAt: Date?
    private var recoverySamples = 0
    private var reason = "初始化"
    private var lastAvailableMB = 0
    private var lastProcessMB = 0
    private var stillPixelPeak: UInt64 = 0
    private var scrapeQueues: [WeakQueue] = []
    private var scrapeCeiling = 12
    private var uploadQueues: [WeakQueue] = []
    private var uploadQueueCallbacks: [() -> Void] = []
    private var started = false
    private let lock = PeachLock()

    private final class WeakQueue {
        weak var value: OperationQueue?
        init(_ value: OperationQueue) { self.value = value }
    }

    private init() {
        let totalMB = Int(ProcessInfo.processInfo.physicalMemory / 1024 / 1024)
        let available = Self.readAvailableMB()
        let process = Self.readProcessMB()
        snapshot = PeachMemorySnapshot(
            availableMB: available,
            totalMB: totalMB,
            processMB: process,
            isPressure: false,
            scrapeConcurrency: Self.scrapeConcurrency(availableMB: available, totalMB: totalMB, configured: 12, pressure: false),
            uploadConcurrency: Self.uploadConcurrency(availableMB: available, pressure: false),
            stillMaxEdge: 1600,
            reason: "初始化"
        )
        // 初始化在调用线程（通常是主线程）直接建定时器，不走 queue.sync。
        started = true
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(300))
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
        NotificationCenter.default.addObserver(self, selector: #selector(handleWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    public func start() {
        // 启动只做幂等排队，绝不在主线程 queue.sync 等后台采样队列，避免被采样/日志 IO 反向卡死。
        queue.async { [weak self] in
            guard let self else { return }
            if !self.started {
                self.started = true
                let source = DispatchSource.makeTimerSource(queue: self.queue)
                source.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(300))
                source.setEventHandler { [weak self] in self?.tick() }
                source.resume()
                self.timer = source
                NotificationCenter.default.addObserver(self, selector: #selector(self.handleWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            }
            self.evaluate(reason: "启动采样")
        }
    }

    @objc private func handleWarning() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pressure = true
            self.pressureOverride = true
            self.warningAt = Date()
            self.recoverySamples = 0
            self.reason = "系统内存警告：刮削/上传降为 1 路并释放缓存"
            PeachLog("内存守卫：收到系统内存警告，强制单路并释放索引/并发缓存")
            NotificationCenter.default.post(name: Self.memoryWarningDidFire, object: nil)
            self.evaluate(reason: self.reason)
        }
    }

    private func tick() {
        let now = Date()
        let totalMB = Int(ProcessInfo.processInfo.physicalMemory / 1024 / 1024)
        let available = Self.readAvailableMB()
        let process = Self.readProcessMB()
        lastAvailableMB = available
        lastProcessMB = process

        if !pressureOverride {
            if available < 64 || process > totalMB * 65 / 100 {
                if !pressure {
                    pressure = true
                    warningAt = now
                    recoverySamples = 0
                    reason = "可用内存低于 64MB，进入压力降级"
                    NotificationCenter.default.post(name: Self.memoryWarningDidFire, object: nil)
                    PeachLog("内存守卫：\(reason)")
                }
            } else if available < 256 && !pressure {
                pressure = true
                warningAt = now
                recoverySamples = 0
                reason = "可用内存低于 256MB 警戒线，进入压力降级"
                PeachLog("内存守卫：\(reason)")
            } else if pressure {
                let healthy = available > 320 && process < totalMB * 55 / 100
                if healthy { recoverySamples += 1 } else { recoverySamples = 0 }
                let enoughTime: Bool
                if let warningAt { enoughTime = now.timeIntervalSince(warningAt) >= 30 } else { enoughTime = true }
                if recoverySamples >= 3 && enoughTime {
                    pressure = false
                    warningAt = nil
                    recoverySamples = 0
                    reason = "连续 3 次采样恢复，解除压力降级"
                    PeachLog("内存守卫：\(reason)，available=\(available)MB process=\(process)MB")
                }
            } else {
                reason = "正常"
            }
        } else {
            pressure = true
            reason = "手动压力模式：单路运行"
        }

        evaluate(reason: reason, available: available, totalMB: totalMB, process: process)
    }

    private func evaluate(reason: String, available: Int? = nil, totalMB: Int? = nil, process: Int? = nil) {
        let avail = available ?? lastAvailableMB
        let total = totalMB ?? Int(ProcessInfo.processInfo.physicalMemory / 1024 / 1024)
        let proc = process ?? lastProcessMB
        let isPressure = pressure || pressureOverride
        let scrape = Self.scrapeConcurrency(availableMB: avail, totalMB: total, configured: scrapeCeiling, pressure: isPressure)
        let upload = Self.uploadConcurrency(availableMB: avail, pressure: isPressure)
        let edge = Self.stillMaxEdge(availableMB: avail, pressure: isPressure)
        let snap = PeachMemorySnapshot(
            availableMB: avail,
            totalMB: total,
            processMB: proc,
            isPressure: isPressure,
            scrapeConcurrency: scrape,
            uploadConcurrency: upload,
            stillMaxEdge: edge,
            reason: reason
        )
        lock.lock()
        scrapeQueues = scrapeQueues.filter { $0.value != nil }
        for holder in scrapeQueues { holder.value?.maxConcurrentOperationCount = max(1, scrape) }
        uploadQueues = uploadQueues.filter { $0.value != nil }
        for holder in uploadQueues { holder.value?.maxConcurrentOperationCount = max(1, upload) }
        let callbacks = uploadQueueCallbacks
        lock.unlock()
        // @Published snapshot/history 只能在主线程赋值：从采样队列直接改会触发 SwiftUI 跨线程发布，
        // 在 iOS 26/27 上表现为发布瞬间界面卡死、全 App 无法操作。
        let applyOnMain: () -> Void = { [weak self] in
            guard let self else { return }
            // 发布属性绝不在持锁期间赋值：objectWillChange 同步回调里若有任何读取都会自锁主线程。
            self.snapshot = snap
            self.history.append(snap)
            if self.history.count > 60 { self.history.removeFirst(self.history.count - 60) }
            callbacks.forEach { $0() }
            NotificationCenter.default.post(
                name: Self.memoryControlDidChange,
                object: nil,
                userInfo: ["active": isPressure, "reason": reason, "scrape": scrape, "upload": upload]
            )
        }
        if Thread.isMainThread { applyOnMain() } else { DispatchQueue.main.async(execute: applyOnMain) }
    }

    public func registerScrapeQueue(_ queue: OperationQueue, ceiling: Int) {
        self.queue.async { [weak self] in
            guard let self else { return }
            self.scrapeCeiling = max(1, ceiling)
            if !self.scrapeQueues.contains(where: { $0.value === queue }) { self.scrapeQueues.append(WeakQueue(queue)) }
            self.evaluate(reason: self.reason)
        }
    }

    public func registerUploadQueue(_ queue: OperationQueue, onChange: @escaping () -> Void) {
        self.queue.async { [weak self] in
            guard let self else { return }
            if !self.uploadQueues.contains(where: { $0.value === queue }) { self.uploadQueues.append(WeakQueue(queue)) }
            self.uploadQueueCallbacks.append(onChange)
            self.evaluate(reason: self.reason)
        }
    }

    public func setScrapeCeiling(_ ceiling: Int) {
        queue.async { [weak self] in
            self?.scrapeCeiling = max(1, ceiling)
            self?.evaluate(reason: "并发上限变化")
        }
    }

    public func resetObservedStillsBytes() {
        queue.async { [weak self] in self?.stillPixelPeak = 0 }
    }

    public func observeStillPixelWidth(_ width: Int, height: Int) {
        let bytes = UInt64(max(0, width * height * 4))
        queue.async { [weak self] in
            guard let self else { return }
            self.stillPixelPeak = max(self.stillPixelPeak, bytes)
        }
    }

    public func diagnose() -> String {
        lock.lock()
        let snap = snapshot
        let peak = stillPixelPeak
        lock.unlock()
        return "可用 \(snap.availableMB)MB / 总 \(snap.totalMB)MB / 进程 \(snap.processMB)MB；刮削 \(snap.scrapeConcurrency) 路；上传 \(snap.uploadConcurrency) 路；剧照最长边 \(snap.stillMaxEdge)px；位图峰值 \(peak / 1024 / 1024)MB；\(snap.reason)"
    }

    private static func scrapeConcurrency(availableMB: Int, totalMB: Int, configured: Int, pressure: Bool) -> Int {
        if pressure { return 1 }
        if configured <= 1 { return 1 }
        // 刮削单路主要是 HTML/文本解析，实测常驻内存远低于 96MB；预留 256MB 安全垫，按 32MB/路估算，
        // 天花板提升到 12 路，由 PeachMemoryGovernor 按真实可用内存动态收敛；压力模式仍降为 1 路。
        let reserve = 256
        let perScrape = 32
        let usable = max(0, availableMB - reserve)
        let byMemory = max(1, usable / perScrape)
        let hardCeiling = max(1, min(12, configured))
        return max(1, min(hardCeiling, byMemory))
    }

    private static func uploadConcurrency(availableMB: Int, pressure: Bool) -> Int {
        if pressure { return 1 }
        let usable = max(0, availableMB - 192)
        // 115 OSS 直传支持多连接并发；每路预留约 32MB 可用内存，天花板与设置项上限一致为 6 路，压力模式仍降为 1 路。
        return max(1, min(Peach115UploadPolicy.maximumChannels, usable / 32))
    }

    private static func stillMaxEdge(availableMB: Int, pressure: Bool) -> Int {
        if pressure || availableMB < 300 { return 1080 }
        if availableMB < 700 { return 1280 }
        return 1600
    }

    private static func readAvailableMB() -> Int {
        let availableBytes = os_proc_available_memory()
        if availableBytes > 0 { return Int(availableBytes / 1024 / 1024) }
        return readSystemFreeMB()
    }

    private static func readSystemFreeMB() -> Int {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let pageSize = UInt64(vm_kernel_page_size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebounded in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebounded, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let bytes = (UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.speculative_count)) * pageSize
        return Int(bytes / 1024 / 1024)
    }

    private static func readProcessMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebounded in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebounded, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int(info.resident_size / 1024 / 1024)
    }
}

// MARK: - 看门狗（扫描、刮削、115 列目录/取链、上传同步与内存守卫统一心跳）

public final class PeachWatchdog: ObservableObject {
    public static let shared = PeachWatchdog()

    @Published public private(set) var jobs: [PeachWatchdogJob] = []
    @Published public private(set) var totalTimeouts: Int = 0

    private var registry: [UUID: Job] = [:]
    private let queue = DispatchQueue(label: "com.hzs.mom.mompeach.watchdog", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lock = PeachLock()

    private final class Job {
        var info: PeachWatchdogJob
        let onTimeout: (() -> Void)?
        let onHeartbeatLost: (() -> Void)?
        var timeoutFired = false
        init(info: PeachWatchdogJob, onTimeout: (() -> Void)?, onHeartbeatLost: (() -> Void)?) {
            self.info = info
            self.onTimeout = onTimeout
            self.onHeartbeatLost = onHeartbeatLost
        }
    }

    private init() {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in self?.check() }
        source.resume()
        timer = source
    }

    @discardableResult
    public func start(name: String, kind: String, timeout: TimeInterval = 60, note: String = "", onTimeout: (() -> Void)? = nil, onHeartbeatLost: (() -> Void)? = nil) -> UUID? {
        let id = UUID()
        let now = Date()
        let job = Job(
            info: PeachWatchdogJob(id: id, name: name, kind: kind, timeout: max(1, timeout), startedAt: now, lastHeartbeat: now, state: .running, note: note, recoveryCount: 0),
            onTimeout: onTimeout,
            onHeartbeatLost: onHeartbeatLost
        )
        // 不再 queue.sync 等看门狗后台队列：主线程/扫描线程只投递注册，永不参与同步等待。
        queue.async { [weak self] in
            guard let self else { return }
            self.registry[id] = job
            self.publish()
        }
        return id
    }

    public func beat(_ id: UUID?, note: String? = nil) {
        guard let id else { return }
        queue.async { [weak self] in
            guard let self, let job = self.registry[id], job.info.state == .running else { return }
            job.info.lastHeartbeat = Date()
            if let note { job.info.note = note }
            self.publish()
        }
    }

    public func finish(_ id: UUID?, note: String? = nil, timedOut: Bool = false) {
        guard let id else { return }
        queue.async { [weak self] in
            guard let self, let job = self.registry[id] else { return }
            job.info.state = timedOut ? .timedOut : .finished
            if let note { job.info.note = note }
            self.registry.removeValue(forKey: id)
            self.publish()
        }
    }

    public func cancel(_ id: UUID?, note: String? = nil) {
        guard let id else { return }
        queue.async { [weak self] in
            guard let self, let job = self.registry[id] else { return }
            job.info.state = .cancelled
            if let note { job.info.note = note }
            self.registry.removeValue(forKey: id)
            self.publish()
        }
    }

    public func cancelAll(kind: String? = nil, reason: String = "任务停止") {
        queue.async { [weak self] in
            guard let self else { return }
            let keys = self.registry.keys.filter { kind == nil || self.registry[$0]?.info.kind == kind }
            for key in keys {
                guard let job = self.registry[key] else { continue }
                job.info.state = .cancelled
                job.info.note = reason
                for handler in self.heartbeatHandlersLocked(kind: job.info.kind) { handler() }
                self.registry.removeValue(forKey: key)
            }
            self.publish()
        }
    }

    public func cancel(kind: String, reason: String = "任务停止") {
        cancelAll(kind: kind, reason: reason)
    }

    private var heartbeatHandlers: [String: [() -> Void]] = [:]
    public func register(kind: String, onHeartbeatLost: @escaping () -> Void) {
        queue.async { [weak self] in
            self?.heartbeatHandlers[kind, default: []].append(onHeartbeatLost)
        }
    }

    private func heartbeatHandlersLocked(kind: String) -> [() -> Void] {
        heartbeatHandlers[kind] ?? []
    }

    private func check() {
        let now = Date()
        var fired: [(Job, Bool)] = []
        for job in registry.values where job.info.state == .running {
            let idle = now.timeIntervalSince(job.info.lastHeartbeat)
            if idle > job.info.timeout && !job.timeoutFired {
                job.timeoutFired = true
                job.info.state = .timedOut
                job.info.note = "超过 \(Int(job.info.timeout))s 无心跳"
                job.info.recoveryCount += 1
                fired.append((job, true))
            }
        }
        if !fired.isEmpty {
            for (job, _) in fired {
                PeachDiagnostics.shared.error("看门狗超时：\(job.info.kind) \(job.info.name) 已 \(Int(job.info.timeout))s 无心跳，触发恢复")
            }
            publish(timeoutIncrement: fired.count)
        }
        for (job, _) in fired {
            let timeoutHandler = job.onTimeout
            let lostHandlers = heartbeatHandlers[job.info.kind] ?? []
            DispatchQueue.global(qos: .utility).async {
                timeoutHandler?()
                lostHandlers.forEach { $0() }
            }
        }
    }

    private func publish(timeoutIncrement: Int = 0) {
        let list = registry.values.map(\.info).sorted { $0.startedAt > $1.startedAt }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.jobs = list
            if timeoutIncrement > 0 { self.totalTimeouts += timeoutIncrement }
        }
    }

    /// 真实竞速超时：传统 withThrowingTaskGroup 在超时子任务抛错后会等待另一个未响应取消的子任务，
    /// 导致“已超时但仍永不返回”。这里用 continuation 一次性 resume + 主动取消工作/计时任务，保证超时立即返回。
    private final class PeachTimeoutRace<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var work: Task<Void, Never>?
        private var timer: Task<Void, Never>?
        private var finished = false

        func install(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock()
            if finished {
                lock.unlock()
                continuation.resume(throwing: PeachError.cancelled)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func setWork(_ task: Task<Void, Never>) {
            lock.lock()
            let done = finished
            if !done { work = task }
            lock.unlock()
            if done { task.cancel() }
        }

        func setTimer(_ task: Task<Void, Never>) {
            lock.lock()
            let done = finished
            if !done { timer = task }
            lock.unlock()
            if done { task.cancel() }
        }

        func resume(_ result: Result<T, Error>) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            let work = self.work
            let timer = self.timer
            self.work = nil
            self.timer = nil
            lock.unlock()
            timer?.cancel()
            work?.cancel()
            continuation?.resume(with: result)
        }
    }

    public static func withTimeout<T>(_ seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = PeachTimeoutRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                race.install(continuation)
                let work = Task {
                    do { race.resume(.success(try await operation())) }
                    catch { race.resume(.failure(error)) }
                }
                race.setWork(work)
                let timer = Task {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
                        race.resume(.failure(PeachError.message("操作超时（\(Int(seconds)) 秒）")))
                    } catch {
                        // 计时任务被取消：工作或外层取消已完成竞速
                    }
                }
                race.setTimer(timer)
            }
        } onCancel: {
            race.resume(.failure(PeachError.cancelled))
        }
    }
}