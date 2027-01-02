import SwiftUI
import UIKit
import MOMDesign

/// 订阅广场：半屏 Sheet，系统 List 提供原生右滑动作（导入 / 分享 JSON）。
public struct HubCatalogView: View {
    @StateObject private var store = HubStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var sources: [HubSource] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var alertItem: HubAlertItem?
    @State private var key = HubCredentials.accessKey
    @State private var showKeyEditor = false
    @State private var authFailed = false
    @FocusState private var keyFieldFocused: Bool
    @State private var sharePayload: SharePayload?
    @State private var busySourceID: String?
    @State private var query = ""

    public init() {}

    public var body: some View {
        MOMNavigationStack {
            List {
                headerSection
                if loading && sources.isEmpty {
                    loadingSection
                } else if sources.isEmpty {
                    emptySection
                } else {
                    sourceSection
                }
                keySection
            }
            .listStyle(.plain)
            .modifier(HubListBackground())
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索订阅源")
            .onSubmit(of: .search) {
                Task { await searchCatalog() }
            }
            .navigationTitle("订阅广场")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(Brand.accentText)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Brand.accentText)
                    }
                    .disabled(loading)
                }
            }
        }
        .task {
            if sources.isEmpty { await load() }
        }
        .sheet(item: $sharePayload) { payload in
            ActivityView(items: [payload.url])
        }
        .alert(item: $alertItem) { item in
            alert(for: item)
        }
    }

    // MARK: 顶部

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.sm) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Brand.accent.opacity(0.14))
                        Image(systemName: "square.grid.2x2")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("hub 源广场 · JSON")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("右滑卡片可导入或分享 JSON")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if !sources.isEmpty {
                        Text("\(sources.count) 个源")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Brand.accent.opacity(0.12), in: Capsule())
                    }
                }

                if let errorText {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(errorText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if authFailed {
                                    Text("可重新登录（更换密钥）或一键恢复内置密钥后重试，无需卸载重装。")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 12) {
                            Button("重试") {
                                Task { await load() }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            if authFailed {
                                Button("重新登录 / 更换密钥") {
                                    focusKeyEditor()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                Button("恢复内置密钥") {
                                    restoreBundledAndReload()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                            }
                        }
                    }
                    .padding(10)
                    .background(Brand.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.vertical, Space.xs)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: Space.margin, bottom: 0, trailing: Space.margin))
    }

    private var loadingSection: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView().tint(Brand.accentText)
                Text("正在连接源广场…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 48)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var emptySection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.largeTitle.weight(.light))
                    .foregroundStyle(.tertiary)
                Text("暂时没有可展示的源")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("广场接口可能调整或当前网络不可达。仍可在「导入订阅」里粘贴 JSON 地址。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: 源列表

    private var sourceSection: some View {
        Section {
            ForEach(sources) { source in
                let packageID = store.importedPackageID(matching: source)
                let imported = packageID != nil
                let sessionUpdated = packageID.map { store.isSessionUpdated(id: $0) } ?? false
                let syncing = busySourceID == source.id || (packageID.map { store.isSyncingCatalog(id: $0) } ?? false)
                HubSourceRow(
                    source: source,
                    imported: imported,
                    sessionUpdated: sessionUpdated,
                    busy: syncing
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: Space.margin, bottom: 6, trailing: Space.margin))
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button {
                        share(source)
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    .tint(Brand.accentControl.opacity(0.86))

                    Button {
                        importSource(source)
                    } label: {
                        Label(imported ? "更新" : "导入", systemImage: "arrow.down.circle")
                    }
                    .tint(Color(light: 0x0A66D6, dark: 0x0A84FF))
                }
            }
        } header: {
            Text("全部源")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }

    // MARK: 密钥

    private var keySection: some View {
        Section {
            DisclosureGroup(isExpanded: $showKeyEditor) {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("hgak_…", text: $key)
                        .focused($keyFieldFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text("在 hub 源广场个人中心复制登录密钥（hgak_ 开头）后粘贴到这里；保存会清空旧会话并重新登录。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button("重新登录并加载") {
                            saveKeyAndReload()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accentText)

                        Button("恢复内置密钥并重试") {
                            restoreBundledAndReload()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: authFailed ? "key.slash" : "key")
                    Text("登录密钥")
                    Spacer()
                    Text(authFailed ? "已失效，点此重新登录" : (HubCredentials.hasCustomKey ? "自定义密钥" : "内置密钥"))
                        .foregroundStyle(authFailed ? Brand.accentText : Color.secondary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: Space.margin, bottom: 20, trailing: Space.margin))
    }

    // MARK: 动作

    private func load() async {
        guard !loading else { return }
        loading = true
        errorText = nil
        authFailed = false
        do {
            let result = try await HubCatalogClient.shared.fetchSources(key: HubCredentials.accessKey)
            key = HubCredentials.accessKey
            sources = result
            loading = false
            if result.isEmpty {
                errorText = "广场返回了空列表"
            } else {
                let updated = await store.synchronizeCatalog(result)
                if updated > 0 {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        } catch {
            sources = []
            errorText = error.localizedDescription
            authFailed = isUnauthorized(error)
            if authFailed {
                key = HubCredentials.accessKey
                showKeyEditor = true
            }
            loading = false
        }
    }

    private func isUnauthorized(_ error: Error) -> Bool {
        if case SubscriptionError.hubUnauthorized = error { return true }
        return error.localizedDescription.contains("登录密钥无效") || error.localizedDescription.contains("密钥已过期")
    }

    private func focusKeyEditor() {
        key = HubCredentials.accessKey
        showKeyEditor = true
        DispatchQueue.main.async { keyFieldFocused = true }
    }

    private func saveKeyAndReload() {
        HubCredentials.accessKey = key
        showKeyEditor = false
        keyFieldFocused = false
        Task {
            await HubCatalogClient.shared.clearSession()
            await load()
        }
    }

    private func restoreBundledAndReload() {
        HubCredentials.accessKey = ""
        key = HubCredentials.bundledKey
        showKeyEditor = false
        keyFieldFocused = false
        Task {
            await HubCatalogClient.shared.clearSession()
            await load()
        }
    }

    private func searchCatalog() async {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            await load()
            return
        }
        loading = true
        errorText = nil
        do {
            let found = try await HubCatalogClient.shared.searchSources(query: keyword, key: HubCredentials.accessKey)
            await MainActor.run {
                sources = found
                loading = false
            }
        } catch {
            await MainActor.run {
                errorText = error.localizedDescription
                authFailed = isUnauthorized(error)
                if authFailed { showKeyEditor = true }
                loading = false
            }
        }
    }

    private func importSource(_ source: HubSource) {
        guard busySourceID == nil else { return }
        if store.importedPackageID(matching: source) != nil {
            Task {
                let ok = await store.updateFromCatalog(source)
                await MainActor.run {
                    if ok {
                        showMessage("已更新「\(source.name)」")
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } else {
                        showMessage(store.lastError ?? "更新「\(source.name)」失败")
                    }
                }
            }
            return
        }
        Task { await performImport(source) }
    }

    private func performImport(_ source: HubSource) async {
        await MainActor.run { busySourceID = source.id }
        do {
            let data = try await HubCatalogClient.shared.downloadPackage(for: source)
            let item = try await MainActor.run {
                try store.importData(data, sourceHint: source.name, catalogSource: source)
            }
            await MainActor.run {
                busySourceID = nil
                showMessage("已导入「\(item.name)」v\(item.version)")
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        } catch {
            await MainActor.run {
                presentActionError(error, source: source, action: .importSource)
            }
        }
    }

    private func share(_ source: HubSource) {
        guard busySourceID == nil else { return }
        Task { await performShare(source) }
    }

    private func performShare(_ source: HubSource) async {
        await MainActor.run { busySourceID = source.id }
        do {
            let data = try await HubCatalogClient.shared.downloadPackage(for: source)
            let name = Self.safeName(source.name)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).json")
            try data.write(to: url, options: [.atomic])
            await MainActor.run {
                busySourceID = nil
                sharePayload = SharePayload(url: url)
            }
        } catch {
            await MainActor.run {
                presentActionError(error, source: source, action: .share)
            }
        }
    }

    private func unlockAndContinue(_ prompt: UnlockPrompt) async {
        await MainActor.run { busySourceID = prompt.source.id }
        do {
            _ = try await HubCatalogClient.shared.unlockSource(
                slug: prompt.source.id,
                expectedCost: prompt.cost
            )
            switch prompt.action {
            case .importSource:
                await performImport(prompt.source)
            case .share:
                await performShare(prompt.source)
            }
        } catch {
            await MainActor.run {
                presentActionError(error, source: prompt.source, action: prompt.action, allowUnlock: false)
            }
        }
    }

    private func presentActionError(
        _ error: Error,
        source: HubSource,
        action: UnlockPrompt.Action,
        allowUnlock: Bool = true
    ) {
        busySourceID = nil
        if allowUnlock,
           let subscriptionError = error as? SubscriptionError,
           case let .hubPointsRequired(cost, balance) = subscriptionError {
            alertItem = .unlock(UnlockPrompt(source: source, cost: cost, balance: balance, action: action))
            return
        }
        showMessage(error.localizedDescription)
        if isUnauthorized(error) {
            authFailed = true
            showKeyEditor = true
        }
    }

    private func showMessage(_ text: String) {
        alertItem = .message(HubMessageAlert(text: text))
    }

    private func alert(for item: HubAlertItem) -> Alert {
        switch item {
        case .message(let message):
            return Alert(
                title: Text("提示"),
                message: Text(message.text),
                dismissButton: .default(Text("好"))
            )
        case .unlock(let prompt):
            return unlockAlert(for: prompt)
        }
    }

    private func unlockAlert(for prompt: UnlockPrompt) -> Alert {
        let name = prompt.source.name
        let cost = prompt.cost
        let balance = prompt.balance
        let enough = balance.map { $0 >= cost } ?? true
        if enough {
            let detail: String
            if let balance {
                detail = "首次获取「\(name)」需消耗 \(cost) 积分解锁，解锁后永久免费更新。当前余额 \(balance) 积分，解锁后剩余 \(balance - cost) 积分。"
            } else {
                detail = "首次获取「\(name)」需消耗 \(cost) 积分解锁，解锁后永久免费更新。当前余额暂未获取，确认后将尝试扣除。"
            }
            return Alert(
                title: Text("消耗积分解锁"),
                message: Text(detail),
                primaryButton: .default(Text("确认消耗 \(cost) 积分")) {
                    Task { await unlockAndContinue(prompt) }
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        let shortfall = cost - (balance ?? 0)
        let detail = "首次获取「\(name)」需消耗 \(cost) 积分。当前余额 \(balance ?? 0) 积分，还差 \(shortfall) 积分。可前往 Telegram @usagehubbot 每日签到或参与趣味点数互动获取积分，完成后再次导入即可继续。"
        let primary: Alert.Button = .default(Text("去签到")) {
            if let url = URL(string: "https://t.me/usagehubbot?start=checkin") {
                UIApplication.shared.open(url)
            }
        }
        return Alert(
            title: Text("积分不足"),
            message: Text(detail),
            primaryButton: primary,
            secondaryButton: .cancel(Text("取消"))
        )
    }

    private static func safeName(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let value = text.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        return value.isEmpty ? "source" : value
    }
}

// MARK: - 广场提示 / 积分确认

private struct HubMessageAlert: Identifiable {
    let id = UUID()
    let text: String
}

private struct UnlockPrompt: Identifiable {
    enum Action {
        case importSource
        case share
    }

    let id = UUID()
    let source: HubSource
    let cost: Int
    let balance: Int?
    let action: Action
}

private enum HubAlertItem: Identifiable {
    case message(HubMessageAlert)
    case unlock(UnlockPrompt)

    var id: UUID {
        switch self {
        case .message(let message): return message.id
        case .unlock(let prompt): return prompt.id
        }
    }
}

// MARK: - 卡片

private struct HubSourceRow: View {
    let source: HubSource
    let imported: Bool
    let sessionUpdated: Bool
    let busy: Bool

    var body: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            HStack(alignment: .top, spacing: Space.sm) {
                badge
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(source.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let version = source.version, !version.isEmpty {
                            Text("v\(version)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        if sessionUpdated {
                            Text("已更新")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Brand.accent.opacity(0.16), in: Capsule())
                        } else if imported {
                            Text("已导入")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Brand.accent.opacity(0.12), in: Capsule())
                        }
                        Spacer(minLength: 0)
                        if busy {
                            ProgressView().tint(Brand.accentText)
                        }
                    }

                    Text(source.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)

                    if !source.tags.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(source.tags.prefix(4), id: \.self) { tag in
                                Text(tag)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Label(source.updatedAt.map { Self.dateText($0) } ?? "更新时间未提供", systemImage: "clock")
                        Label(source.importCount.map { "导入 \($0)" } ?? "导入量未提供", systemImage: "arrow.down.circle")
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private var badge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Brand.accent.opacity(0.14))
            Text(String(source.name.prefix(1)))
                .font(.title3.weight(.black))
                .foregroundStyle(Brand.accentText)
        }
        .frame(width: 48, height: 48)
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Brand.accent.opacity(0.20), lineWidth: 0.5)
        )
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return "更新 " + formatter.string(from: date)
    }
}

// MARK: - List 透明背景

private struct HubListBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .scrollContentBackground(.hidden)
                .background(SheetSurfaceBackground().ignoresSafeArea())
        } else {
            content
                .background(SheetSurfaceBackground().ignoresSafeArea())
        }
    }
}