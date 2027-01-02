import SwiftUI
import WebKit
import UniformTypeIdentifiers
import MOMDesign

// MARK: - 内嵌隔离浏览器

@MainActor
private final class HubVerifyWebSession: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published var title: String = "站点验证"
    @Published var hostText: String = ""
    @Published var isLoading: Bool = false
    @Published var progress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    private var observations: [NSKeyValueObservation] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        self.webView = view
        super.init()
        view.navigationDelegate = self
        observations.append(view.observe(\.title, options: [.new]) { [weak self] view, _ in
            let value = view.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty else { return }
            Task { @MainActor in self?.title = value }
        })
        observations.append(view.observe(\.url, options: [.new]) { [weak self] view, _ in
            let host = view.url?.host ?? ""
            Task { @MainActor in self?.hostText = host }
        })
        observations.append(view.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            let value = view.estimatedProgress
            Task { @MainActor in self?.progress = value }
        })
        observations.append(view.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            let loading = view.isLoading
            Task { @MainActor in self?.isLoading = loading }
        })
        observations.append(view.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            let value = view.canGoBack
            Task { @MainActor in self?.canGoBack = value }
        })
        observations.append(view.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
            let value = view.canGoForward
            Task { @MainActor in self?.canGoForward = value }
        })
    }

    func load(_ url: URL) {
        isLoading = true
        hostText = url.host ?? ""
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.isLoading = false
            self.canGoBack = webView.canGoBack
            self.canGoForward = webView.canGoForward
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.isLoading = false }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.isLoading = false }
    }
}

private struct HubVerifyWebView: UIViewRepresentable {
    let session: HubVerifyWebSession

    func makeUIView(context: Context) -> WKWebView {
        session.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

public struct HubSiteVerifyView: View {
    public let sourceID: String
    public let sourceName: String
    public let scope: HubCookieScope
    public let initialURL: URL
    public let onSaved: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = HubVerifyWebSession()
    @State private var saving = false
    @State private var errorText: String?

    public init(sourceID: String, sourceName: String, scope: HubCookieScope, initialURL: URL, onSaved: @escaping (Int) -> Void) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.scope = scope
        self.initialURL = initialURL
        self.onSaved = onSaved
    }

    public var body: some View {
        NavigationView {
            ZStack(alignment: .top) {
                HubVerifyWebView(session: session)
                    .opacity(session.isLoading ? 0.65 : 1)
                if session.isLoading {
                    ProgressView(value: max(0.02, session.progress))
                        .progressViewStyle(.linear)
                        .tint(Brand.accent)
                }
                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(StateColor.errorText)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 12)
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 14) {
                    Button { session.goBack() } label: { Image(systemName: "chevron.left") }
                        .disabled(!session.canGoBack)
                        .accessibilityLabel("后退")
                    Button { session.goForward() } label: { Image(systemName: "chevron.right") }
                        .disabled(!session.canGoForward)
                        .accessibilityLabel("前进")
                    Button { session.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("刷新")
                    Spacer()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(session.hostText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        saveCookies()
                    } label: {
                        if saving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("保存 Cookie")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .disabled(saving)
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .background(.ultraThinMaterial)
            }
            .navigationTitle("\(sourceName) · 站点验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { session.load(initialURL) }
    }

    private func saveCookies() {
        saving = true
        errorText = nil
        let store = session.webView.configuration.websiteDataStore.httpCookieStore
        session.webView.evaluateJavaScript("navigator.userAgent") { userAgentValue, _ in
            let userAgent = userAgentValue as? String
            store.getAllCookies { cookies in
                let count = HubCookieJar.shared.saveBrowserCookies(sourceID: sourceID, scope: scope, cookies: cookies, userAgent: userAgent)
                DispatchQueue.main.async {
                    saving = false
                    guard count > 0 else {
                        errorText = "没有捕获到属于授权域名的 Cookie，请先在页面完成登录或验证"
                        return
                    }
                    HubSiteAccessCenter.shared.clear(sourceID: sourceID)
                    onSaved(count)
                    dismiss()
                }
            }
        }
    }
}

// MARK: - Cookie 管理面板

public struct HubSiteAccessPanel: View {
    public let subscription: ImportedSubscription
    public let package: SubscriptionPackage?
    public let initialMessage: String?
    public let onCompleted: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var center = HubSiteAccessCenter.shared
    @State private var showVerify = false
    @State private var showImporter = false
    @State private var importText = ""
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var cookieRevision = 0
    private let scope: HubCookieScope

    public init(subscription: ImportedSubscription, package: SubscriptionPackage? = nil, initialMessage: String? = nil, onCompleted: (() -> Void)? = nil) {
        self.subscription = subscription
        let resolved = package ?? (try? HubStore.shared.decodedPackage(id: subscription.id))
        self.package = resolved
        self.initialMessage = initialMessage
        self.onCompleted = onCompleted
        self.scope = resolved.map { HubCookieScope(package: $0) } ?? HubCookieScope(origins: [])
    }

    private var summaries: [HubCookieDomainSummary] {
        _ = cookieRevision
        return HubCookieJar.shared.summaries(sourceID: subscription.id)
    }

    private var currentIssue: String? {
        center.issue(for: subscription.id) ?? initialMessage
    }

    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    statusCard
                    verifyCard
                    importCard
                    storedCard
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("站点验证与 Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showVerify) {
            if let url = scope.primaryURL {
                HubSiteVerifyView(
                    sourceID: subscription.id,
                    sourceName: subscription.name,
                    scope: scope,
                    initialURL: url
                ) { count in
                    cookieRevision &+= 1
                    setFeedback("已保存 \(count) 条 Cookie，将立即重试访问", error: false)
                    center.clear(sourceID: subscription.id)
                    onCompleted?()
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.plainText, .json, .data]) { result in
            handleFileResult(result)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: currentIssue == nil ? "checkmark.shield" : "exclamationmark.shield")
                    .foregroundStyle(currentIssue == nil ? StateColor.successText : StateColor.warningText)
                Text(currentIssue == nil ? "Cookie 按源隔离存储" : "当前站点需要验证")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            if let issue = currentIssue {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(authorizedText)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let feedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(feedbackIsError ? StateColor.errorText : StateColor.successText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var authorizedText: String {
        let hosts = scope.authorizedHosts
        return hosts.isEmpty ? "该源未声明 network.origins，无法自动隔离 Cookie" : "授权域名：\(hosts.joined(separator: "、"))"
    }

    private var verifyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("网页验证与登录")
                .font(.headline)
            Text("在隔离浏览器中打开源站完成人机验证、登录或输入邀请码；完成后只保存属于该源授权域名的 Cookie。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                guard scope.primaryURL != nil else {
                    setFeedback("该源没有可用的主域名", error: true)
                    return
                }
                showVerify = true
            } label: {
                Label("打开站点验证页面", systemImage: "safari")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
            }
            .buttonStyle(.borderedProminent)
            .disabled(scope.primaryURL == nil)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手动导入")
                .font(.headline)
            Button {
                showImporter = true
            } label: {
                Label("从文件导入 cookies.txt / JSON", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
            }
            .buttonStyle(.bordered)
            Text("或粘贴 `key=value; key2=value2`、Cookie JSON、Netscape cookies.txt：")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $importText)
                .font(.caption.monospaced())
                .frame(minHeight: 96)
                .padding(6)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
            Button {
                importPasted()
            } label: {
                Text("导入粘贴内容")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
            }
            .buttonStyle(.borderedProminent)
            .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var storedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已保存 Cookie")
                    .font(.headline)
                Spacer()
                Text("\(HubCookieJar.shared.allCookieCount(sourceID: subscription.id)) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if summaries.isEmpty {
                Text("尚未保存任何 Cookie")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(summaries) { summary in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(summary.domain)
                            .font(.caption.weight(.semibold))
                        Text(summary.names.joined(separator: "、"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button(role: .destructive) {
                    HubCookieJar.shared.clear(sourceID: subscription.id)
                    center.clear(sourceID: subscription.id)
                    cookieRevision &+= 1
                    setFeedback("已清空该源 Cookie", error: false)
                } label: {
                    Label("清空该源 Cookie", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func handleFileResult(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            setFeedback("文件选择失败：\(error.localizedDescription)", error: true)
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= 512 * 1024, let text = String(data: data, encoding: .utf8) else {
                    setFeedback("文件为空、不是 UTF-8 文本或超过 512 KiB", error: true)
                    return
                }
                let count = try HubCookieJar.shared.importText(sourceID: subscription.id, scope: scope, text: text)
                cookieRevision &+= 1
                center.clear(sourceID: subscription.id)
                setFeedback("已导入 \(count) 条 Cookie，将立即重试访问", error: false)
                onCompleted?()
            } catch {
                setFeedback(error.localizedDescription, error: true)
            }
        }
    }

    private func importPasted() {
        do {
            let count = try HubCookieJar.shared.importText(sourceID: subscription.id, scope: scope, text: importText)
            importText = ""
            cookieRevision &+= 1
            center.clear(sourceID: subscription.id)
            setFeedback("已导入 \(count) 条 Cookie，将立即重试访问", error: false)
            onCompleted?()
        } catch {
            setFeedback(error.localizedDescription, error: true)
        }
    }

    private func setFeedback(_ text: String, error: Bool) {
        feedback = text
        feedbackIsError = error
    }
}