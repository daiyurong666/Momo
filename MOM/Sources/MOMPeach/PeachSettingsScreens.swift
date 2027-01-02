import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Network
import MOMDesign
import CryptoKit

// MARK: - 5.1 播放设置键（与 MOMPlayer 共享 UserDefaults）
public enum PeachPlaybackKeys {
    public static let seekSeconds = "PeachSeekSecondsPerScreen"
    public static let pictureInPicture = "PeachPictureInPictureMode"
    public static let afterPlayback = "PeachAfterPlaybackMode"
    public static let holdSpeed = "PeachHoldSpeedRate"
    public static let idleHide = "PeachFullscreenIdleHideSeconds"
    public static let qualityCap = "PeachQualityCap"
    public static let qualityGoal = "PeachQualityGoalHeight"
    public static let theater = "PeachTheaterMode"

    public static func seekSecondsValue() -> Int {
        let value = UserDefaults.standard.integer(forKey: seekSeconds)
        return [60, 90, 120].contains(value) ? value : 90
    }

    public static func idleHideValue() -> Int {
        let value = UserDefaults.standard.integer(forKey: idleHide)
        if UserDefaults.standard.object(forKey: idleHide) == nil { return 3 }
        return (value == 5 || value == 10) ? value : 3
    }

    public static func afterPlaybackValue() -> Int {
        let value = UserDefaults.standard.integer(forKey: afterPlayback)
        return (0...4).contains(value) ? value : 0
    }

    public static func pictureInPictureValue() -> Int {
        let value = UserDefaults.standard.integer(forKey: pictureInPicture)
        return (0...2).contains(value) ? value : 0
    }

    public static func holdSpeedValue() -> Double {
        let value = UserDefaults.standard.double(forKey: holdSpeed)
        if UserDefaults.standard.object(forKey: holdSpeed) == nil { return 2.0 }
        return value > 0 ? value : 0
    }

    public static func qualityCapValue() -> Int {
        let value = UserDefaults.standard.integer(forKey: qualityCap)
        return (0...4).contains(value) ? value : 0
    }

    public static func qualityGoalValue() -> Int {
        let stored = UserDefaults.standard.object(forKey: qualityGoal) as? NSNumber
        let value = stored?.intValue ?? 1080
        return [480, 720, 1080, 2160].contains(value) ? value : 1080
    }

    public static let afterNames = ["停下", "循环播放", "播下一集", "播列表下一条", "自动返回"]
    public static let pipNames = ["关", "开 · 顶栏按钮", "自动 · 退后台缩小"]

    public static var summary: String {
        let seek = seekSecondsValue()
        let pip = picShortName(pictureInPictureValue())
        let after = afterNames[min(max(0, afterPlaybackValue()), afterNames.count - 1)]
        return "横滑 \(seek) 秒 · 画中画 \(pip) · 播完 \(after)"
    }

    private static func picShortName(_ mode: Int) -> String {
        switch mode {
        case 1: return "开"
        case 2: return "自动"
        default: return "关"
        }
    }
}

// MARK: - 播放设置页（5.1 PeachPlaybackSettingsViewController 8 行）

public struct PeachPlaybackSettingsView: View {
    @AppStorage(PeachPlaybackKeys.seekSeconds) private var seekSeconds = 90
    @AppStorage(PeachPlaybackKeys.pictureInPicture) private var pipMode = 0
    @AppStorage(PeachPlaybackKeys.afterPlayback) private var afterMode = 0
    @AppStorage(PeachPlaybackKeys.holdSpeed) private var holdSpeed = 2.0
    @AppStorage(PeachPlaybackKeys.idleHide) private var idleHide = 3
    @AppStorage(PeachPlaybackKeys.qualityCap) private var qualityCap = 0
    @AppStorage(PeachPlaybackKeys.qualityGoal) private var qualityGoal = 1080
    @AppStorage(PeachPlaybackKeys.theater) private var theater = false

    public init() {}

    private var effectiveIdleHide: Int { (idleHide == 5 || idleHide == 10) ? idleHide : 3 }
    private var idleText: String { "\(effectiveIdleHide) 秒" }
    private var holdText: String { holdSpeed <= 0 ? "关" : String(format: "%g×", holdSpeed) }
    private var qualityCapText: String {
        switch qualityCap {
        case 1: return "最高 1080p"
        case 2: return "最高 720p"
        case 3: return "最高 480p"
        case 4: return "省流 360p"
        default: return "自动（不限制）"
        }
    }
    private var qualityGoalText: String {
        switch qualityGoal {
        case 480: return "标清 480p"
        case 720: return "高清 720p"
        case 2160: return "4K 2160p"
        default: return "全高清 1080p"
        }
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text("WM 播放器")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TextColor.secondary)
                        .padding(.horizontal, Space.xs)

                    PeachSettingGroup {
                        choiceRow("横滑一屏秒数", symbol: "arrow.left.and.right", value: "\(seekSeconds) 秒") {
                            ForEach([60, 90, 120], id: \.self) { value in
                                Button {
                                    seekSeconds = value
                                } label: {
                                    Label("\(value) 秒", systemImage: seekSeconds == value ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        choiceRow("画中画", symbol: "pip", value: PeachPlaybackKeys.pipNames[max(0, min(2, pipMode))]) {
                            ForEach(0..<3, id: \.self) { value in
                                Button {
                                    pipMode = value
                                } label: {
                                    Label(PeachPlaybackKeys.pipNames[value], systemImage: pipMode == value ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        choiceRow("播完之后", symbol: "forward.end", value: PeachPlaybackKeys.afterNames[max(0, min(4, afterMode))]) {
                            ForEach(0..<5, id: \.self) { value in
                                Button {
                                    afterMode = value
                                } label: {
                                    Label(PeachPlaybackKeys.afterNames[value], systemImage: afterMode == value ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        choiceRow("长按倍速", symbol: "speedometer", value: holdText) {
                            ForEach([0.0, 1.5, 2.0, 3.0], id: \.self) { value in
                                Button {
                                    holdSpeed = value
                                } label: {
                                    Label(value <= 0 ? "关" : String(format: "%g×", value), systemImage: abs(holdSpeed - value) < 0.01 ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        choiceRow("自动隐藏播放控件", symbol: "timer", value: idleText) {
                            ForEach([3, 5, 10], id: \.self) { value in
                                Button {
                                    idleHide = value
                                } label: {
                                    Label("\(value) 秒", systemImage: effectiveIdleHide == value ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        choiceRow("画质上限", symbol: "4k.tv", value: qualityCapText) {
                            ForEach(0..<5, id: \.self) { value in
                                Button {
                                    qualityCap = value
                                } label: {
                                    Label(capTitle(value), systemImage: qualityCap == value ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        choiceRow("画质目标", symbol: "scope", value: qualityGoalText) {
                            ForEach([480, 720, 1080, 2160], id: \.self) { value in
                                Button {
                                    qualityGoal = value
                                } label: {
                                    Label(goalTitle(value), systemImage: qualityGoal == value ? "checkmark" : "")
                                }
                            }
                        }
                        PeachSettingDivider()
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "theatermasks.fill", tone: .purple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("剧场模式")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(theater ? "开 · 模糊氛围底" : "关")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Spacer(minLength: 0)
                            Toggle("", isOn: $theater)
                                .labelsHidden()
                                .tint(Brand.accent)
                        }
                        .padding(.horizontal, Space.md)
                        .momCardRow()
                    }

                    Text("横滑：手指从屏幕一侧滑到另一侧对应的快进 / 退回秒数，拖动时浮层显示差值。画中画“自动”：退到后台时由系统缩小成小窗，仅内嵌播放时生效。播完之后：对全局生效，“播下一集 / 播列表下一条”需当前页面有选集或播放队列，否则按“停下”处理。长按倍速：按住画面时临时加速，松手恢复。画质上限：对 HLS 多码率生效（分辨率与峰值码率择低），本地文件由系统忽略；自动 = 不干预。剧场模式：视频层下垫同源模糊放大层，竖屏黑边变成画面本身的氛围底。")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.horizontal, Space.xs)
                        .padding(.top, Space.xs)
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .navigationTitle("播放")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private func capTitle(_ value: Int) -> String {
        switch value {
        case 1: return "最高 1080p"
        case 2: return "最高 720p"
        case 3: return "最高 480p"
        case 4: return "省流 360p"
        default: return "自动（不限制）"
        }
    }

    private func goalTitle(_ value: Int) -> String {
        switch value {
        case 480: return "标清 480p"
        case 720: return "高清 720p"
        case 2160: return "4K 2160p"
        default: return "全高清 1080p"
        }
    }

    private func choiceRow<Content: View>(_ title: String, symbol: String, value: String, @ViewBuilder menu: () -> Content) -> some View {
        HStack(spacing: Space.sm) {
            MOMRowIcon(symbol: symbol)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Menu {
                menu()
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(TextColor.secondary.opacity(0.7))
                }
            }
            .buttonStyle(.momRowPress)
        }
        .padding(.horizontal, Space.md)
        .momCardRow()
    }
}

// MARK: - 通用设置组件

struct PeachSettingGroup<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        GlassCard(radius: Radius.card, padding: 0) {
            VStack(spacing: 0) {
                content
            }
        }
    }
}

struct PeachSettingDivider: View {
    var body: some View {
        Divider().padding(.leading, 50)
    }
}

struct PeachSettingInfoRow: View {
    let title: String
    let subtitle: String?
    let symbol: String

    init(_ title: String, subtitle: String? = nil, symbol: String) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.sm) {
            MOMRowIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.md)
        .momCardRow()
    }
}

// MARK: - 连通性检测（NWPathMonitor + 真实 HEAD 探测）

public final class PeachConnectivityMonitor: ObservableObject {
    @Published public private(set) var statusText: String = "检测中…"
    @Published public private(set) var isProbing = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "mom.peach.connectivity")
    private var pathSatisfied = false
    private var started = false

    public init() {}

    public func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pathSatisfied = path.status == .satisfied
                if !self.isProbing {
                    self.statusText = path.status == .satisfied ? "网络路径可用" : "连接失败"
                }
            }
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        guard started else { return }
        started = false
        monitor.cancel()
    }

    @MainActor
    public func probe() async -> Bool {
        guard !isProbing else { return false }
        isProbing = true
        statusText = "检测中…"
        defer { isProbing = false }
        guard let url = URL(string: "https://www.apple.com/library/test/success.html") else {
            statusText = "连接失败"
            return false
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code >= 200 && code < 400 {
                statusText = "连接成功"
                return true
            }
            statusText = pathSatisfied ? "目标探测失败，系统路径可用" : "连接失败"
            return false
        } catch {
            statusText = pathSatisfied ? "目标探测失败，系统路径可用" : "连接失败"
            return false
        }
    }
}

// MARK: - 115 云下载保存目录（未登录先登录，登录后自动选目录）

public struct PeachOfflineDirectoryScreen: View {
    @StateObject private var store = Peach115AccountStore.shared
    @State private var reloadToken = UUID()

    public init() {}

    public var body: some View {
        Group {
            if let account = store.accounts.first {
                Peach115DirectoryPickerView(
                    accountID: account.id,
                    title: "选择 115 云下载保存目录",
                    actionTitle: "保存到此目录",
                    showsCloseButton: false
                ) { cid, _, path in
                    Peach115OfflineDirectoryStore.save(accountID: account.id, directoryID: cid, path: path == "/" ? "/" : path)
                }
                .id("\(account.id)-\(reloadToken.uuidString)")
            } else {
                Peach115LoginView(outcome: .offlineDirectory)
            }
        }
    }
}

// MARK: - 账本备份（真实导出/恢复 JSON，本地保留 10 份，登录 115 时同步到保存目录）

public struct PeachLedgerBackupView: View {
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var accounts = Peach115AccountStore.shared
    @State private var backups: [URL] = []
    @State private var statusText = ""
    @State private var busy = false
    @State private var showImporter = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    public init() {}

    private var backupDirectory: URL {
        let url = PeachPaths.documentsRoot.appendingPathComponent("LedgerBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            Text("账本备份")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("导出 / 恢复到 115 目录 · 保留 10 份 · 当前 \(backups.count) 份本机备份")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                            Text("媒体库共 \(library.items.count) 条记录（已入库 \(library.importedItems.count) 条）。导出内容仅包含媒体库索引与元数据，不包含 115 Cookie。")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                        }
                    }

                    HStack(spacing: Space.sm) {
                        Button {
                            exportBackup()
                        } label: {
                            Label(busy ? "正在导出…" : "导出备份", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(NativeLiquidGlassButtonStyle(.prominent))
                        .disabled(busy)

                        Button {
                            showImporter = true
                        } label: {
                            Label("导入恢复", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                        .disabled(busy)
                    }

                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Space.xs)
                    }

                    if backups.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.lg) {
                            Text("还没有导出过备份")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        Text("本机备份（最近 10 份）")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(TextColor.secondary)
                            .padding(.horizontal, Space.xs)
                        PeachSettingGroup {
                            ForEach(backups, id: \.self) { url in
                                HStack(spacing: Space.sm) {
                                    MOMRowIcon(symbol: "doc.text.fill", tone: .blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(url.lastPathComponent)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(fileSummary(url))
                                            .font(.caption)
                                            .foregroundStyle(TextColor.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Button("恢复") { restoreBackup(url) }
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(.horizontal, Space.md)
                                .momCardRow()
                                if url != backups.last {
                                    PeachSettingDivider()
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .navigationTitle("账本备份")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .onAppear { reloadLocalBackups() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { restoreBackup(url) }
            case .failure(let error):
                showAlert(title: "导入失败", message: error.localizedDescription)
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("知道了") {}
        } message: {
            Text(alertMessage)
        }
    }

    private func exportBackup() {
        guard !busy else { return }
        busy = true
        statusText = "正在导出…"
        let payload = LedgerPayload(version: 1, exportedAt: Date(), items: library.items)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else {
            busy = false
            showAlert(title: "导出失败", message: "媒体库索引编码失败")
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "momo-ledger-\(formatter.string(from: Date())).json"
        let target = backupDirectory.appendingPathComponent(fileName)
        do {
            try data.write(to: target, options: .atomic)
            pruneBackups()
            reloadLocalBackups()
            statusText = "已导出到本机：\(fileName)（\(data.count) 字节）"
        } catch {
            busy = false
            showAlert(title: "导出失败", message: error.localizedDescription)
            return
        }

        guard let account = accounts.activeAccount ?? accounts.accounts.first else {
            busy = false
            statusText += "；未登录 115，仅保存本机"
            return
        }
        let directoryID = Peach115OfflineDirectoryStore.directoryID.isEmpty ? "0" : Peach115OfflineDirectoryStore.directoryID
        let targetAccount = Peach115OfflineDirectoryStore.accountID.isEmpty ? account.id : Peach115OfflineDirectoryStore.accountID
        Task {
            do {
                let ticket = try await Peach115Client.shared.prepareUpload(
                    fileName: fileName,
                    fileSize: UInt64(data.count),
                    directoryID: directoryID,
                    accountID: targetAccount
                )
                try await Peach115Client.shared.commitUpload(ticket: ticket, fileData: data, fileName: fileName, reuse: false)
                await MainActor.run {
                    busy = false
                    statusText += "；已同步到 115 目录 \(Peach115OfflineDirectoryStore.directoryPath.isEmpty ? directoryID : Peach115OfflineDirectoryStore.directoryPath)"
                }
            } catch {
                await MainActor.run {
                    busy = false
                    statusText += "；115 同步失败（本机备份已保留）：\(error.localizedDescription)"
                }
            }
        }
    }

    private func restoreBackup(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            let payload = try decoder.decode(LedgerPayload.self, from: data)
            var restored = 0
            for item in payload.items {
                library.update(item: item)
                restored += 1
            }
            statusText = "已从 \(url.lastPathComponent) 恢复 \(restored) 条记录"
        } catch {
            showAlert(title: "恢复失败", message: "备份文件无法解析：\(error.localizedDescription)")
        }
    }

    private func reloadLocalBackups() {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        backups = files
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { (modDate($0) ?? .distantPast) > (modDate($1) ?? .distantPast) }
    }

    private func pruneBackups() {
        reloadLocalBackups()
        for url in backups.dropFirst(10) {
            try? FileManager.default.removeItem(at: url)
        }
        reloadLocalBackups()
    }

    private func modDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private func fileSummary(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = PeachTrafficMeter.formatBytes(values?.fileSize ?? 0)
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        let date = values?.contentModificationDate.map { formatter.string(from: $0) } ?? ""
        return "\(size) · \(date)"
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showAlert = true
    }
}

private struct LedgerPayload: Codable {
    let version: Int
    let exportedAt: Date
    let items: [PeachLibraryItem]
}

// MARK: - 缓存管理（真实目录与 URLCache 统计/清理）

public struct PeachCacheManagementView: View {
    private struct CacheCategory: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let bytes: Int64
        let clearable: Bool
    }

    @State private var categories: [CacheCategory] = []
    @State private var loading = true
    @State private var statusText = ""
    @State private var showConfirm = false

    public init() {}

    private var totalBytes: Int64 {
        categories.reduce(0) { $0 + $1.bytes }
    }

    private func shareText(for category: CacheCategory) -> String {
        let total = totalBytes
        guard total > 0 else { return "0%" }
        let value = Double(category.bytes) / Double(total) * 100
        if value > 0, value < 0.1 { return "<0.1%" }
        return String(format: "%.1f%%", value)
    }

    private var cacheRingSlices: [CacheDistributionRing.Slice] {
        let positive = categories.filter { $0.bytes > 0 }
        let sum = positive.reduce(Int64(0)) { $0 + $1.bytes }
        guard sum > 0 else { return [] }
        var cursor: CGFloat = 0
        return positive.map { category in
            let fraction = CGFloat(category.bytes) / CGFloat(sum)
            let slice = CacheDistributionRing.Slice(
                id: category.id,
                color: CacheDistributionRing.color(for: category.id),
                start: cursor,
                end: min(1, cursor + fraction)
            )
            cursor += fraction
            return slice
        }
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            HStack(alignment: .center, spacing: Space.md) {
                                VStack(alignment: .leading, spacing: Space.xs) {
                                    Text("空间占用")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(loading ? "正在统计…" : PeachTrafficMeter.formatBytes(Int(totalBytes)))
                                        .font(.title2.weight(.bold))
                                        .foregroundStyle(.primary)
                                    if loading {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 6) {
                                            ForEach(categories) { category in
                                                HStack(alignment: .top, spacing: 6) {
                                                    Circle()
                                                        .fill(CacheDistributionRing.color(for: category.id))
                                                        .frame(width: 8, height: 8)
                                                        .padding(.top, 4)
                                                    VStack(alignment: .leading, spacing: 1) {
                                                        Text(category.title)
                                                            .font(.caption2)
                                                            .foregroundStyle(TextColor.secondary)
                                                            .fixedSize(horizontal: false, vertical: true)
                                                        Text(shareText(for: category))
                                                            .font(.caption2.weight(.semibold))
                                                            .foregroundStyle(.primary)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                                CacheDistributionRing(slices: cacheRingSlices, totalBytes: totalBytes)
                                    .frame(width: 104, height: 104)
                                    .accessibilityHidden(true)
                            }
                            Text("图片与网络响应来自系统 URLCache；临时文件、日志、女优头像缓存可直接清理。刮削产物（封面 / NFO / 剧照）未纳入清理，避免破坏媒体库。")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                            Button {
                                showConfirm = true
                            } label: {
                                Label("清理缓存", systemImage: "trash")
                            }
                            .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                            .disabled(loading)
                            if !statusText.isEmpty {
                                Text(statusText)
                                    .font(.footnote)
                                    .foregroundStyle(TextColor.secondary)
                            }
                        }
                    }

                    PeachSettingGroup {
                        ForEach(categories) { category in
                            HStack(spacing: Space.sm) {
                                MOMRowIcon(symbol: category.symbol)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(category.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(TextColor.secondary)
                                }
                                Spacer(minLength: 0)
                                Text(PeachTrafficMeter.formatBytes(Int(category.bytes)))
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(TextColor.secondary)
                            }
                            .padding(.horizontal, Space.md)
                            .momCardRow()
                            if category.id != categories.last?.id {
                                PeachSettingDivider()
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .navigationTitle("缓存管理")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .onAppear { reload() }
        .alert("清理缓存", isPresented: $showConfirm) {
            Button("清理", role: .destructive) { clearCaches() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理 URLCache、临时文件、日志与女优头像缓存，不会删除媒体库刮削产物或本机视频。")
        }
    }

    private func reload() {
        loading = true
        let covers = PeachPaths.avatarsRoot
        let logs = PeachPaths.logsRoot
        let tmp = FileManager.default.temporaryDirectory
        let networkBytes = Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
        Task.detached(priority: .utility) {
            let avatarBytes = Self.bytes(in: covers)
            let logBytes = Self.bytes(in: logs)
            let tmpBytes = Self.bytes(in: tmp, skipPrefix: "mom-peach")
            let result: [CacheCategory] = [
                CacheCategory(id: "network", title: "网络响应与图片缓存", subtitle: "URLCache 磁盘 + 内存", symbol: "photo.on.rectangle.angled", bytes: networkBytes, clearable: true),
                CacheCategory(id: "avatars", title: "女优头像缓存", subtitle: "可重新下载", symbol: "person.crop.circle", bytes: Int64(avatarBytes), clearable: true),
                CacheCategory(id: "tmp", title: "临时文件", subtitle: "系统临时目录", symbol: "folder.badge.gearshape", bytes: Int64(tmpBytes), clearable: true),
                CacheCategory(id: "logs", title: "运行日志", subtitle: "诊断日志文件", symbol: "doc.text", bytes: Int64(logBytes), clearable: true),
            ]
            await MainActor.run {
                categories = result
                loading = false
            }
        }
    }

    private func clearCaches() {
        URLCache.shared.removeAllCachedResponses()
        Self.clearDirectory(PeachPaths.avatarsRoot)
        Self.clearDirectory(PeachPaths.logsRoot)
        Self.clearDirectory(FileManager.default.temporaryDirectory, skipPrefix: "mom-peach")
        statusText = "已清理缓存"
        reload()
    }

    nonisolated private static func bytes(in directory: URL, skipPrefix: String = "") -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if !skipPrefix.isEmpty, url.lastPathComponent.hasPrefix(skipPrefix) { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    nonisolated private static func clearDirectory(_ directory: URL, skipPrefix: String = "") {
        guard let contents = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in contents {
            if !skipPrefix.isEmpty, url.lastPathComponent.hasPrefix(skipPrefix) { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - 缓存分布环形图（真实字节占比 + 出现/更新动画）

private struct CacheDistributionRing: View {
    struct Slice: Identifiable {
        let id: String
        let color: Color
        let start: CGFloat
        let end: CGFloat
    }

    let slices: [Slice]
    let totalBytes: Int64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0

    private var signature: String {
        slices.map { "\($0.id):\(String(format: "%.6f", Double($0.end - $0.start)))" }.joined(separator: "|") + "#\(totalBytes)"
    }

    static func color(for id: String) -> Color {
        switch id {
        case "network": return Color(light: 0x0A66D6, dark: 0x0A84FF)
        case "avatars": return StateColor.warningText
        case "tmp": return Color(light: 0x1F7A34, dark: 0x30D158)
        case "logs": return StateColor.errorText
        default: return Color.gray
        }
    }

    var body: some View {
        ZStack {
            CacheRingCanvas(slices: slices, progress: progress)
            if totalBytes == 0 {
                Text("0 B")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
            }
        }
        .padding(6)
        .onAppear { restartAnimation() }
        .onChange(of: signature) { _ in restartAnimation() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("缓存分类占比环形图")
    }

    private func restartAnimation() {
        progress = 0
        if reduceMotion {
            progress = 1
        } else {
            withAnimation(.spring(response: 0.9, dampingFraction: 0.86)) {
                progress = 1
            }
        }
    }
}

private struct CacheRingCanvas: View, Animatable {
    let slices: [CacheDistributionRing.Slice]
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let lineWidth: CGFloat = 12
            let radius = max(0, min(size.width, size.height) / 2 - lineWidth / 2)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let clamped = max(0, min(1, progress))

            var track = Path()
            track.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            context.stroke(
                track,
                with: .color(Color.primary.opacity(0.12)),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
            )

            for slice in slices {
                let rawSpan = max(0, slice.end - slice.start)
                let span = rawSpan * clamped
                guard span > 0.00001 else { continue }
                if rawSpan >= 0.9999 {
                    context.stroke(
                        track,
                        with: .color(slice.color),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                    )
                    continue
                }
                let startDegrees = Double(slice.start) * 360 * Double(clamped) - 90
                let endDegrees = startDegrees + Double(span) * 360
                var arc = Path()
                arc.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(startDegrees),
                    endAngle: .degrees(endDegrees),
                    clockwise: false
                )
                context.stroke(
                    arc,
                    with: .color(slice.color),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                )
            }
        }
    }
}

// MARK: - 扫描流量（真实字节统计）

public struct PeachTrafficView: View {
    @State private var snapshot = PeachTrafficMeter.shared.snapshot()
    @State private var showResetConfirm = false

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("本月扫描流量")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(PeachTrafficMeter.formatBytes(snapshot.total))
                                .font(.title2.weight(.bold))
                                .foregroundStyle(Brand.accentText)
                            Text("统计周期：\(snapshot.month) · 来源：115 列目录、播放取链、上传与 115 接口的真实响应/请求字节。")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                            Button {
                                snapshot = PeachTrafficMeter.shared.snapshot()
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .frame(height: 38)
                            }
                            .buttonStyle(.momRowPress)
                            .modifier(PeachGlassPillModifier())
                            .padding(.top, Space.xs)
                        }
                    }

                    if snapshot.total == 0 {
                        GlassCard(radius: Radius.card, padding: Space.lg) {
                            Text("本月暂无已计量流量。完成一次 115 列目录或播放取链后会显示真实统计。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        section(title: "分类流量", rows: snapshot.categories)
                        if !snapshot.directories.isEmpty {
                            section(title: "目录流量（最近列目录）", rows: snapshot.directories)
                        }
                    }

                    Button(role: .destructive) {
                        showResetConfirm = true
                    } label: {
                        Text("重置本月统计")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.momRowPress)
                    .modifier(PeachGlassPillModifier())
                    .foregroundStyle(StateColor.errorText)
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .navigationTitle("扫描流量")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .onAppear { snapshot = PeachTrafficMeter.shared.snapshot() }
        .alert("重置本月统计", isPresented: $showResetConfirm) {
            Button("重置", role: .destructive) {
                PeachTrafficMeter.shared.resetCurrentMonth()
                snapshot = PeachTrafficMeter.shared.snapshot()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清零本机本月计量数据，不影响 115 网盘中的任何内容。")
        }
    }

    private func section(title: String, rows: [(name: String, bytes: Int)]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(TextColor.secondary)
                .padding(.horizontal, Space.xs)
            PeachSettingGroup {
                ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                    HStack {
                        Text(pair.element.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Text(PeachTrafficMeter.formatBytes(pair.element.bytes))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(TextColor.secondary)
                    }
                    .padding(.horizontal, Space.md)
                    .momCardRow()
                    if pair.offset != rows.count - 1 {
                        PeachSettingDivider()
                    }
                }
            }
        }
    }
}

// MARK: - 下载与磁力（下载中心 + 115 云下载真实任务列表）

public struct PeachDownloadsHubView: View {
    @StateObject private var accounts = Peach115AccountStore.shared
    @Namespace private var downloadNamespace
    @State private var segment = 0
    @State private var tasks: [Peach115OfflineTask] = []
    @State private var page = 1
    @State private var pageCount = 1
    @State private var totalCount = 0
    @State private var loading = false
    @State private var errorText = ""

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: Space.sm) {
                Picker("下载类型", selection: $segment) {
                    Text("导出中心").tag(0)
                    Text("本机下载").tag(1)
                    Text("115 云下载").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.sm)
                .onChange(of: segment) { value in
                    if value == 2 && tasks.isEmpty && !loading { loadPage(1) }
                }

                Group {
                    if segment == 0 {
                        PeachExportCenterList()
                    } else if segment == 1 {
                        PeachNativeDownloadsView()
                    } else {
                        ScrollView {
                            cloudDownloadPanel
                                .padding(.horizontal, Space.margin)
                                .padding(.vertical, Space.sm)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .navigationTitle("下载与磁力")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private var cloudDownloadPanel: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if accounts.accounts.isEmpty {
                GlassCard(radius: Radius.card, padding: Space.md) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("尚未登录 115 网盘")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("登录 115 后即可读取云下载任务与失败原因。")
                            .font(.subheadline)
                            .foregroundStyle(TextColor.secondary)
                        NavigationLink {
                            Peach115LoginView(outcome: .offlineDirectory)
                                .momZoomDestination(id: "downloads-115-login", in: downloadNamespace)
                        } label: {
                            Text("登录 115 网盘")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .frame(height: 40)
                                .modifier(PeachGlassPillModifier())
                                .momZoomSource(id: "downloads-115-login", in: downloadNamespace)
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("115 云下载")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("共 \(totalCount) 个任务 · 第 \(page) / \(pageCount) 页")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                    }
                    Spacer(minLength: 0)
                    Button {
                        loadPage(1)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 38, height: 38)
                            .modifier(PeachGlassPillModifier())
                    }
                    .buttonStyle(.momRowPress)
                    .disabled(loading)
                    .accessibilityLabel("刷新 115 云下载任务")
                }

                if loading && tasks.isEmpty {
                    ProgressView("正在读取 115 云下载任务…")
                        .frame(maxWidth: .infinity)
                        .padding(Space.lg)
                } else if !errorText.isEmpty {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(errorText)
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                            Button("重试") { loadPage(1) }
                                .buttonStyle(.bordered)
                        }
                    }
                } else if tasks.isEmpty {
                    GlassCard(radius: Radius.card, padding: Space.lg) {
                        Text("115 云下载当前没有任务")
                            .font(.subheadline)
                            .foregroundStyle(TextColor.secondary)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    PeachSettingGroup {
                        ForEach(tasks) { task in
                            offlineTaskRow(task)
                            if task.id != tasks.last?.id {
                                PeachSettingDivider()
                            }
                        }
                    }
                    if page < pageCount {
                        Button {
                            loadPage(page + 1)
                        } label: {
                            Text(loading ? "加载中…" : "加载下一页")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .modifier(PeachGlassPillModifier())
                        }
                        .buttonStyle(.momRowPress)
                        .disabled(loading)
                    }
                }
            }
        }
    }


    private func offlineTaskRow(_ task: Peach115OfflineTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.name)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            HStack(spacing: 8) {
                Text(PeachTrafficMeter.formatBytes(Int(min(task.bytes, Int64(Int.max)))))
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                if task.hasPercent {
                    Text(String(format: "%.1f%%", task.percent))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                }
                if task.hasStatus {
                    Text("状态 \(task.status)")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                if !task.infoHash.isEmpty {
                    Text(String(task.infoHash.prefix(12)) + "…")
                        .font(.caption.monospaced())
                        .foregroundStyle(TextColor.secondary.opacity(0.8))
                }
            }
            if task.hasPercent && task.percent > 0 && task.percent < 100 {
                ProgressView(value: task.percent, total: 100)
                    .tint(Brand.accentText)
            }
            if !task.failureReason.isEmpty {
                Text("失败原因：\(task.failureReason)")
                    .font(.caption)
                    .foregroundStyle(StateColor.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadPage(_ target: Int) {
        guard !loading else { return }
        loading = true
        errorText = ""
        Task {
                do {
                    let result = try await Peach115Client.shared.fetchOfflineTasks(page: target)
                    await MainActor.run {
                        tasks = result.tasks
                        page = result.page
                        pageCount = result.pageCount
                        totalCount = result.totalCount
                        loading = false
                    }
                } catch {
                    await MainActor.run {
                        errorText = "读取失败：\(error.localizedDescription)"
                        loading = false
                    }
                }
            }
        }
    }

// MARK: - 影片去重（按番号分组 + 可勾选删除重复 115 网盘文件）

public struct PeachDuplicateView: View {
    @StateObject private var library = PeachLibraryStore.shared
    @State private var selected = Set<String>()
    @State private var showConfirm = false
    @State private var busy = false
    @State private var statusText = ""
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    public init() {}

    private struct DuplicateGroup: Identifiable {
        let id: String
        let items: [PeachLibraryItem]
    }

    private var groups: [DuplicateGroup] {
        var map: [String: [PeachLibraryItem]] = [:]
        for item in library.items {
            let code = Self.code(for: item)
            guard !code.isEmpty else { continue }
            map[code, default: []].append(item)
        }
        return map
            .filter { $0.value.count > 1 }
            .map { DuplicateGroup(id: $0.key, items: $0.value.sorted { $0.record.name < $1.record.name }) }
            .sorted { $0.id < $1.id }
    }

    private var selectedCloudItems: [PeachLibraryItem] {
        library.items.filter { selected.contains($0.id) && isDeletableCloudItem($0) }
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("影片去重")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(groups.isEmpty ? "媒体库中没有按番号识别出的重复影片。" : "发现 \(groups.count) 组重复番号，共 \(groups.reduce(0) { $0 + $1.items.count }) 条记录。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                            Text("仅勾选 115 网盘来源且文件 ID 为纯数字的条目可执行远端删除；本机条目与缺少文件 ID 的条目不可远端删除。")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                            Button {
                                showConfirm = true
                            } label: {
                                Text(busy ? "正在删除…" : "删除所选重复文件（\(selectedCloudItems.count)）")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .frame(height: 40)
                            }
                            .buttonStyle(.momRowPress)
                            .modifier(PeachGlassPillModifier())
                            .disabled(busy || selectedCloudItems.isEmpty)
                            .opacity(selectedCloudItems.isEmpty ? 0.5 : 1)
                            if !statusText.isEmpty {
                                Text(statusText)
                                    .font(.footnote)
                                    .foregroundStyle(TextColor.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(group.id)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(TextColor.secondary)
                                .padding(.horizontal, Space.xs)
                            PeachSettingGroup {
                                ForEach(group.items) { item in
                                    duplicateRow(item)
                                    if item.id != group.items.last?.id {
                                        PeachSettingDivider()
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .navigationTitle("影片去重")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .alert("删除重复文件", isPresented: $showConfirm) {
            Button("删除 \(selectedCloudItems.count) 个 115 文件", role: .destructive) { deleteSelected() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从 115 网盘回收站删除所选文件，并同步移除本机媒体库记录。此操作不可撤销。")
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("知道了") {}
        } message: {
            Text(alertMessage)
        }
    }

    private func duplicateRow(_ item: PeachLibraryItem) -> some View {
        let deletable = isDeletableCloudItem(item)
        return Button {
            guard deletable else { return }
            if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
        } label: {
            HStack(spacing: Space.sm) {
                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : (deletable ? "circle" : "slash.circle"))
                    .foregroundStyle(deletable ? Brand.accentText : TextColor.secondary.opacity(0.6))
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.record.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(deletable ? .primary : TextColor.secondary)
                        .lineLimit(2)
                    Text("\(item.record.source == .cloud115 ? "115 网盘" : "本机") · \(PeachTrafficMeter.formatBytes(Int(min(item.record.bytes, UInt64(Int.max))))) · \(deletable ? "文件 ID \(item.record.remoteIdentifier)" : "不可远端删除")")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.momRowPress)
        .disabled(!deletable)
    }

    private func isDeletableCloudItem(_ item: PeachLibraryItem) -> Bool {
        guard item.record.source == .cloud115 else { return false }
        let id = item.record.remoteIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return !id.isEmpty && id.allSatisfy { $0.isNumber }
    }

    private func deleteSelected() {
        let targets = selectedCloudItems
        guard !targets.isEmpty else { return }
        busy = true
        statusText = "正在删除 \(targets.count) 个文件…"
        Task {
            do {
                try await Peach115Client.shared.deleteItems(itemIDs: targets.map(\.record.remoteIdentifier))
                await MainActor.run {
                    for item in targets { library.remove(recordID: item.record.id) }
                    selected.subtract(targets.map(\.id))
                    busy = false
                    statusText = "已删除 \(targets.count) 个重复文件并移除本机记录"
                }
            } catch {
                await MainActor.run {
                    busy = false
                    statusText = ""
                    alertTitle = "删除失败"
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private static func code(for item: PeachLibraryItem) -> String {
        if !item.metadata.normalizedNumber.isEmpty { return item.metadata.normalizedNumber.uppercased() }
        return PeachFilenameCodeRules.code(fromFileName: item.record.name).uppercased()
    }
}
