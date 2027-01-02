import SwiftUI
import UIKit
import MOMDesign

/// PikPak 网盘登录页：账号密码登录 + 浏览器设备授权码登录。
public struct PikPakLoginView: View {
    let targetAccountID: String
    let showsCloseButton: Bool
    let onComplete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var store = PikPakAccountStore.shared

    @State private var mode = 0
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var statusMessage = ""
    @State private var errorMessage = ""

    @State private var deviceAuth: PikPakDeviceAuthorization?
    @State private var deviceClient: PikPakClient?
    @State private var devicePollTask: Task<Void, Never>?
    @State private var deviceStatus = ""

    public init(targetAccountID: String = "", showsCloseButton: Bool = false, onComplete: (() -> Void)? = nil) {
        self.targetAccountID = targetAccountID
        self.showsCloseButton = showsCloseButton
        self.onComplete = onComplete
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    Picker("登录方式", selection: $mode) {
                        Text("账号密码").tag(0)
                        Text("浏览器授权").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: mode) { _ in
                        errorMessage = ""
                        statusMessage = ""
                    }

                    Text("PikPak 凭证只保存在本机 Keychain；登录后可在「文件源」管理网盘文件，并在 JavRanking / LTX 专区调用 PikPak 秒播。")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if mode == 0 {
                        passwordPanel
                    } else {
                        devicePanel
                    }

                    if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(StateColor.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Space.xs)
                    }
                    if !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(StateColor.success)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Space.xs)
                    }

                    if !store.loggedInAccounts.isEmpty {
                        loggedInPanel
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
            .momScrollDismissKeyboard()
        }
        .navigationTitle("登录 PikPak 网盘")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if showsCloseButton {
                    Button("关闭") { dismiss() }
                        .font(.body.weight(.medium))
                }
            }
        }
        .onAppear {
            if let account = store.accounts.first(where: { $0.id == targetAccountID }) {
                username = account.username
            } else if username.isEmpty, let active = store.activeAccount {
                username = active.username
            }
        }
        .onDisappear { stopDevicePolling() }
    }

    // MARK: 账号密码

    private var passwordPanel: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            GlassCard(radius: Radius.card, padding: Space.md) {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text("账号")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TextColor.secondary)
                    TextField("邮箱或手机号", text: $username)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .font(.body)
                        .padding(.horizontal, Space.sm)
                        .frame(minHeight: 46)
                        .background(SurfaceColor.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))

                    Text("密码")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TextColor.secondary)
                        .padding(.top, Space.xs)
                    SecureField("PikPak 密码", text: $password)
                        .textContentType(.password)
                        .font(.body)
                        .padding(.horizontal, Space.sm)
                        .frame(minHeight: 46)
                        .background(SurfaceColor.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .onSubmit { submitPasswordLogin() }
                }
            }

            Button {
                submitPasswordLogin()
            } label: {
                Text(busy ? "正在登录…" : "登录")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Brand.onAccentControl)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 50)
                    .background(Brand.accentControl, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            }
            .buttonStyle(.momRowPress)
            .disabled(busy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            .opacity(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty ? 0.55 : 1)
            .padding(.top, Space.xs)
        }
    }

    private func submitPasswordLogin() {
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty, !password.isEmpty, !busy else { return }
        busy = true
        errorMessage = ""
        statusMessage = "正在校验账号…"
        Task {
            do {
                _ = try await store.signIn(username: account, password: password)
                busy = false
                statusMessage = "登录成功"
                password = ""
                onComplete?()
            } catch {
                busy = false
                statusMessage = ""
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: 浏览器设备授权

    private var devicePanel: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            GlassCard(radius: Radius.card, padding: Space.md) {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text("浏览器授权登录")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("点击下方按钮获取一次性授权码，在系统浏览器打开 PikPak 官网并确认授权，本页会自动完成登录。")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let auth = deviceAuth {
                        Text(auth.userCode)
                            .font(.title2.monospaced().weight(.bold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(.horizontal, Space.md)
                            .padding(.vertical, Space.sm)
                            .frame(maxWidth: .infinity)
                            .background(SurfaceColor.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))

                        Text("授权码 \(Int(max(0, auth.expiresAt - Date().timeIntervalSince1970)) / 60) 分钟内有效")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)

                        if let url = auth.verificationURL {
                            Button {
                                openURL(url)
                            } label: {
                                Label("在浏览器打开 PikPak 并确认", systemImage: "safari")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Brand.onAccentControl)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 48)
                                    .background(Brand.accentControl, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                            }
                            .buttonStyle(.momRowPress)
                        }

                        if !deviceStatus.isEmpty {
                            Text(deviceStatus)
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                        }
                    } else {
                        Button {
                            startDeviceAuthorization()
                        } label: {
                            Text(busy ? "正在获取授权码…" : "获取授权码")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(Brand.onAccentControl)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 50)
                                .background(Brand.accentControl, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        }
                        .buttonStyle(.momRowPress)
                        .disabled(busy)
                    }
                }
            }
        }
    }

    private func startDeviceAuthorization() {
        busy = true
        errorMessage = ""
        deviceStatus = "正在向 PikPak 申请授权码…"
        Task {
            do {
                let client = PikPakClient(session: nil, deviceId: PikPakDeviceIdentity.current())
                let auth = try await client.beginDeviceAuthorization(platform: "MOM")
                deviceClient = client
                deviceAuth = auth
                busy = false
                deviceStatus = "等待浏览器确认…"
                pollDeviceAuthorization(auth, client: client)
            } catch {
                busy = false
                deviceStatus = ""
                errorMessage = error.localizedDescription
            }
        }
    }

    private func pollDeviceAuthorization(_ auth: PikPakDeviceAuthorization, client: PikPakClient) {
        stopDevicePolling()
        devicePollTask = Task {
            var interval = auth.intervalSeconds
            while !Task.isCancelled {
                if Date().timeIntervalSince1970 >= auth.expiresAt {
                    deviceStatus = "授权码已过期，请重新获取"
                    return
                }
                do {
                    let result = try await client.pollDeviceAuthorization(auth)
                    switch result {
                    case .pending:
                        break
                    case .slowDown(let next):
                        interval = next
                    case .authorized(let session):
                        await MainActor.run {
                            _ = store.adopt(session: session, client: client, fallbackUsername: session.username)
                            statusMessage = "登录成功"
                            deviceStatus = "浏览器已确认，登录成功"
                            onComplete?()
                        }
                        return
                    }
                } catch {
                    await MainActor.run {
                        deviceStatus = ""
                        errorMessage = error.localizedDescription
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(max(2, interval) * 1_000_000_000))
            }
        }
    }

    private func stopDevicePolling() {
        devicePollTask?.cancel()
        devicePollTask = nil
    }

    // MARK: 已登录账号

    private var loggedInPanel: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("已登录账号")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(TextColor.secondary)
                .padding(.horizontal, Space.xs)
            GlassCard(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(store.loggedInAccounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 { Divider().padding(.leading, Space.md) }
                        Button {
                            store.activeAccountID = account.id
                            statusMessage = "已切换到 \(account.displayName)"
                        } label: {
                            HStack(spacing: Space.sm) {
                                Image(systemName: "person.crop.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Brand.accentText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(account.maskedAccount)
                                        .font(.caption)
                                        .foregroundStyle(TextColor.secondary)
                                }
                                Spacer(minLength: 0)
                                if store.activeAccountID == account.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Brand.accentText)
                                }
                            }
                            .padding(.horizontal, Space.md)
                            .padding(.vertical, Space.sm)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
            }
        }
        .padding(.top, Space.sm)
    }
}