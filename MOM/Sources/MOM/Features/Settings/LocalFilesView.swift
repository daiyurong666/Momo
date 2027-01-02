import SwiftUI
import UIKit
import MOMDesign
import MOMGoSpeed

// MARK: - 本地文件夹
struct LocalFilesView: View {
    @State private var currentURL: URL
    @State private var entries: [LocalEntry] = []
    @State private var share: ShareItem?
    @State private var errorText: String?

    private let root: URL

    init(root: URL? = nil) {
        if root == nil {
            GoSpeedDownloadCenter.prepareStorage()
        }
        let base = root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.root = base
        _currentURL = State(initialValue: base)
    }

    var body: some View {
        List {
            Section {
                if currentURL != root {
                    Button {
                        goUp()
                    } label: {
                        Label("上一级", systemImage: "arrow.up.left")
                    }
                }

                if entries.isEmpty {
                    Text("这个文件夹是空的")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            open(entry)
                        } label: {
                            HStack(spacing: Space.sm) {
                                Image(systemName: entry.isDirectory ? "folder" : "doc")
                                    .foregroundStyle(entry.isDirectory ? Brand.accentText : TextColor.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.callout)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !entry.isDirectory {
                                        Text(entry.detail)
                                            .font(.caption2)
                                            .foregroundStyle(TextColor.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                                if entry.isDirectory {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                } else {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.caption)
                                        .foregroundStyle(TextColor.secondary)
                                }
                            }
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
            } header: {
                Text(relativePath)
            } footer: {
                Text("这里是 App 的 Documents 目录；所有下载默认保存到 Downloads 文件夹（GoSpeed 引擎）。开启文件共享后，也可以在系统「文件」App → 我的 iPhone → MOM 中直接查看。")
                    .font(.caption2)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("本地文件夹")
        .navigationBarTitleDisplayMode(.inline)
        .task { reload() }
        .sheet(item: $share) { item in
            LocalShareSheet(items: [item.url])
        }
        .alert("无法打开", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("好", role: .cancel) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    private var relativePath: String {
        guard currentURL != root else { return "Documents" }
        let prefix = root.path
        let path = currentURL.path
        if path.hasPrefix(prefix) {
            let suffix = String(path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return suffix.isEmpty ? "Documents" : "Documents/\(suffix)"
        }
        return currentURL.lastPathComponent
    }

    private func reload() {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: currentURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )) ?? []
        entries = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? false
            let size = values?.fileSize ?? 0
            let date = values?.contentModificationDate
            return LocalEntry(url: url, isDirectory: isDirectory, size: size, modified: date)
        }
        .sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func open(_ entry: LocalEntry) {
        if entry.isDirectory {
            currentURL = entry.url
            reload()
        } else {
            share = ShareItem(url: entry.url)
        }
    }

    private func goUp() {
        guard currentURL != root else { return }
        currentURL = currentURL.deletingLastPathComponent()
        reload()
    }
}

struct LocalEntry: Identifiable {
    let url: URL
    let isDirectory: Bool
    let size: Int
    let modified: Date?

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var detail: String {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        guard let modified else { return bytes }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return "\(bytes) · \(formatter.string(from: modified))"
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct LocalShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
