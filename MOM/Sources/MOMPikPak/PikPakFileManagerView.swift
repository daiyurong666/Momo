import SwiftUI
import UIKit
import MOMDesign
import MOMPlayer

/// PikPak 文件管理：目录浏览、新建文件夹、重命名、删除、当前目录搜索与视频播放。
public struct PikPakFileManagerView: View {
    let accountID: String
    let showsCloseButton: Bool

    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = PikPakAccountStore.shared

    @State private var crumbs: [PikPakFolderCrumb] = [PikPakFolderCrumb.root]
    @State private var files: [PikPakFileStat] = []
    @State private var isLoading = false
    @State private var errorMessage = ""
    @State private var searchText = ""
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: PikPakFileStat?
    @State private var renameText = ""
    @State private var deleteTarget: PikPakFileStat?
    @State private var actionBusy = false
    @State private var playRequest: PikPakFilePlayRequest?

    public init(accountID: String = "", showsCloseButton: Bool = false) {
        self.accountID = accountID
        self.showsCloseButton = showsCloseButton
    }

    private var resolvedAccountID: String {
        if !accountID.isEmpty, store.accounts.contains(where: { $0.id == accountID }) { return accountID }
        return store.activeAccount?.id ?? ""
    }

    private var currentParentID: String {
        crumbs.last?.id ?? ""
    }

    private var filteredFiles: [PikPakFileStat] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = keyword.isEmpty ? files : files.filter { $0.name.lowercased().contains(keyword) }
        return base.sorted { lhs, rhs in
            if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            if store.session(for: resolvedAccountID) == nil {
                emptyLoginView
            } else {
                contentBody
            }
        }
        .navigationTitle(crumbs.last?.name ?? "PikPak 文件管理")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if showsCloseButton {
                    Button("关闭") { dismiss() }
                        .font(.body.weight(.medium))
                } else if crumbs.count > 1 {
                    Button {
                        goBack()
                    } label: {
                        Label("上一级", systemImage: "chevron.left")
                    }
                }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    showNewFolder = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .accessibilityLabel("新建文件夹")
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新")
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索当前文件夹")
        .task(id: "\(resolvedAccountID)|\(currentParentID)") {
            await reload()
        }
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") { createFolder() }
        } message: {
            Text("将在当前目录创建")
        }
        .alert("重命名", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("新名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") { commitRename() }
        } message: {
            Text(renameTarget?.name ?? "")
        }
        .alert("删除文件", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) { commitDelete() }
        } message: {
            Text("确认删除「\(deleteTarget?.name ?? "")」？删除后无法在应用内恢复。")
        }
        .fullScreenCover(item: $playRequest) { request in
            PikPakFilePlayerView(accountID: resolvedAccountID, file: request.file)
        }
    }

    private var contentBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                breadcrumbBar
                if !errorMessage.isEmpty {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        HStack(alignment: .top, spacing: Space.sm) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(StateColor.warning)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button("重试") { Task { await reload() } }
                                .font(.footnote.weight(.semibold))
                                .buttonStyle(.momRowPress)
                        }
                    }
                }
                if isLoading && files.isEmpty {
                    HStack(spacing: Space.sm) {
                        ProgressView()
                        Text("正在读取 PikPak 文件…")
                            .font(.subheadline)
                            .foregroundStyle(TextColor.secondary)
                    }
                    .padding(.vertical, Space.xl)
                } else if filteredFiles.isEmpty && !isLoading {
                    GlassCard(radius: Radius.card, padding: Space.lg) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(searchText.isEmpty ? "当前文件夹为空" : "没有匹配「\(searchText)」的文件")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(searchText.isEmpty ? "点右上角新建文件夹，或在 JavRanking / LTX 专区使用 PikPak 秒播保存文件。" : "搜索仅覆盖当前文件夹，可逐级浏览查找。")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                        }
                    }
                } else {
                    GlassCard(radius: Radius.card, padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredFiles.enumerated()), id: \.element.id) { index, file in
                                if index > 0 { Divider().padding(.leading, 60) }
                                fileRow(file)
                            }
                        }
                    }
                }
                Text("共 \(filteredFiles.count) 项 · 长按文件可重命名或删除；视频文件点击即可播放。")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .padding(.horizontal, Space.xs)
            }
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.sm)
        }
        .refreshable { await reload() }
    }

    private var emptyLoginView: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            GlassCard(radius: Radius.card, padding: Space.lg) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("尚未登录 PikPak 网盘")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text("请先到「文件源 → 登录 PikPak 网盘」完成登录，再管理网盘文件。")
                        .font(.subheadline)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Space.margin)
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TextColor.secondary)
                    }
                    Button {
                        guard index < crumbs.count - 1 else { return }
                        crumbs = Array(crumbs.prefix(index + 1))
                    } label: {
                        Text(crumb.name)
                            .font(.footnote.weight(index == crumbs.count - 1 ? .semibold : .regular))
                            .foregroundStyle(index == crumbs.count - 1 ? Brand.accentText : TextColor.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, Space.sm)
                            .padding(.vertical, 7)
                            .background(SurfaceColor.surface, in: Capsule())
                    }
                    .buttonStyle(.momRowPress)
                }
            }
            .padding(.horizontal, Space.xxs)
        }
    }

    private func fileRow(_ file: PikPakFileStat) -> some View {
        Button {
            open(file)
        } label: {
            HStack(spacing: Space.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                        .fill(iconTint(file).opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: iconName(file))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(iconTint(file))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(file.isFolder ? "文件夹" : "\(file.displaySize) · \(file.fileExtension.isEmpty ? "文件" : file.fileExtension.uppercased())")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                Spacer(minLength: 0)
                if file.isFolder {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TextColor.secondary)
                } else if file.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Brand.accentText)
                }
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .momCardRow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.momRowPress)
        .contextMenu {
            Button {
                renameTarget = file
                renameText = file.name
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button(role: .destructive) {
                deleteTarget = file
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func iconName(_ file: PikPakFileStat) -> String {
        if file.isFolder { return "folder.fill" }
        if file.isVideo { return "film.fill" }
        return "doc.fill"
    }

    private func iconTint(_ file: PikPakFileStat) -> Color {
        if file.isFolder { return StateColor.warning }
        if file.isVideo { return Brand.accentText }
        return TextColor.secondary
    }

    private func open(_ file: PikPakFileStat) {
        if file.isFolder {
            crumbs.append(PikPakFolderCrumb(id: file.id, name: file.name))
            searchText = ""
            return
        }
        if file.isVideo {
            playRequest = PikPakFilePlayRequest(file: file)
        }
    }

    private func goBack() {
        guard crumbs.count > 1 else { return }
        crumbs.removeLast()
        searchText = ""
    }

    private func reload() async {
        let target = resolvedAccountID
        guard !target.isEmpty, store.session(for: target) != nil else {
            files = []
            return
        }
        isLoading = true
        errorMessage = ""
        do {
            let client = store.client(for: target)
            let listed = try await client.listAllFiles(parentId: currentParentID)
            files = listed
        } catch is CancellationError {
            return
        } catch {
            files = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFolderName = ""
        guard !name.isEmpty, !actionBusy else { return }
        actionBusy = true
        Task {
            do {
                let client = store.client(for: resolvedAccountID)
                _ = try await client.createFolder(name: name, parentId: currentParentID)
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
            actionBusy = false
        }
    }

    private func commitRename() {
        guard let target = renameTarget else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !name.isEmpty, name != target.name, !actionBusy else { return }
        actionBusy = true
        Task {
            do {
                let client = store.client(for: resolvedAccountID)
                try await client.renameFile(fileId: target.id, newName: name)
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
            actionBusy = false
        }
    }

    private func commitDelete() {
        guard let target = deleteTarget else { return }
        deleteTarget = nil
        guard !actionBusy else { return }
        actionBusy = true
        Task {
            do {
                let client = store.client(for: resolvedAccountID)
                try await client.deleteFile(fileId: target.id)
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
            actionBusy = false
        }
    }
}

public struct PikPakFolderCrumb: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public static let root = PikPakFolderCrumb(id: "", name: "PikPak 根目录")

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

struct PikPakFilePlayRequest: Identifiable {
    let id = UUID()
    let file: PikPakFileStat
}

/// PikPak 文件管理内的视频播放：走项目统一的 MOMPlayerView，所有清晰度线路均来自 PikPak 签名链接。
struct PikPakFilePlayerView: View {
    let accountID: String
    let file: PikPakFileStat
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mom.privacyMode") private var privacyMode = false

    var body: some View {
        MOMPlayerView(
            title: file.name,
            episode: 1,
            totalEpisodes: 1,
            autoNext: false,
            autoplay: true,
            showsCloseButton: true,
            closeSymbol: "xmark",
            resumeAt: 0,
            privacyMode: privacyMode,
            load: { _ in
                try await makePlan()
            },
            failureMapper: { error, status in
                MOMPlayerFailure.generic(error, status: status)
            },
            onProgress: nil,
            onFinished: nil,
            onClose: { dismiss() },
            onPullDownClose: { dismiss() }
        )
    }

    private func makePlan() async throws -> MOMPlayerPlan {
        let client = PikPakAccountStore.shared.client(for: accountID)
        let result = try await client.playbackVariants(fileId: file.id)
        let headers = ["User-Agent": PikPakClient.userAgent, "Referer": "https://mypikpak.com/"]
        let sources: [MOMPlayerSource] = result.variants.compactMap { variant in
            guard let url = URL(string: variant.url) else { return nil }
            return MOMPlayerSource(
                id: variant.id,
                url: url,
                headers: headers,
                subtitleCode: "",
                subtitleTitle: result.file.name,
                label: "PikPak · \(variant.label)",
                fastStart: variant.isOrigin && (result.file.fileExtension.lowercased() == "mp4" || result.file.fileExtension.lowercased() == "mov")
            )
        }
        guard !sources.isEmpty else {
            throw PikPakError.noPlayableFile("未获取到可播放的 PikPak 链接")
        }
        return MOMPlayerPlan(
            episode: 1,
            totalEpisodes: 1,
            title: result.file.name,
            subtitle: "PikPak 网盘 · \(result.variants.first?.label ?? "原画")",
            sources: sources
        )
    }
}