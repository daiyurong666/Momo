import SwiftUI
import MOMDesign

/// 独立「过门能力」模块页：集中管理 Cloudflare 浏览器通道、自动点击 Turnstile、
/// 统一真实 Safari UA / 干净 WebKit 指纹与 12 小时凭据复用。
public struct GateCenterView: View {
    @ObservedObject private var bypass = MOMCloudflareBypass.shared
    @ObservedObject private var vault = MOMGateCredentialVault.shared

    @State private var verifyingHost: HostTarget?
    @State private var showClearAllConfirm = false

    private let hosts: [HostTarget] = [
        HostTarget(host: "javranking.cc", title: "JavRanking", detail: "榜单 / 详情浏览器源"),
        HostTarget(host: "javplaypro.cc", title: "JavPlayPro", detail: "JavRanking 播放资源站"),
        HostTarget(host: "www.javday.one", title: "JavDay", detail: "javday.app 主站不可达时自动回退的直连镜像"),
        HostTarget(host: "jable.tv", title: "Jable", detail: "订阅 / 广场 / JAV 播放源"),
        HostTarget(host: "javlibrary.com", title: "JavLibrary", detail: "兼容站点"),
    ]

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    capabilityCard
                    sectionTitle("站点过门")
                    VStack(spacing: Space.sm) {
                        ForEach(hosts) { target in
                            hostCard(target)
                        }
                    }
                    sectionTitle("刮削源 · 共 \(MOMScrapeSourceCatalog.all.count) 个")
                    ForEach(MOMScrapeSourceCategory.allCases) { category in
                        scrapeCategorySection(category)
                    }
                    clearAllRow
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxl)
            }
        }
        .navigationTitle("过门能力")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .onAppear {
            MOMRuntimeLog.log("[Gate] 从设置打开过门能力页")
        }
        .sheet(item: $verifyingHost) { target in
            MOMGatePassView(
                host: target.host,
                initialURL: URL(string: target.initialURLString ?? "https://\(target.host)/")
            ) {
                Task { await retryAfterPass(host: target.host) }
            }
        }
        .alert("清除全部过门凭据？", isPresented: $showClearAllConfirm) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                vault.clearAll()
                let hostList = Set(hosts.map(\.host) + MOMScrapeSourceCatalog.all.map(\.host))
                for host in hostList {
                    bypass.dropSession(host: host)
                    bypass.setStatus(MOMGateStatus(host: host, state: .idle, message: "尚未过门"))
                }
            }
        } message: {
            Text("所有站点将需要重新通过浏览器验证。")
        }
    }

    private var capabilityCard: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                capabilityRow("globe", "隐藏 WKWebView 浏览器通道", "真实 WebKit TLS / JS 指纹，主线程会话按 host 复用")
                Divider().background(LineColor.hairline)
                capabilityRow("cursorarrow.click.2", "Turnstile 自动点击", "跨 frame 注入，合成指针/触摸/点击事件，最多 3 次尝试")
                Divider().background(LineColor.hairline)
                capabilityRow("safari", "统一真实 Safari UA", "系统版本 Safari 标识，不携带应用尾巴")
                Divider().background(LineColor.hairline)
                capabilityRow("shield.lefthalf.filled", "干净指纹与 12h 凭据", "默认持久 WKWebsiteDataStore；Cookie + UA 按 host 保存 12 小时")
            }
        }
    }

    private func capabilityRow(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: Space.sm) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(Brand.accentText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(TextColor.secondary)
            .padding(.top, Space.xxs)
    }

    private func hostCard(_ target: HostTarget) -> some View {
        let profile = MOMGateProfile.profile(forHost: target.host)
        let status = bypass.status(forHost: target.host)
        let valid = vault.isValid(host: target.host)
        let hasClearance = vault.hasClearance(host: target.host)
        let remainingMinutes = Int(vault.remainingSeconds(host: target.host) / 60)
        let stateColor: Color = (valid || profile.skipAutomaticPass) ? Brand.accent : Color.orange
        let statusText: String = {
            if profile.skipAutomaticPass { return "直连源 · 未启用自动过门" }
            if valid && hasClearance { return "已过门 · cf_clearance · 剩余 \(remainingMinutes) 分钟" }
            if valid { return "已保存会话 · 剩余 \(remainingMinutes) 分钟" }
            if status.state == .solving { return "正在自动过门…" }
            if status.state == .manual || status.state == .failed { return status.message }
            return "尚未过门 · 可自动或手动验证"
        }()

        return GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .top, spacing: Space.sm) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(target.title)
                            .font(.subheadline.weight(.semibold))
                        Text(target.host)
                            .font(.caption.monospaced())
                            .foregroundStyle(TextColor.secondary)
                        Text(target.detail)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Circle().fill(stateColor).frame(width: 7, height: 7)
                        Text(profile.skipAutomaticPass ? "直连" : (valid ? "已过门" : "待验证"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(stateColor)
                    }
                }
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.xs) {
                    if !profile.skipAutomaticPass {
                        Button {
                            verifyingHost = target
                        } label: {
                            Label(valid ? "重新验证" : "打开验证页", systemImage: "safari")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .background(Brand.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                                .foregroundStyle(Brand.accentText)
                        }
                        .buttonStyle(.momRowPress)
                    }
                    if valid {
                        Button {
                            vault.clear(host: target.host)
                            bypass.dropSession(host: target.host)
                            bypass.setStatus(MOMGateStatus(host: target.host, state: .idle, message: "凭据已清除"))
                        } label: {
                            Label("清除凭据", systemImage: "trash")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func scrapeCategorySection(_ category: MOMScrapeSourceCategory) -> some View {
        let sources = MOMScrapeSourceCatalog.sources(in: category)
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.xs) {
                Image(systemName: category.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                Text(category.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
                Spacer(minLength: 0)
                Text("\(sources.count) 个")
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
            }
            .padding(.top, Space.xxs)
            LazyVStack(spacing: Space.sm) {
                ForEach(sources) { source in
                    scrapeSourceCard(source)
                }
            }
        }
    }

    private func scrapeSourceCard(_ source: MOMScrapeSourceInfo) -> some View {
        let profile = MOMGateProfile.profile(forHost: source.host)
        let status = bypass.status(forHost: source.host)
        let valid = vault.isValid(host: source.host)
        let remainingMinutes = Int(vault.remainingSeconds(host: source.host) / 60)
        let stateColor: Color = source.needsCredential ? .purple : ((valid || profile.skipAutomaticPass) ? Brand.accent : Color.orange)
        let stateLabel: String = {
            if source.needsCredential { return "需 API Key" }
            if profile.skipAutomaticPass { return "直连" }
            if valid { return "已过门" }
            if status.state == .solving { return "过门中" }
            return "需过门"
        }()
        return GlassCard(radius: Radius.row, padding: Space.sm) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.title)
                            .font(.subheadline.weight(.semibold))
                        Text(source.baseURLString)
                            .font(.caption2.monospaced())
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(source.detail)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Circle().fill(stateColor).frame(width: 7, height: 7)
                        Text(stateLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(stateColor)
                    }
                }
                if valid && !source.needsCredential {
                    Text("已保存会话 · 剩余 \(remainingMinutes) 分钟")
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                }
                if !profile.skipAutomaticPass && !source.needsCredential {
                    HStack(spacing: Space.xs) {
                        Button {
                            verifyingHost = HostTarget(host: source.host, title: source.title, detail: source.detail, initialURLString: source.baseURLString)
                        } label: {
                            Label(valid ? "重新验证" : "打开验证页", systemImage: "safari")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(Brand.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                                .foregroundStyle(Brand.accentText)
                        }
                        .buttonStyle(.momRowPress)
                        if valid {
                            Button {
                                vault.clear(host: source.host)
                                bypass.dropSession(host: source.host)
                                bypass.setStatus(MOMGateStatus(host: source.host, state: .idle, message: "凭据已清除"))
                            } label: {
                                Label("清除凭据", systemImage: "trash")
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                            }
                            .buttonStyle(.momRowPress)
                        }
                    }
                }
            }
        }
    }

    private var clearAllRow: some View {
        Button {
            showClearAllConfirm = true
        } label: {
            Text("清除全部站点凭据")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(StateColor.errorText)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(.momRowPress)
        .padding(.top, Space.xs)
    }

    private func retryAfterPass(host: String) async {
        _ = await bypass.ensurePass(host: host)
        bypass.dropSession(host: host)
    }
}

private struct HostTarget: Identifiable {
    let host: String
    let title: String
    let detail: String
    var initialURLString: String? = nil
    var id: String { host + "|" + title }
}
