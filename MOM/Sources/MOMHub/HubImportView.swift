import SwiftUI
import UniformTypeIdentifiers
import UIKit
import MOMDesign

/// 订阅文件允许的后缀与系统文件选择器内容类型。
/// 发现-订阅只接受 .json / .enc / .js，避免把图片、压缩包等无关文件送进解析器。
enum HubSubscriptionFileType {
    static let allowedExtensions: Set<String> = ["json", "enc", "js"]

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.json]
        if let js = UTType(filenameExtension: "js") ?? UTType(filenameExtension: "js", conformingTo: .text) {
            types.append(js)
        }
        if let enc = UTType(filenameExtension: "enc") ?? UTType(filenameExtension: "enc", conformingTo: .data) {
            types.append(enc)
        }
        return types
    }

    static func isAllowed(_ url: URL) -> Bool {
        allowedExtensions.contains(url.pathExtension.lowercased())
    }
}

/// 使用 UIKit UIDocumentPickerViewController 直接从当前顶层页面弹出文件选择器。
/// SwiftUI 文件导入器在部分 iOS 版本/容器内会出现点击文件无回调的问题，
/// 这里改为 asCopy=true 的系统文档选择器，仅展示 .json / .enc / .js 三类文件。
final class HubDocumentPickerSession: NSObject, UIDocumentPickerDelegate {
    private static var retained: HubDocumentPickerSession?
    private let onPick: (URL) -> Void
    private let onCancel: () -> Void

    private init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.onPick = onPick
        self.onCancel = onCancel
    }

    @MainActor
    static func present(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void = {}) {
        guard let top = topViewController() else {
            onCancel()
            return
        }
        let session = HubDocumentPickerSession(onPick: onPick, onCancel: onCancel)
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: HubSubscriptionFileType.allowedContentTypes,
            asCopy: true
        )
        picker.delegate = session
        picker.allowsMultipleSelection = false
        retained = session
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let picked = urls.first
        release()
        guard let url = picked else {
            onCancel()
            return
        }
        onPick(url)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        release()
        onCancel()
    }

    private func release() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if HubDocumentPickerSession.retained === self {
                HubDocumentPickerSession.retained = nil
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

/// 导入订阅：上方粘贴订阅地址，下方选择本地文件。
/// 入口自身不绑定具体格式：先交给已注册的独立模块（例如 BOX / WeBox）识别，
/// 命中就由该模块导入；未命中再按 Hub JSON 单源包（schemaVersion 1）导入。
/// 两类订阅的存储、解析、运行时与播放列表完全隔离，禁止混用。
public struct HubImportView: View {
    @StateObject private var store = HubStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var successText: String?

    public init() {}

    public var body: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    linkSection
                    fileSection

                    if let errorText {
                        messageCard(text: errorText, symbol: "exclamationmark.triangle", tint: StateColor.error)
                    }
                    if let successText {
                        messageCard(text: successText, symbol: "checkmark.circle", tint: StateColor.success)
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxl)
            }
            .background(SheetSurfaceBackground().ignoresSafeArea())
            .navigationTitle("导入订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(Brand.accentText)
                }
            }
        }
    }

    // MARK: 订阅地址

    private var linkSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("订阅地址")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            HStack(spacing: 8) {
                TextField("输入订阅地址", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button {
                    if let text = UIPasteboard.general.string {
                        urlText = text
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .frame(width: 44, height: 44)
                        .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("粘贴")
            }

            Button {
                importLink()
            } label: {
                HStack(spacing: 7) {
                    if busy {
                        ProgressView().tint(Brand.onAccentControl)
                    } else {
                        Image(systemName: "arrow.down.circle")
                    }
                    Text(busy ? "正在导入…" : "导入")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Brand.onAccentControl)
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(Capsule())
            }
            .buttonStyle(NativeLiquidGlassButtonStyle(.prominent))
            .disabled(busy || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    // MARK: 订阅文件

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("订阅文件")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Button {
                beginFileSelection()
            } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: "doc.badge.plus")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                    Text("选择文件")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                .padding(Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
            }
            .buttonStyle(.momRowPress)
            .disabled(busy)
        }
    }

    // MARK: 路由动作

    private func beginFileSelection() {
        guard !busy else { return }
        errorText = nil
        successText = nil
        HubDocumentPickerSession.present { url in
            importFile(url)
        } onCancel: {}
    }

    private func importLink() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme,
              scheme == "https" || scheme == "http" else {
            errorText = "请输入完整的 http(s) 地址"
            return
        }
        busy = true
        errorText = nil
        successText = nil
        Task {
            do {
                let data = try await download(url)
                let message = try await importPayload(data, sourceHint: url.absoluteString)
                await MainActor.run {
                    busy = false
                    successText = message
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { dismiss() }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func importFile(_ url: URL) {
        guard HubSubscriptionFileType.isAllowed(url) else {
            errorText = "仅支持 .json、.enc、.js 订阅文件"
            return
        }
        busy = true
        errorText = nil
        successText = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let hint = url.lastPathComponent
            Task {
                do {
                    let message = try await importPayload(data, sourceHint: hint)
                    await MainActor.run {
                        busy = false
                        successText = message
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { dismiss() }
                    }
                } catch {
                    await MainActor.run {
                        busy = false
                        errorText = error.localizedDescription
                    }
                }
            }
        } catch {
            busy = false
            errorText = error.localizedDescription
        }
    }

    /// 先让已注册的独立模块识别（BOX / WeBox），否则走 Hub JSON 导入。
    private func importPayload(_ data: Data, sourceHint: String) async throws -> String {
        if let importer = HubExternalImportRegistry.shared.importer,
           let format = importer.recognize(data), !format.isEmpty {
            return try await importer.importData(data, sourceHint: sourceHint)
        }
        let item = try store.importData(data, sourceHint: sourceHint)
        return "已导入「\(item.name)」v\(item.version)"
    }

    private func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("MOM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, application/javascript, */*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw SubscriptionError.network("HTTP \(http.statusCode)，订阅地址拒绝访问")
                }
                guard (200...299).contains(http.statusCode) else {
                    throw SubscriptionError.network("HTTP \(http.statusCode)")
                }
            }
            return data
        } catch let error as SubscriptionError {
            throw error
        } catch {
            throw SubscriptionError.network(error.localizedDescription)
        }
    }

    private func messageCard(text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(tint.opacity(0.20), lineWidth: 0.5)
        )
    }
}