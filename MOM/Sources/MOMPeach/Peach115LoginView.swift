import SwiftUI
import UIKit
import MOMDesign

// MARK: - 115 登录结果去向
public enum Peach115LoginOutcome: Equatable {
    /// 登录后选择挂载目录，写入 115 网盘挂载列表（文件源新增/重新登录）。
    case mount
    /// 登录后选择云下载保存目录（设置 → 115 云下载保存目录）。
    case offlineDirectory
}

// MARK: - 5.1 Cloud115LoginViewController 完整移植
/// 三种互斥登录方式：Cookie 直填 / 扫码登录 / 选择客户端；
/// 扫码授权身份与「选择客户端」10 种身份完全对齐 5.1 Cloud115Store.clients；
/// 登录校验成功后不自动关闭，而是直接切换到 115 根目录选择页，选择后立即挂载/保存。
struct Peach115LoginView: View {
    let targetAccountID: String
    let outcome: Peach115LoginOutcome
    let showsCloseButton: Bool
    let onComplete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = Peach115AccountStore.shared

    @State private var mode = 0
    @State private var cookieText = ""
    @State private var cookieBusy = false
    @State private var cookieStatus = ""

    @State private var selectedClientApp = ""
    @State private var clientExpanded = false
    @State private var qr: Peach115QRCode?
    @State private var qrStatus = "请先选择客户端身份"
    @State private var qrBusy = false
    @State private var pollTask: Task<Void, Never>?
    @State private var generation = 0

    @State private var directoryAccountID: String = ""
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    private let lime = Color(hex: 0x92E82A)
    private let warningOrange = StateColor.warningText
    private let errorRed = StateColor.errorText

    init(targetAccountID: String = "",
         outcome: Peach115LoginOutcome = .mount,
         showsCloseButton: Bool = false,
         onComplete: (() -> Void)? = nil) {
        self.targetAccountID = targetAccountID
        self.outcome = outcome
        self.showsCloseButton = showsCloseButton
        self.onComplete = onComplete
    }

    var body: some View {
        Group {
            if !directoryAccountID.isEmpty {
                Peach115DirectoryPickerView(
                    accountID: directoryAccountID,
                    title: outcome == .offlineDirectory ? "选择 115 云下载保存目录" : "选择挂载文件夹",
                    actionTitle: outcome == .offlineDirectory ? "保存到此目录" : "挂载当前目录",
                    showsCloseButton: showsCloseButton,
                    onRelogin: { directoryAccountID = "" }
                ) { cid, name, path in
                    if outcome == .offlineDirectory {
                        Peach115OfflineDirectoryStore.save(accountID: directoryAccountID, directoryID: cid, path: path == "/" ? "/" : path)
                    } else {
                        store.addMount(accountID: directoryAccountID, directoryID: cid, name: name, path: path)
                    }
                    onComplete?()
                }
            } else {
                loginBody
            }
        }
        .onDisappear { pollTask?.cancel() }
    }

    private var loginBody: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    Picker("登录方式", selection: $mode) {
                        Text("Cookie 直填").tag(0)
                        Text("扫码登录").tag(1)
                        Text("选择客户端").tag(2)
                    }
                    .pickerStyle(.segmented)

                    Text("三种方式互斥；凭证仅用于 115 官方接口，并保存在本机 Keychain。")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)

                    if mode == 0 {
                        cookiePanel
                    }
                    if mode == 2 {
                        clientPanel
                    }
                    if mode == 1 || (mode == 2 && !selectedClientApp.isEmpty) {
                        qrPanel
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
            .momScrollDismissKeyboard()
        }
        .navigationTitle("登录 115 网盘")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if showsCloseButton {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onChange(of: mode) { next in
            handleModeChange(next)
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("知道了") {}
        } message: {
            Text(alertMessage)
        }
    }

    // MARK: Cookie 直填

    private var cookiePanel: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("Cookie 文本")
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            ZStack(alignment: .topLeading) {
                GlassCard(radius: Radius.card, padding: 0) {
                    TextEditor(text: $cookieText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .frame(minHeight: 164, maxHeight: 164)
                        .padding(Space.sm)
                        .modifier(TransparentTextEditorBackground())
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                if cookieText.isEmpty {
                    Text("UID=...; CID=...; SEID=...")
                        .font(.subheadline)
                        .foregroundStyle(TextColor.secondary.opacity(0.8))
                        .padding(.horizontal, Space.md)
                        .padding(.vertical, Space.md + 2)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 176)

            Text("请粘贴包含 UID、CID、SEID 的单行 Cookie。点击登录后会先通过独立状态接口校验有效性，校验成功才保存会话，不读取目录。")
                .font(.footnote)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                loginWithCookie()
            } label: {
                Text(cookieBusy ? "正在校验…" : "登录")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Brand.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Capsule().fill(lime.opacity(cookieBusy ? 0.65 : 1)))
            }
            .buttonStyle(.momRowPress)
            .disabled(cookieBusy || cookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(cookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)
            .padding(.top, Space.xs)

            if !cookieStatus.isEmpty {
                Text(cookieStatus)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
            }
        }
    }

    // MARK: 选择客户端身份

    private var clientPanel: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Button {
                clientExpanded.toggle()
            } label: {
                HStack {
                    Text(selectedClientIdentity?.name ?? "选择客户端身份")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(TextColor.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.md)
                .frame(height: 50)
                .frame(maxWidth: .infinity)
                .modifier(PeachGlassPillModifier())
                .contentShape(Capsule())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel("选择客户端身份")

            if clientExpanded {
                GlassCard(radius: Radius.card, padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Peach115ClientIdentity.all) { identity in
                            Button {
                                selectClient(identity)
                            } label: {
                                HStack(spacing: Space.sm) {
                                    Image(systemName: "key.fill")
                                        .font(.headline)
                                        .foregroundStyle(warningOrange)
                                        .frame(width: 28)
                                    Text(identity.name)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                    if selectedClientApp == identity.app {
                                        Image(systemName: "checkmark")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(Brand.accentText)
                                    }
                                }
                                .padding(.horizontal, Space.sm)
                                .frame(height: 46)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.momRowPress)
                            if identity.id != Peach115ClientIdentity.all.last?.id {
                                Divider().padding(.leading, 44)
                            }
                        }
                    }
                }
            }

            Text("注意：以某端身份获取 Cookie 会使该端原有登录失效（挤下线），建议选择不常用的客户端。")
                .font(.footnote)
                .foregroundStyle(warningOrange)
                .fixedSize(horizontal: false, vertical: true)

            Text("Cookie 有效性跟随发起扫码的设备；发起设备退出登录后，该 Cookie 也会失效。")
                .font(.footnote)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if selectedClientApp.isEmpty {
                Text("请先选择客户端身份")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(TextColor.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Space.xs)
            }
        }
    }

    private var selectedClientIdentity: Peach115ClientIdentity? {
        Peach115ClientIdentity.all.first { $0.app == selectedClientApp }
    }

    // MARK: 扫码登录

    private var qrPanel: some View {
        let identityName = Peach115ClientIdentity.name(for: activeClientApp)
        return VStack(spacing: Space.sm) {
            Text("授权身份：\(identityName)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)

            ZStack {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Color.white)
                if let qr, let image = UIImage(data: qr.imageData) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                } else if qrBusy {
                    ProgressView()
                        .tint(.black)
                } else {
                    Image(systemName: "qrcode")
                        .font(.largeTitle)
                        .foregroundStyle(.black.opacity(0.35))
                }
            }
            .frame(width: 252, height: 252)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))

            Text(qrStatus)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(TextColor.secondary)
                .multilineTextAlignment(.center)
                .frame(minHeight: 22)

            Button {
                beginQR(clientApp: activeClientApp)
            } label: {
                Text("刷新二维码")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(errorRed)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .modifier(PeachGlassPillModifier())
                    .contentShape(Capsule())
            }
            .buttonStyle(.momRowPress)
            .disabled(qrBusy && qr == nil)
            .accessibilityLabel("刷新二维码")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Space.xs)
    }

    private var activeClientApp: String {
        mode == 1 ? "web" : selectedClientApp
    }

    // MARK: 模式切换

    private func handleModeChange(_ next: Int) {
        pollTask?.cancel()
        pollTask = nil
        generation &+= 1
        qr = nil
        qrBusy = false
        clientExpanded = false
        switch next {
        case 0:
            qrStatus = "请先选择客户端身份"
        case 1:
            selectedClientApp = "web"
            beginQR(clientApp: "web")
        case 2:
            selectedClientApp = ""
            qrStatus = "请先选择客户端身份"
        default:
            break
        }
    }

    private func selectClient(_ identity: Peach115ClientIdentity) {
        selectedClientApp = identity.app
        clientExpanded = false
        PeachLog("115 登录选择客户端身份 app=\(identity.app) name=\(identity.name)")
        beginQR(clientApp: identity.app)
    }

    // MARK: Cookie 登录

    private func loginWithCookie() {
        let raw = cookieText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        cookieBusy = true
        cookieStatus = "正在校验 Cookie…"
        Task {
            do {
                let normalized = try Peach115Signer.normalizedCookie(raw)
                let validated = try await Peach115Client.shared.validateCookie(normalized)
                await MainActor.run {
                    cookieBusy = false
                    cookieStatus = "登录成功，正在打开目录…"
                    cookieText = ""
                    completeLogin(validated: validated, cookie: normalized, clientApp: "manual")
                }
            } catch {
                await MainActor.run {
                    cookieBusy = false
                    cookieStatus = ""
                    presentError(title: "Cookie 校验失败", error: error)
                }
            }
        }
    }

    // MARK: 二维码轮询

    private func beginQR(clientApp: String) {
        guard !clientApp.isEmpty else { return }
        pollTask?.cancel()
        generation &+= 1
        let currentGeneration = generation
        qr = nil
        qrBusy = true
        qrStatus = "正在获取二维码…"
        pollTask = Task {
            do {
                let code = try await Peach115Client.shared.requestQRCode(clientApp: clientApp)
                await MainActor.run {
                    guard currentGeneration == generation else { return }
                    qr = code
                    qrBusy = false
                    qrStatus = "请使用 115 App 扫码"
                }
                var lastMismatch = 0
                for _ in 0..<60 {
                    if Task.isCancelled { return }
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    if Task.isCancelled { return }
                    let status = try await Peach115Client.shared.pollQRCode(code)
                    guard currentGeneration == generation else { return }
                    switch status {
                    case .waiting:
                        await MainActor.run { if currentGeneration == generation { qrStatus = "等待扫码…" } }
                        lastMismatch = 0
                    case .scanned:
                        await MainActor.run { if currentGeneration == generation { qrStatus = "已扫码，请在手机上确认登录…" } }
                        lastMismatch = 0
                    case .expired:
                        await MainActor.run {
                            guard currentGeneration == generation else { return }
                            qrStatus = "二维码已过期，请刷新二维码。"
                            qrBusy = false
                        }
                        return
                    case .cancelled:
                        await MainActor.run {
                            guard currentGeneration == generation else { return }
                            qrStatus = "授权已取消，请刷新二维码重试。"
                            qrBusy = false
                        }
                        return
                    case .confirmed:
                        await MainActor.run {
                            guard currentGeneration == generation else { return }
                            qrStatus = "已确认，正在换取会话…"
                            qrBusy = true
                        }
                        let cookie = try await Peach115Client.shared.confirmQRCode(code)
                        await MainActor.run {
                            guard currentGeneration == generation else { return }
                            qrStatus = "正在校验 Cookie…"
                        }
                        let validated = try await Peach115Client.shared.validateCookie(cookie)
                        await MainActor.run {
                            guard currentGeneration == generation else { return }
                            qrBusy = false
                            qrStatus = "登录成功，正在打开目录…"
                            completeLogin(validated: validated, cookie: cookie, clientApp: clientApp)
                        }
                        return
                    case .unknown:
                        lastMismatch += 1
                        if lastMismatch >= 3 {
                            await MainActor.run {
                                guard currentGeneration == generation else { return }
                                qrStatus = "二维码状态异常，请刷新重试。"
                                qrBusy = false
                            }
                            return
                        }
                    }
                }
                await MainActor.run {
                    guard currentGeneration == generation else { return }
                    qrStatus = "轮询超时，请刷新二维码重试。"
                    qrBusy = false
                }
            } catch {
                await MainActor.run {
                    guard currentGeneration == generation else { return }
                    qrBusy = false
                    qrStatus = "登录失败：\(error.localizedDescription)"
                    presentError(title: "115 登录失败", error: error)
                }
            }
        }
    }

    private func completeLogin(validated: Peach115ValidatedAccount, cookie: String, clientApp: String) {
        PeachLog("115 登录校验成功 client=\(clientApp) id=\(validated.userID.prefix(8))")
        let account = store.saveValidatedAccount(
            targetAccountID: targetAccountID,
            nickname: validated.nickname,
            userID: validated.userID,
            cookie: cookie,
            clientApp: clientApp
        )
        directoryAccountID = account.id
    }

    private func presentError(title: String, error: Error) {
        alertTitle = title
        alertMessage = error.localizedDescription
        showAlert = true
    }
}

private struct TransparentTextEditorBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content.onAppear {
                UITextView.appearance().backgroundColor = .clear
            }
        }
    }
}