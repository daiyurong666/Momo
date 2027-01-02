import SwiftUI
import Combine
import UIKit
import MOMCloud
import MOMDesign
import MOMGate
import MOMPeach
import MOMHuangguo
import ImmortalizerJailed

// MARK: - 5.1 SettingsViewController 对齐版设置页
/// 结构：媒体任务 7 行 + 配置 6 行 + 外观 6 行 + 数据 6 行 + 关于 2 行，
/// 并保留 MOM 自动化能力「过门能力」为独立分区；删除了未接线、无持久化的空条目。
struct SettingsSection: View {
    @AppStorage("mom.theme") private var themeRaw: String = ThemeMode.dark.rawValue
    @AppStorage("mom.dynamicBackground") private var dynamicBackground: Bool = true
    @AppStorage("mom.dynamicBackgroundStyle") private var dynamicBackgroundStyleRaw: String = DynamicBackgroundStyle.flowingGradient.rawValue
    @AppStorage("mom.privacyMode") private var privacyMode: Bool = false
    @AppStorage("PeachFlipSourceIsDiscovery") private var flipFromDiscovery: Bool = false
    @AppStorage("PeachSubtitleSearchEnabledKey") private var onlineSubtitle = true
    @AppStorage(MOMCloudConfig.enabledDefaultsKey) private var momCloudEnabled = true
    @ObservedObject private var remoteConfig = MOMRemoteConfigStore.shared

    @StateObject private var peachAccounts = Peach115AccountStore.shared
    @ObservedObject private var appIconStore = AppIconSelectionStore.shared
    @State private var exporting = false
    @State private var exportFile: ShareItem?
    @State private var exportError: String?
    @State private var lastBackupText = "还没导出过"
    @State private var trafficTotal = 0
    @State private var showLedgerSheet = false
    @State private var showIconSheet = false
    @State private var showBackgroundStyleSheet = false
    @State private var showCredentialSheet = false
    @State private var showUpdateSheet = false
    @State private var showPlaybackSheet = false
    @State private var showLibraryStatsSheet = false
    @State private var showScanTrafficSheet = false
    @Namespace private var zoomNamespace

    private var theme: ThemeMode {
        ThemeMode(rawValue: themeRaw) ?? .dark
    }

    private var backgroundStyle: DynamicBackgroundStyle {
        DynamicBackgroundStyle(rawValue: dynamicBackgroundStyleRaw) ?? .flowingGradient
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            sectionTitle("媒体任务")
            PeachTaskCenterPanel()

            sectionTitle("配置")
            GlassCardGroup(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    NavigationLink {
                        PeachFileSourceView()
                            .momZoomDestination(id: "settings-file-source", in: zoomNamespace)
                    } label: {
                        settingRow(
                            title: "文件源",
                            subtitle: nil,
                            symbol: "doc.fill",
                            tone: .blue
                        ) {
                            SettingsFileSourceValueText()
                        }
                        .momZoomSource(id: "settings-file-source", in: zoomNamespace)
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    NavigationLink {
                        PeachOfflineDirectoryScreen()
                            .momZoomDestination(id: "settings-115-offline-directory", in: zoomNamespace)
                    } label: {
                        settingRow(
                            title: "115 云下载保存目录",
                            subtitle: nil,
                            symbol: "folder.fill",
                            tone: .cyan,
                            value: Peach115OfflineDirectoryStore.summaryText
                        )
                        .momZoomSource(id: "settings-115-offline-directory", in: zoomNamespace)
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    HStack(spacing: Space.sm) {
                        MOMRowIcon(symbol: "captions.bubble.fill", tone: .purple)
                        Text("在线字幕")
                            .font(.system(.callout))
                            .foregroundStyle(.primary)
                        Spacer(minLength: Space.xs)
                        Toggle("", isOn: $onlineSubtitle)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("在线字幕")

                    divider

                    HStack(spacing: Space.sm) {
                        MOMRowIcon(symbol: "cloud.fill", tone: .cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("MOM-Cloud")
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                            Text(momCloudEnabled
                                 ? "已开启 · \(remoteConfig.snapshot?.ui?.cloud_toggle_subtitle ?? remoteConfig.cloudToggleSubtitle)"
                                 : "已关闭 · 使用本机代码与过门能力")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Space.xs)
                        Toggle("", isOn: $momCloudEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("MOM-Cloud")
                    .accessibilityValue(momCloudEnabled
                                        ? "已开启，\(remoteConfig.snapshot?.ui?.cloud_toggle_subtitle ?? remoteConfig.cloudToggleSubtitle)"
                                        : "已关闭，使用本机代码与过门能力")

                    divider

                    Button {
                        showPlaybackSheet = true
                    } label: {
                        settingRow(
                            title: "播放",
                            subtitle: nil,
                            symbol: "play.rectangle.fill",
                            tone: .pink,
                            value: PeachPlaybackKeys.summary
                        )
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    Button {
                        IMPresentControlSheet()
                    } label: {
                        settingRow(
                            title: "真后台",
                            subtitle: "后台常驻与保活",
                            symbol: "hourglass.bottomhalf.fill",
                            tone: .orange,
                            value: "悬浮球 / 控制面板"
                        )
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    NavigationLink {
                        PeachScrapeSettingsView()
                            .momZoomDestination(id: "settings-scrape-metadata", in: zoomNamespace)
                    } label: {
                        settingRow(
                            title: "刮削与元数据",
                            subtitle: nil,
                            symbol: "wand.and.stars",
                            tone: .purple,
                            value: ""
                        )
                        .momZoomSource(id: "settings-scrape-metadata", in: zoomNamespace)
                    }
                    .buttonStyle(.momRowPress)

                }
            }

            sectionTitle("外观")
            GlassCardGroup(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: Space.sm) {
                        MOMRowIcon(symbol: "paintbrush.fill", tone: .indigo)
                        Text("主题")
                            .font(.system(.callout))
                            .foregroundStyle(.primary)
                        Spacer(minLength: Space.xs)
                        ThemeSelector(selection: Binding(
                            get: { theme },
                            set: { newTheme in
                                themeRaw = newTheme.rawValue
                            }
                        ))
                    }
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)

                    divider

                    Button {
                        showIconSheet = true
                    } label: {
                        settingRow(
                            title: "图标",
                            subtitle: nil,
                            symbol: "app.fill",
                            tone: .teal,
                            value: appIconStore.selected.title
                        )
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    HStack(spacing: Space.sm) {
                        MOMRowIcon(symbol: "dice.fill", tone: .orange)
                        Text("翻牌来源")
                            .font(.system(.callout))
                            .foregroundStyle(.primary)
                        Spacer(minLength: Space.xs)
                        Picker("翻牌来源", selection: Binding(
                            get: { flipFromDiscovery ? 1 : 0 },
                            set: { flipFromDiscovery = $0 == 1 }
                        )) {
                            Text("媒体库").tag(0)
                            Text("JAV").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 162)
                        .accessibilityLabel("翻牌来源")
                    }
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)

                    divider

                    Toggle(isOn: $privacyMode) {
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "eye.slash.fill", tone: .indigo)
                            Text("隐私模式")
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                        }
                    }
                    .toggleStyle(.switch)
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)

                    divider

                    Toggle(isOn: $dynamicBackground) {
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "circle.hexagongrid.fill", tone: .teal)
                            Text("动态背景")
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                        }
                    }
                    .toggleStyle(.switch)
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)

                    divider

                    Button {
                        showBackgroundStyleSheet = true
                    } label: {
                        settingRow(
                            title: "动态背景风格",
                            subtitle: nil,
                            symbol: "paintpalette.fill",
                            tone: .purple,
                            value: backgroundStyle.title
                        )
                    }
                    .buttonStyle(.momRowPress)
                }
            }

            sectionTitle("数据")
            GlassCardGroup(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    Button {
                        showLedgerSheet = true
                    } label: {
                        settingRow(
                            title: "账本备份",
                            subtitle: "导出 / 恢复到 115 目录 · 保留 10 份 · \(lastBackupText)",
                            symbol: "externaldrive.fill.badge.icloud",
                            tone: .green,
                            value: ""
                        )
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    NavigationLink {
                        PeachCacheManagementView()
                            .momZoomDestination(id: "settings-cache-management", in: zoomNamespace)
                    } label: {
                        settingRow(
                            title: "缓存管理",
                            subtitle: "图片、临时文件、网络响应与日志",
                            symbol: "rectangle.stack.fill",
                            tone: .orange,
                            value: ""
                        )
                        .momZoomSource(id: "settings-cache-management", in: zoomNamespace)
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    NavigationLink {
                        PeachJunkFileView()
                            .momZoomDestination(id: "settings-junk-file-review", in: zoomNamespace)
                    } label: {
                        settingRow(
                            title: "垃圾文件识别",
                            subtitle: "扫描 115 文件 · 人工选择并二次确认后删除",
                            symbol: "trash.circle.fill",
                            tone: .red,
                            value: ""
                        )
                        .momZoomSource(id: "settings-junk-file-review", in: zoomNamespace)
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    Button {
                        showLibraryStatsSheet = true
                    } label: {
                        settingRow(
                            title: "媒体库统计",
                            subtitle: nil,
                            symbol: "film.stack.fill",
                            tone: .pink
                        ) {
                            SettingsLibraryCountValueText()
                        }
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    Button {
                        showScanTrafficSheet = true
                    } label: {
                        settingRow(
                            title: "扫描流量",
                            subtitle: nil,
                            symbol: "chart.bar.fill",
                            tone: .teal,
                            value: "本月 \(PeachTrafficMeter.formatBytes(trafficTotal))"
                        )
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    Button {
                        showCredentialSheet = true
                    } label: {
                        settingRow(
                            title: "网盘登录凭证",
                            subtitle: nil,
                            symbol: "key.fill",
                            tone: .cyan,
                            value: peachAccounts.accounts.isEmpty ? "未登录 · 可导入本机凭证" : "已登录 · 导出备份 / 导入恢复"
                        )
                    }
                    .buttonStyle(.momRowPress)
                }
            }

            sectionTitle("自动化")
            NavigationLink {
                GateCenterView()
                    .momZoomDestination(id: "settings-gate-center", in: zoomNamespace)
            } label: {
                GlassCardGroup(radius: Radius.card, padding: 0) {
                    HStack(spacing: Space.sm) {
                        MOMRowIcon(symbol: "shield.lefthalf.filled", tone: .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("过门能力")
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                            Text("浏览器通道 · 自动点击 · 干净指纹 · 12h 凭据")
                                .font(.system(.caption))
                                .foregroundStyle(TextColor.secondary)
                        }
                        Spacer(minLength: Space.xs)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, Space.md)
                    .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)
                }
                .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .momZoomSource(id: "settings-gate-center", in: zoomNamespace)
            }
            .buttonStyle(.momRowPress)

            sectionTitle("关于")
            GlassCardGroup(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    Button {
                        showUpdateSheet = true
                    } label: {
                        settingRow(
                            title: "检查更新",
                            subtitle: nil,
                            symbol: "arrow.triangle.2.circlepath",
                            tone: .blue,
                            value: AppVersionInfo.current.display
                        )
                    }
                    .buttonStyle(.momRowPress)

                    divider

                    Button {
                        exportDiagnostics()
                    } label: {
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "ladybug.fill", tone: .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("诊断")
                                    .font(.system(.callout))
                                    .foregroundStyle(.primary)
                                Text(exporting ? "正在打包…" : "导出崩溃 / 闪退记录与运行日志 ZIP")
                                    .font(.system(.caption))
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Spacer(minLength: Space.xs)
                            if exporting {
                                ProgressView()
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, Space.md)
                        .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.momRowPress)
                    .disabled(exporting)
                }
            }
        }
        .task {
            await remoteConfig.refreshIfNeeded()
        }
        .onReceive(Just(momCloudEnabled)) { enabled in
            NotificationCenter.default.post(name: .momCloudFeatureFlagDidChange, object: nil)
            if enabled {
                Task { await remoteConfig.refreshIfNeeded(force: true) }
            }
        }
        .sheet(item: $exportFile) { item in
            LocalShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showLedgerSheet) {
            SettingsHalfSheet(title: "账本备份") {
                PeachLedgerBackupView()
            }
            .modifier(SettingsHalfSheetPresentation())
        }
        .sheet(isPresented: $showIconSheet) {
            SettingsHalfSheet(title: "图标") {
                AppIconPickerSheet()
            }
            .modifier(AppIconSheetPresentation())
        }
        .sheet(isPresented: $showBackgroundStyleSheet) {
            SettingsHalfSheet(title: "动态背景") {
                DynamicBackgroundPickerSheet()
            }
            .modifier(DynamicBackgroundSheetPresentation())
        }
        .sheet(isPresented: $showUpdateSheet) {
            SettingsHalfSheet(title: "检查更新") {
                UpdateCheckSheet()
            }
            .modifier(SettingsHalfSheetPresentation())
        }
        .sheet(isPresented: $showCredentialSheet) {
            SettingsHalfSheet(title: "网盘登录凭证") {
                PeachCredentialTransferView()
            }
            .modifier(SettingsHalfSheetPresentation())
        }
        .sheet(isPresented: $showPlaybackSheet) {
            SettingsHalfSheet(title: "播放") {
                PeachPlaybackSettingsView()
            }
            .modifier(SettingsHalfSheetPresentation())
        }
        .sheet(isPresented: $showLibraryStatsSheet) {
            SettingsHalfSheet(title: "媒体库统计") {
                PeachLibraryStatsView()
            }
            .modifier(SettingsHalfSheetPresentation())
        }
        .sheet(isPresented: $showScanTrafficSheet) {
            SettingsHalfSheet(title: "扫描流量") {
                PeachTrafficView()
            }
            .modifier(SettingsHalfSheetPresentation())
        }
        .alert("导出失败", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("好", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        .onAppear {
            let currentTraffic = PeachTrafficMeter.shared.totalBytesThisMonth
            if trafficTotal != currentTraffic { trafficTotal = currentTraffic }
            refreshLastBackup()
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.horizontal, Space.xs)
            .padding(.top, Space.xxs)
    }

    private func settingRow<Value: View>(title: String, subtitle: String?, symbol: String, tone: MOMRowIconTone? = nil, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: Space.sm) {
            MOMRowIcon(symbol: symbol, tone: tone)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.callout))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(.caption))
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: Space.xs)
            value()
                .font(.system(.caption))
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.trailing)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Space.md)
        .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func settingRow(title: String, subtitle: String?, symbol: String, tone: MOMRowIconTone? = nil, value: String) -> some View {
        HStack(spacing: Space.sm) {
            MOMRowIcon(symbol: symbol, tone: tone)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.callout))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(.caption))
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: Space.xs)
            if !value.isEmpty {
                Text(value)
                    .font(.system(.caption))
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.trailing)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Space.md)
        .frame(minHeight: MOMRowMetrics.cardRowHeight, alignment: .center)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func exportDiagnostics() {
        guard !exporting else { return }
        exporting = true
        Task {
            do {
                let url = try Diagnostics.exportArchive()
                await MainActor.run {
                    exporting = false
                    exportFile = ShareItem(url: url)
                }
            } catch {
                await MainActor.run {
                    exporting = false
                    exportError = error.localizedDescription
                }
            }
        }
    }

    private func refreshLastBackup() {
        let directory = PeachPaths.documentsRoot.appendingPathComponent("LedgerBackups", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let latest = files
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url -> (URL, Date)? in
                guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
                return (url, date)
            }
            .max { $0.1 < $1.1 }
        guard let latest else {
            if lastBackupText != "还没导出过" { lastBackupText = "还没导出过" }
            return
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        let text = "最近 \(formatter.string(from: latest.1))"
        if lastBackupText != text { lastBackupText = text }
    }

    private var divider: some View {
        Rectangle()
            .fill(LineColor.hairline)
            .frame(height: 1)
            .padding(.leading, Space.md + MOMRowMetrics.iconSize + Space.sm)
    }
}

// MARK: - 主题选择器（深色 / 浅色 / 系统）

private struct ThemeSelector: View {
    @Binding var selection: ThemeMode

    var body: some View {
        Picker("主题", selection: $selection) {
            ForEach(ThemeMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 190)
        .accessibilityLabel("主题")
    }
}


/// 只让设置页里两处动态数值单独观察媒体库/账号库：
/// 扫描入库高频 publish 时不再带着整个设置页（所有 GlassCard、NavigationLink）一起重排。
private struct SettingsFileSourceValueText: View {
    @StateObject private var accounts = Peach115AccountStore.shared
    @StateObject private var library = PeachLibraryStore.shared

    var body: some View {
        Text(value)
    }

    private var value: String {
        if !accounts.accounts.isEmpty { return "115 网盘" }
        if library.items.contains(where: { $0.record.source == .local }) { return "本地媒体" }
        return "未选择"
    }
}

private struct SettingsLibraryCountValueText: View {
    @StateObject private var peachLibrary = PeachLibraryStore.shared

    var body: some View {
        Text("已入库 \(peachLibrary.importedItems.count) 部")
    }
}


/// 设置页的半屏工具页容器：保留设置页本身不跳转，弹层自带标题与关闭按钮。
/// 用于账本备份 / 网盘登录凭证这类「看一眼、导一次就关」的短流程。
private struct SettingsHalfSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if #available(iOS 16.0, *) {
                NavigationStack { sheetBody }
            } else {
                NavigationView { sheetBody }
                    .navigationViewStyle(.stack)
            }
        }
    }

    private var sheetBody: some View {
        content
            .environment(\.momInNativeSheet, true)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
    }
}

/// iOS 16+ 才支持 detents：老系统回退为普通 sheet，不写死高度。
private struct SettingsHalfSheetPresentation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}