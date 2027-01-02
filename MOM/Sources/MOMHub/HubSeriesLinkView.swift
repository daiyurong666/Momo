import SwiftUI
import MOMDesign

/// 手动关联续作：搜索当前源中的其它作品并保存为同一系列，用于源站未声明 series_id / seasons 的情况。
public struct HubSeriesLinkSheet: View {
    public let subscription: ImportedSubscription
    public let currentItem: HubItem
    public let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = HubSeriesLinkStore.shared
    @State private var query = ""
    @State private var results: [HubItem] = []
    @State private var searching = false
    @State private var errorText: String?
    @State private var siteAccessMessage: String?
    @State private var showSiteAccess = false

    public init(subscription: ImportedSubscription, currentItem: HubItem, onChanged: @escaping () -> Void = {}) {
        self.subscription = subscription
        self.currentItem = currentItem
        self.onChanged = onChanged
    }

    private var group: HubLinkGroup? {
        _ = store.revision
        return store.group(sourceID: subscription.id, itemID: currentItem.id)
    }

    private var linkedIDs: Set<String> {
        Set(group?.members.map(\.itemID) ?? [currentItem.id])
    }

    private var candidates: [HubItem] {
        results.filter { !linkedIDs.contains($0.id) }
    }

    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    currentCard
                    searchCard
                    if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(StateColor.errorText)
                    }
                    if !candidates.isEmpty {
                        resultList
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("关联续作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSiteAccess = true
                    } label: {
                        Image(systemName: "shield.lefthalf.filled")
                    }
                    .accessibilityLabel("站点验证与 Cookie")
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showSiteAccess) {
            HubSiteAccessPanel(subscription: subscription)
        }
    }

    private var currentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已关联的作品")
                .font(.headline)
            if let members = group?.members, members.count > 1 {
                ForEach(members) { member in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.itemID == currentItem.id ? "\(member.title)（当前）" : member.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text("ID: \(member.itemID)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if member.itemID != currentItem.id {
                            Button(role: .destructive) {
                                store.unlink(sourceID: subscription.id, current: currentItem, itemID: member.itemID)
                                onChanged()
                            } label: {
                                Text("解除")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text("尚未关联其他续作。在下方搜索同一源里的其它季或续作并点「关联」。关联只保存在本机，不会修改源站。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("搜索同源作品")
                .font(.headline)
            HStack(spacing: 8) {
                TextField("输入作品标题关键词", text: $query)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                Button {
                    runSearch()
                } label: {
                    if searching {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("搜索")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("搜索结果")
                .font(.headline)
            ForEach(candidates) { candidate in
                HStack(spacing: 10) {
                    Button {
                        store.link(sourceID: subscription.id, current: currentItem, target: candidate)
                        onChanged()
                        results.removeAll { $0.id == candidate.id }
                    } label: {
                        HStack(spacing: 10) {
                            HubRemoteImage(urlString: candidate.cover, referer: "", aspectRatio: 16.0 / 9.0)
                                .frame(width: 92)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(candidate.subtitle.isEmpty ? "ID: \(candidate.id)" : candidate.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Text("关联")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(Brand.accent.opacity(0.12), in: Capsule())
                        }
                    }
                    .buttonStyle(.momRowPress)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func runSearch() {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, !searching else { return }
        searching = true
        errorText = nil
        siteAccessMessage = nil
        Task {
            do {
                let package = try HubStore.shared.decodedPackage(id: subscription.id)
                let runtime = try HubRuntimeManager.shared.runtime(for: package)
                let raw = try await runtime.call("search", input: ["q": keyword, "kind": "video", "page": 1, "size": 20])
                let page = HubValueParser.page(raw, requestedPage: 1, size: 20)
                await MainActor.run {
                    results = page.items.filter { !$0.isPost }
                    searching = false
                    if results.isEmpty { errorText = "没有找到可关联的同源作品" }
                }
            } catch {
                let parsed = HubSiteAccessSignal.parse(error)
                await MainActor.run {
                    searching = false
                    errorText = parsed.message
                    if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                        siteAccessMessage = parsed.message
                    }
                }
            }
        }
    }
}