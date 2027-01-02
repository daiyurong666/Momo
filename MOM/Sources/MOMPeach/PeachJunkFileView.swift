import SwiftUI
import MOMDesign

@MainActor
private final class PeachJunkFileModel: ObservableObject {
    @Published private(set) var isScanning = false
    @Published private(set) var isDeleting = false
    @Published private(set) var progress = ""
    @Published private(set) var status = ""
    @Published private(set) var error = ""

    private let results = PeachJunkFileStore.shared
    var candidates: [PeachJunkFileCandidate] { results.candidates }
    var scanCompleted: Bool { results.scanCompleted }

    private var scanTask: Task<Void, Never>?
    private var deleteTask: Task<Void, Never>?
    private var generation = 0
    private var accountID = ""

    var busy: Bool { isScanning || isDeleting }

    deinit {
        scanTask?.cancel()
        deleteTask?.cancel()
    }

    func clearError() { error = "" }

    func reset() {
        guard !isDeleting else { return }
        generation += 1
        scanTask?.cancel()
        scanTask = nil
        results.clear()
        isScanning = false
        progress = ""
        status = ""
        error = ""
    }

    func start(root: Peach115Mount) {
        guard !busy, !root.directoryID.isEmpty, !root.accountID.isEmpty else { return }
        generation += 1
        let generation = self.generation
        scanTask?.cancel()
        accountID = root.accountID
        results.clear()
        let startedAt = Date()
        isScanning = true
        progress = "正在读取所选目录…"
        status = ""
        error = ""
        scanTask = Task { [weak self] in
            await self?.performScan(root: root, generation: generation, startedAt: startedAt)
        }
    }

    func cancelScan() {
        guard isScanning else { return }
        scanTask?.cancel()
        progress = "正在取消扫描…"
    }

    private func performScan(root: Peach115Mount, generation: Int, startedAt: Date) async {
        var queue: [(id: String, path: String)] = [(root.directoryID, normalizedRootPath(root))]
        var nextDirectory = 0
        var visited = Set<String>()
        var snapshots: [PeachJunkDirectorySnapshot] = []
        var scannedFiles = 0
        var terminalError: Error?
        var cancelled = false

        while nextDirectory < queue.count {
            if Task.isCancelled { cancelled = true; break }
            let directory = queue[nextDirectory]
            nextDirectory += 1
            guard !visited.contains(directory.id) else { continue }
            visited.insert(directory.id)
            do {
                let listed = try await listDirectory(directory.id, fallbackPath: directory.path, accountID: root.accountID)
                try Task.checkCancellation()
                let files = listed.entries.filter { !$0.isDirectory && $0.parentID == directory.id }
                let descriptors = files.map { entry in
                    PeachJunkFileDescriptor(
                        id: entry.id,
                        fileID: entry.fileID.isEmpty ? entry.entryID : entry.fileID,
                        name: entry.name,
                        bytes: entry.bytes,
                        code: PeachFilenameCodeRules.code(fromFileName: entry.name)
                    )
                }
                let directoryName = (listed.path as NSString).lastPathComponent
                snapshots.append(PeachJunkDirectorySnapshot(
                    directoryID: directory.id,
                    path: listed.path,
                    releaseCode: PeachFilenameCodeRules.code(fromFileName: directoryName),
                    files: descriptors,
                    accountID: root.accountID
                ))
                scannedFiles += files.count
                for entry in listed.entries where entry.isDirectory && !visited.contains(entry.entryID) {
                    queue.append((entry.entryID, joinPath(listed.path, entry.name)))
                }
                progress = "已扫描 \(snapshots.count) 个目录 · \(scannedFiles) 个文件\n\(listed.path)"
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                if Task.isCancelled || (error as? PeachError)?.isCancellation == true {
                    cancelled = true
                } else {
                    terminalError = error
                }
                break
            }
        }

        guard self.generation == generation else { return }
        let found = PeachJunkFileRules.candidates(in: snapshots)
        let partial = terminalError != nil || cancelled
        let summary: String
        if cancelled {
            summary = snapshots.isEmpty ? "单独扫描已取消" : "单独扫描已取消，结果仅包含已扫描的 \(snapshots.count) 个目录、\(found.count) 个候选"
        } else if terminalError != nil {
            summary = snapshots.isEmpty ? "单独扫描失败" : "单独扫描已中止，结果仅包含已成功读取的 \(snapshots.count) 个目录、\(found.count) 个候选"
        } else {
            summary = "单独扫描完成：\(snapshots.count) 个目录、\(scannedFiles) 个文件，发现 \(found.count) 个候选"
        }
        results.replace(with: PeachJunkScanResult(
            candidates: found,
            directoryCount: snapshots.count,
            fileCount: scannedFiles,
            isPartial: partial,
            source: "单独扫描",
            startedAt: startedAt,
            status: summary
        ))
        isScanning = false
        scanTask = nil
        status = ""
        if let terminalError { error = terminalError.localizedDescription }
    }

    private func normalizedRootPath(_ root: Peach115Mount) -> String {
        let path = root.path.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty { return path }
        let name = root.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "/" : "/" + name
    }

    private func joinPath(_ parent: String, _ name: String) -> String {
        if parent.isEmpty || parent == "/" { return "/" + name }
        let base = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
        return base + "/" + name
    }

    private func listDirectory(_ id: String, fallbackPath: String, accountID: String) async throws -> (entries: [Peach115Entry], path: String) {
        var entries: [Peach115Entry] = []
        var offset = 0
        var path = fallbackPath
        while true {
            try Task.checkCancellation()
            let page = try await Peach115Client.shared.browseDirectory(cid: id, offset: offset, limit: 1000, accountID: accountID)
            entries.append(contentsOf: page.entries)
            if !page.path.isEmpty { path = page.path }
            let received = max(0, page.receivedCount)
            if received == 0 || page.reachedEnd { break }
            offset += received
            if offset >= page.totalCount { break }
        }
        return (entries, path)
    }

    func delete(_ targets: [PeachJunkFileCandidate]) {
        guard !busy, !targets.isEmpty else { return }
        let valid = targets.filter { $0.isDeletable && !$0.accountID.isEmpty }
        guard valid.count == targets.count else {
            error = "选择中包含无效 115 文件 ID 或账号归属，未执行删除"
            return
        }
        isDeleting = true
        error = ""
        status = "正在重新核对 \(valid.count) 个文件…"
        let generation = self.generation
        deleteTask = Task { [self] in
            await performDelete(valid, generation: generation)
        }
    }

    private func performDelete(_ targets: [PeachJunkFileCandidate], generation: Int) async {
        do {
            let grouped = Dictionary(grouping: targets, by: { "\($0.accountID)|\($0.parentID)" })
            for (_, items) in grouped {
                guard let first = items.first else { continue }
                let listed = try await listDirectory(first.parentID, fallbackPath: first.directoryPath, accountID: first.accountID)
                let current = Dictionary(uniqueKeysWithValues: listed.entries.filter { !$0.isDirectory }.map { ($0.fileID.isEmpty ? $0.entryID : $0.fileID, $0) })
                for item in items {
                    guard let entry = current[item.fileID] else {
                        throw PeachError.message("「\(item.name)」已不在原目录。未执行任何删除，请重新扫描。")
                    }
                    guard entry.name == item.name, entry.bytes == item.bytes else {
                        throw PeachError.message("「\(item.name)」的名称或大小已变化。未执行任何删除，请重新扫描。")
                    }
                }
            }
        } catch let validationError {
            guard self.generation == generation else { return }
            isDeleting = false
            deleteTask = nil
            status = "文件核对失败，未执行删除"
            error = validationError.localizedDescription
            return
        }

        var orderedBatches: [[PeachJunkFileCandidate]] = []
        for (_, items) in Dictionary(grouping: targets, by: { "\($0.accountID)|\($0.parentID)" }).sorted(by: { $0.key < $1.key }) {
            for start in stride(from: 0, to: items.count, by: 60) {
                orderedBatches.append(Array(items[start..<min(start + 60, items.count)]))
            }
        }

        var deletedIDs = Set<String>()
        var failure: Error?
        for batch in orderedBatches {
            do {
                status = "正在删除…已成功 \(deletedIDs.count) / \(targets.count)"
                guard let accountID = batch.first?.accountID, !accountID.isEmpty else {
                    throw PeachError.message("候选缺少 115 账号归属，本批未删除")
                }
                try await Peach115Client.shared.deleteItems(itemIDs: batch.map(\.fileID), accountID: accountID)
                deletedIDs.formUnion(batch.map(\.id))
                results.removeDeleted(candidateIDs: deletedIDs)
                removeDeletedLibraryRecords(batch)
            } catch {
                failure = error
                break
            }
        }

        guard self.generation == generation else { return }
        isDeleting = false
        deleteTask = nil
        if let failure {
            status = deletedIDs.isEmpty ? "删除失败，未确认任何文件删除成功" : "已确认删除 \(deletedIDs.count) 个，其余文件未完成"
            error = failure.localizedDescription + "\n请重新扫描核对；已成功的条目不会在本页重复提交。"
        } else {
            status = "已确认将 \(deletedIDs.count) 个文件移入 115 回收站"
        }
    }

    private func removeDeletedLibraryRecords(_ batch: [PeachJunkFileCandidate]) {
        let remoteIDs = Set(batch.map(\.fileID))
        let accountID = batch.first?.accountID ?? ""
        let library = PeachLibraryStore.shared
        let affected = library.items.filter {
            $0.record.source == .cloud115 && $0.record.accountID == accountID && remoteIDs.contains($0.record.remoteIdentifier)
        }
        for item in affected { library.remove(recordID: item.record.id) }
    }
}

public struct PeachJunkFileView: View {
    private enum Filter: String, CaseIterable {
        case all = "全部"
        case high = "高置信"
        case review = "需复核"
    }

    @StateObject private var model = PeachJunkFileModel()
    @StateObject private var results = PeachJunkFileStore.shared
    @StateObject private var accounts = Peach115AccountStore.shared
    @State private var accountID = ""
    @State private var selectedDirectoryID = ""
    @State private var customRoot: Peach115Mount?
    @State private var selected = Set<String>()
    @State private var filter: Filter = .all
    @State private var showDirectoryPicker = false
    @State private var showDeleteConfirm = false
    @State private var notice = ""

    public init() {}

    private var availableRoots: [Peach115Mount] {
        let mounted = accounts.mounts(for: accountID)
        guard let customRoot, customRoot.accountID == accountID,
              !mounted.contains(where: { $0.directoryID == customRoot.directoryID }) else { return mounted }
        return mounted + [customRoot]
    }

    private var selectedRoot: Peach115Mount? {
        availableRoots.first { $0.directoryID == selectedDirectoryID }
    }

    private var resultStatus: String {
        model.status.isEmpty ? results.status : model.status
    }

    private var filteredCandidates: [PeachJunkFileCandidate] {
        switch filter {
        case .all: return model.candidates
        case .high: return model.candidates.filter { !$0.requiresReview }
        case .review: return model.candidates.filter(\.requiresReview)
        }
    }

    private var selectedCandidates: [PeachJunkFileCandidate] {
        model.candidates.filter { selected.contains($0.id) && $0.isDeletable }
    }

    private var selectedBytes: UInt64 {
        selectedCandidates.reduce(0) { $0 &+ $1.bytes }
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    sourceCard
                    summaryCard
                    if model.candidates.isEmpty {
                        emptyCard
                    } else {
                        candidateControls
                        LazyVStack(alignment: .leading, spacing: Space.sm) {
                            ForEach(filteredCandidates) { candidate in
                                candidateRow(candidate)
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
                .padding(.bottom, model.candidates.isEmpty ? 0 : 84)
            }
        }
        .navigationTitle("垃圾文件识别")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.isDeleting)
        .hidesTabBar()
        .onAppear {
            prepareSelection()
            Task { await results.restoreIfNeeded() }
        }
        .onDisappear { model.cancelScan() }
        .sheet(isPresented: $showDirectoryPicker) {
            PeachNavigationContainer {
                Peach115DirectoryPickerView(accountID: accountID, title: "选择扫描目录", onRelogin: {
                    showDirectoryPicker = false
                    notice = "115 登录状态已失效，请先到「设置 → 文件源」重新登录。"
                }) { cid, name, path in
                    customRoot = Peach115Mount(accountID: accountID, directoryID: cid, name: name, path: path)
                    selectedDirectoryID = cid
                    showDirectoryPicker = false
                    clearResults()
                }
            }
        }
        .alert("删除所选垃圾文件", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除 \(selectedCandidates.count) 个文件", role: .destructive) {
                model.delete(selectedCandidates)
            }
        } message: {
            Text("删除前会再次核对文件名和大小。确认后调用 115 删除接口，将 \(selectedCandidates.count) 个文件（\(formatBytes(selectedBytes))）移入回收站；不会删除文件夹。")
        }
        .alert("垃圾文件识别", isPresented: Binding(get: { !model.error.isEmpty }, set: { if !$0 { model.clearError() } })) {
            Button("知道了") { model.clearError() }
        } message: {
            Text(model.error)
        }
        .alert("提示", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("知道了") { notice = "" }
        } message: {
            Text(notice)
        }
    }

    private var sourceCard: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Label("扫描范围", systemImage: "folder.badge.magnifyingglass")
                    .font(.headline)
                    .foregroundStyle(.primary)
                if accounts.accounts.isEmpty {
                    Text("尚未登录 115。请先到「设置 → 文件源」登录并挂载目录。")
                        .font(.subheadline)
                        .foregroundStyle(TextColor.secondary)
                } else {
                    Picker("115 账号", selection: Binding(get: { accountID }, set: changeAccount)) {
                        ForEach(accounts.accounts) { account in
                            Text(account.nickname.isEmpty ? "115 账号" : account.nickname).tag(account.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(model.busy)

                    if availableRoots.isEmpty {
                        Text("该账号还没有挂载目录。请选择本次要扫描的目录，不会自动扫描整个网盘。")
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                    } else {
                        Picker("扫描目录", selection: Binding(get: { selectedDirectoryID }, set: changeDirectory)) {
                            ForEach(availableRoots) { root in
                                Text(root.path.isEmpty ? root.name : root.path).tag(root.directoryID)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(model.busy)
                    }

                    Button("选择其他 115 目录") { showDirectoryPicker = true }
                        .buttonStyle(.bordered)
                        .disabled(model.busy || accountID.isEmpty)
                }

                HStack(spacing: Space.sm) {
                    Button {
                        if model.isScanning { model.cancelScan() }
                        else if let selectedRoot {
                            selected.removeAll()
                            model.start(root: selectedRoot)
                        }
                    } label: {
                        Label(model.isScanning ? "取消扫描" : "单独扫描", systemImage: model.isScanning ? "xmark.circle" : "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isDeleting || (!model.isScanning && selectedRoot == nil))
                }
                Text("常规「扫描 / 扫描与入库 / 全量对账」会在同一次目录扫描中直接更新垃圾结果；这里也可按所选目录单独扫描。只列文件，不删除文件夹；字幕、作品资料、分卷、有效番号媒体及正片配套图会被保护。所有候选默认不勾选。")
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var summaryCard: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack {
                    Text("识别结果").font(.headline).foregroundStyle(.primary)
                    Spacer()
                    if model.isScanning || model.isDeleting { ProgressView() }
                }
                if !model.progress.isEmpty {
                    Text(model.progress)
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(3)
                }
                if !resultStatus.isEmpty {
                    Text(resultStatus)
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if results.hasResult {
                    Text("结果来源：\(results.source)")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                if !model.candidates.isEmpty {
                    let high = model.candidates.filter { !$0.requiresReview }.count
                    Text("高置信 \(high) · 需复核 \(model.candidates.count - high) · 已选择 \(selectedCandidates.count)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    private var emptyCard: some View {
        GlassCard(radius: Radius.card, padding: Space.lg) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Image(systemName: model.scanCompleted ? "checkmark.shield" : "trash.circle")
                    .font(.title2)
                    .foregroundStyle(Brand.accentText)
                Text(model.scanCompleted ? "未发现符合规则的垃圾文件" : (results.hasResult ? "部分目录未完成扫描" : "常规扫描后自动显示，也可单独扫描"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("识别结合文件名、类型、大小、同目录正片、作品番号和跨目录重复附件评分。分数只用于复核，不会自动删除。")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var candidateControls: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Picker("候选过滤", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(spacing: Space.sm) {
                Button("选择高置信") {
                    selected.formUnion(model.candidates.filter { !$0.requiresReview && $0.isDeletable }.map(\.id))
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)
                Button("清空选择") { selected.removeAll() }
                    .buttonStyle(.bordered)
                    .disabled(model.busy || selected.isEmpty)
                Spacer()
                Button(role: .destructive) { showDeleteConfirm = true } label: {
                    Text("删除所选（\(selectedCandidates.count)）")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.busy || selectedCandidates.isEmpty)
            }
        }
    }

    private func candidateRow(_ candidate: PeachJunkFileCandidate) -> some View {
        Button {
            guard !model.busy, candidate.isDeletable else { return }
            if selected.contains(candidate.id) { selected.remove(candidate.id) }
            else { selected.insert(candidate.id) }
        } label: {
            GlassCard(radius: Radius.card, padding: Space.md) {
                HStack(alignment: .top, spacing: Space.sm) {
                    Image(systemName: selected.contains(candidate.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected.contains(candidate.id) ? Brand.accentText : TextColor.secondary)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top) {
                            Text(candidate.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Text(candidate.requiresReview ? "复核 \(candidate.score)" : "高置信 \(candidate.score)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(candidate.requiresReview ? StateColor.warningText : StateColor.errorText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        Text(candidate.directoryPath)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(2)
                        Text(formatBytes(candidate.bytes))
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                        ForEach(candidate.reasons, id: \.self) { reason in
                            Label(reason, systemImage: "exclamationmark.circle")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !candidate.isDeletable {
                            Text("文件 ID 无效，不可远端删除")
                                .font(.caption)
                                .foregroundStyle(StateColor.errorText)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.momRowPress)
        .disabled(model.busy || !candidate.isDeletable)
        .accessibilityLabel("\(candidate.name)，\(candidate.requiresReview ? "需复核" : "高置信")，\(selected.contains(candidate.id) ? "已选择" : "未选择")")
    }

    private func prepareSelection() {
        guard accountID.isEmpty else { return }
        accountID = accounts.activeAccount?.id ?? accounts.accounts.first?.id ?? ""
        selectedDirectoryID = accounts.mounts(for: accountID).first?.directoryID ?? ""
    }

    private func changeAccount(_ newValue: String) {
        guard newValue != accountID else { return }
        accountID = newValue
        customRoot = nil
        selectedDirectoryID = accounts.mounts(for: newValue).first?.directoryID ?? ""
        clearResults()
    }

    private func changeDirectory(_ newValue: String) {
        guard newValue != selectedDirectoryID else { return }
        selectedDirectoryID = newValue
        clearResults()
    }

    private func clearResults() {
        // 仅切换下一次单独扫描的范围；常规扫描结果由共享仓库保留，候选自身携带账号归属。
        selected.removeAll()
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        PeachTrafficMeter.formatBytes(Int(min(bytes, UInt64(Int.max))))
    }
}
