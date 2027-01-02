import SwiftUI
import UIKit
import MOMDesign

public enum PeachExportTaskState: String, Codable, Sendable {
    case running
    case completed
    case failed
}

public struct PeachExportTask: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var fileName: String
    public var state: PeachExportTaskState
    public var completed: Int
    public var total: Int
    public var linkCount: Int
    public var failedItems: Int
    public var message: String
    public var summary: String?
    public var error: String?
    public var outputPath: String?
    public var createdAt: Date
    public var completedAt: Date?

    public var progress: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    public var outputURL: URL? {
        guard let outputPath, !outputPath.isEmpty else { return nil }
        return URL(fileURLWithPath: outputPath)
    }
}

/// 下载中心导出任务注册表（与应用内其他模块解耦）：
/// - LTX 等高并发导出任务在后台写入本注册表；
/// - 下载中心读取进度，完成后通过系统右滑提供分享 / 删除；
/// - 任务记录与导出文件持久化到 Application Support/MOM/LTXExports。
@MainActor
public final class PeachExportCenter: ObservableObject {
    public static let shared = PeachExportCenter()

    @Published public private(set) var tasks: [PeachExportTask] = []

    private init() {
        tasks = Self.loadTasks()
        var changed = false
        for index in tasks.indices where tasks[index].state == .running {
            tasks[index].state = .failed
            tasks[index].message = "导出已中断"
            tasks[index].error = "应用上次退出时导出尚未完成，可重新发起导出"
            tasks[index].completedAt = Date()
            changed = true
        }
        if changed { persist() }
    }

    private static func exportsDirectory() -> URL {
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let directory = root
            .appendingPathComponent("MOM", isDirectory: true)
            .appendingPathComponent("LTXExports", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func tasksURL() -> URL {
        exportsDirectory().appendingPathComponent("export-tasks.json")
    }

    private static func loadTasks() -> [PeachExportTask] {
        guard let data = try? Data(contentsOf: tasksURL()) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PeachExportTask].self, from: data)) ?? []
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(tasks) else { return }
        try? data.write(to: Self.tasksURL(), options: .atomic)
    }

    public func outputURL(fileName: String) -> URL {
        Self.exportsDirectory().appendingPathComponent(fileName)
    }

    @discardableResult
    public func createTask(title: String, fileName: String, total: Int) -> UUID {
        let id = UUID()
        let task = PeachExportTask(
            id: id,
            title: title,
            fileName: fileName,
            state: .running,
            completed: 0,
            total: max(0, total),
            linkCount: 0,
            failedItems: 0,
            message: "准备导出…",
            summary: nil,
            error: nil,
            outputPath: nil,
            createdAt: Date(),
            completedAt: nil
        )
        tasks.insert(task, at: 0)
        persist()
        return id
    }

    public func advance(id: UUID, processed: Int, linkDelta: Int, failedDelta: Int) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].completed = min(tasks[index].total, tasks[index].completed + max(0, processed))
        tasks[index].linkCount += max(0, linkDelta)
        tasks[index].failedItems += max(0, failedDelta)
        tasks[index].message = "正在高并发导出…"
    }

    public func complete(id: UUID, outputURL: URL, summary: String, linkCount: Int) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].state = .completed
        tasks[index].completed = tasks[index].total
        tasks[index].linkCount = max(0, linkCount)
        tasks[index].summary = summary
        tasks[index].message = "导出完成"
        tasks[index].error = nil
        tasks[index].outputPath = outputURL.path
        tasks[index].completedAt = Date()
        persist()
    }

    public func fail(id: UUID, message: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].state = .failed
        tasks[index].message = "导出失败"
        tasks[index].error = message
        tasks[index].completedAt = Date()
        persist()
    }

    public func delete(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let task = tasks.remove(at: index)
        if let url = task.outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        persist()
    }
}

// MARK: - 下载中心导出列表

public struct PeachExportCenterList: View {
    @StateObject private var center = PeachExportCenter.shared
    @State private var shareItem: PeachShareItem?

    public init() {}

    public var body: some View {
        Group {
            if center.tasks.isEmpty {
                ScrollView {
                    GlassCard(radius: Radius.card, padding: Space.lg) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("暂无导出任务")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("在 LTX 专区右上角「更多 → 导出」创建整站磁力 / ed2k 导出；任务会在这里显示实时进度，完成后右滑即可分享或删除。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.sm)
                }
            } else {
                List {
                    Section {
                        ForEach(center.tasks) { task in
                            exportRow(task)
                                .listRowInsets(EdgeInsets(top: 6, leading: Space.margin, bottom: 6, trailing: Space.margin))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if task.state == .completed, let url = task.outputURL {
                                        Button {
                                            shareItem = PeachShareItem(url: url)
                                        } label: {
                                            Label("分享", systemImage: "square.and.arrow.up")
                                        }
                                        .tint(.blue)

                                        Button(role: .destructive) {
                                            center.delete(id: task.id)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    } else if task.state == .failed {
                                        Button(role: .destructive) {
                                            center.delete(id: task.id)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                }
                        }
                    } header: {
                        HStack {
                            Text("导出任务 \(center.tasks.count)")
                            Spacer(minLength: 0)
                            Text("完成后右滑分享 / 删除")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                        }
                        .textCase(nil)
                        .padding(.horizontal, Space.xs)
                    }
                }
                .listStyle(.plain)
                .modifier(PeachExportListBackground())
            }
        }
        .sheet(item: $shareItem) { item in
            PeachShareSheet(items: [item.url])
        }
    }

    private func exportRow(_ task: PeachExportTask) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .center, spacing: Space.sm) {
                    MOMRowIcon(symbol: iconName(for: task), tone: tone(for: task))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(stateText(for: task))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stateColor(for: task))
                    }
                    Spacer(minLength: 0)
                }

                if task.state == .running {
                    ProgressView(value: task.progress)
                        .progressViewStyle(.linear)
                        .tint(Brand.accent)
                    HStack(spacing: Space.xs) {
                        Text("\(task.message) · 已查询 \(task.completed) / \(task.total)")
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                        Spacer(minLength: 0)
                        Text("\(Int(task.progress * 100))%")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    Text("已获取 \(task.linkCount) 条链接\(task.failedItems > 0 ? " · 失败 \(task.failedItems) 条" : "")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                } else if task.state == .completed {
                    if let summary = task.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("文件：\(task.fileName)")
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("右滑此条目可分享或删除导出文件")
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                } else {
                    Text(task.error ?? task.message)
                        .font(.caption)
                        .foregroundStyle(StateColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func iconName(for task: PeachExportTask) -> String {
        switch task.state {
        case .running: return "arrow.down.doc.fill"
        case .completed: return "doc.text.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func tone(for task: PeachExportTask) -> MOMRowIconTone {
        switch task.state {
        case .running: return .blue
        case .completed: return .green
        case .failed: return .red
        }
    }

    private func stateText(for task: PeachExportTask) -> String {
        switch task.state {
        case .running: return "导出中 · \(Int(task.progress * 100))%"
        case .completed: return "已完成 · \(task.linkCount) 条链接"
        case .failed: return "导出失败"
        }
    }

    private func stateColor(for task: PeachExportTask) -> Color {
        switch task.state {
        case .running: return TextColor.secondary
        case .completed: return StateColor.success
        case .failed: return StateColor.error
        }
    }
}

private struct PeachExportListBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden).background(Color.clear)
        } else {
            content.background(Color.clear)
        }
    }
}