import SwiftUI
import UIKit
import MOMDesign
import MOMGoSpeed

// MARK: - GoSpeed 本机下载界面（调用 MOMGoSpeed 统一引擎）

public struct PeachNativeDownloadsView: View {
    @StateObject private var store = GoSpeedDownloadCenter.shared
    @State private var shareItem: PeachShareItem?
    @State private var showAdvanced = false
    @FocusState private var inputFocused: Bool

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                GlassCard(radius: Radius.card, padding: Space.md) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("添加下载链接")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        HStack(spacing: Space.xs) {
                            TextField("粘贴 http/https/m3u8 下载地址", text: $store.inputURL)
                                .font(.subheadline)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .focused($inputFocused)
                                .submitLabel(.go)
                                .onSubmit { store.submitInput() }
                                .padding(.horizontal, 12)
                                .frame(height: 42)
                                .modifier(PeachGlassPillModifier())
                            Button("添加") {
                                store.submitInput()
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 42)
                            .modifier(PeachGlassPillModifier())
                            .buttonStyle(.momRowPress)
                        }

                        DisclosureGroup(isExpanded: $showAdvanced) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text("自定义请求头（每行 `Key: Value`）")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(TextColor.secondary)
                                TextEditor(text: $store.inputHeadersText)
                                    .font(.caption.monospaced())
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .frame(minHeight: 70, maxHeight: 110)
                                    .padding(6)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                    )
                                Text("代理（可选：http://host:port / https:// / socks5://）")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(TextColor.secondary)
                                TextField("例如 http://127.0.0.1:7890", text: $store.inputProxyText)
                                    .font(.caption.monospaced())
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.URL)
                                    .padding(.horizontal, 10)
                                    .frame(height: 38)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .padding(.top, Space.xs)
                        } label: {
                            Text("自定义请求头 / 代理")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(TextColor.secondary)
                        }

                        if !store.inputError.isEmpty {
                            Text(store.inputError)
                                .font(.caption)
                                .foregroundStyle(StateColor.errorText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("所有下载统一由 GoSpeed 内核执行：HTTP 多连接 Range 分段、HLS 分片下载与合并（AES-128 / fMP4）、自定义请求头与 HTTP/SOCKS 代理、断点续传、任务持久化与暂停/重试；成片默认保存到本地 Documents/Downloads 文件夹（文件 App → 我的 iPhone → MOM → Downloads），不再写入相册。")
                            .font(.caption2)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Text("保存位置：Documents/Downloads（文件 App → 我的 iPhone → MOM → Downloads）")
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Text("本机下载任务 \(store.tasks.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if store.tasks.contains(where: { $0.state == .completed }) {
                        Button("清除已完成记录") { store.clearCompleted() }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Brand.accentText)
                            .buttonStyle(.momRowPress)
                    }
                }

                if store.tasks.isEmpty {
                    GlassCard(radius: Radius.card, padding: Space.lg) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("暂无本机下载任务")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("输入 HTTP/HTTPS 文件直链或 HLS m3u8 后，GoSpeed 以最多 4 路 Range 并行下载或 4 并发合并 HLS 分片，成片保存到本地 Documents/Downloads。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    ForEach(store.tasks) { task in
                        taskRow(task)
                    }
                }
            }
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.sm)
        }
        .sheet(item: $shareItem) { item in
            PeachShareSheet(items: [item.url])
        }
    }

    private func taskRow(_ task: GoSpeedDownloadTask) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .top, spacing: Space.sm) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(task.urlString)
                            .font(.caption2.monospaced())
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(task.state.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(task.state == .completed ? Brand.accentText : Color.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }

                if task.totalBytes > 0 || task.isHLS {
                    ProgressView(value: task.progress)
                        .tint(Brand.accent)
                }
                HStack(spacing: Space.xs) {
                    Text(task.bytesText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(TextColor.secondary)
                    if task.totalBytes > 0 || task.isHLS {
                        Text("· \(Int((task.progress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(TextColor.secondary)
                    }
                    Spacer(minLength: 0)
                    if task.isHLS {
                        Text("HLS")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Brand.accent.opacity(0.12), in: Capsule())
                    }
                    if let headers = task.customHeaders, !headers.isEmpty {
                        Text("请求头 \(headers.count)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(TextColor.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    if let proxy = task.proxyURL, !proxy.isEmpty {
                        Text("代理")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(TextColor.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
                Text(task.message)
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: Space.xs) {
                    if task.state == .downloading || task.state == .queued {
                        actionChip("暂停", icon: "pause.fill") { store.pause(task.id) }
                    } else if task.state == .paused {
                        actionChip("继续", icon: "play.fill") { store.resume(task.id) }
                    } else if task.state == .failed {
                        actionChip("重试", icon: "arrow.clockwise") { store.retry(task.id) }
                    } else if task.state == .completed {
                        Button {
                            shareItem = PeachShareItem(url: task.fileURL)
                        } label: {
                            taskActionLabel("分享文件", icon: "square.and.arrow.up")
                        }
                        .buttonStyle(.momRowPress)
                    }
                    Spacer(minLength: 0)
                    actionChip("删除", icon: "trash", role: .destructive) {
                        store.delete(task.id, removeFile: false)
                    }
                }
            }
        }
    }

    private func actionChip(_ title: String, icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            taskActionLabel(title, icon: icon)
        }
        .buttonStyle(.momRowPress)
    }

    private func taskActionLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .modifier(PeachGlassPillModifier())
        .contentShape(Capsule())
    }
}