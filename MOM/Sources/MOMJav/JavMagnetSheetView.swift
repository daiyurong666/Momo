import Foundation
import SwiftUI
import Combine
import MOMDesign

// MARK: - 磁力条目（标题从 magnet dn / ed2k 文件名解析）

public struct JavMagnetItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: String
    public let title: String
    public let kindLabel: String
    public let infohash: String?
    /// JavRanking 磁力/ed2k 原始标签（如「LTX 去码」）；详情面板按链接逐条展示同款徽标。
    public let tags: [String]

    public init?(url raw: String, fallbackTitle: String, index: Int, tags: [String] = []) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        self.url = value
        self.tags = tags
        let lower = value.lowercased()
        if lower.hasPrefix("magnet:") {
            let query = Self.magnetQuery(from: value)
            let dn = Self.queryValue("dn", in: query).map(Self.cleanTitle)
            let xt = Self.queryValue("xt", in: query) ?? ""
            let hash = Self.normalizedInfohash(from: xt) ?? Self.normalizedInfohash(from: value)
            let resolvedTitle = (dn?.isEmpty == false ? dn! : "\(fallbackTitle) 磁力 \(index + 1)")
            self.title = resolvedTitle
            self.kindLabel = "磁力"
            self.infohash = hash
            self.id = hash ?? value
        } else if lower.hasPrefix("ed2k://") {
            let parts = value.components(separatedBy: "|")
            let rawName = parts.count > 2 ? parts[2] : ""
            let name = Self.cleanTitle(Self.percentDecoded(rawName))
            self.title = name.isEmpty ? "\(fallbackTitle) ed2k \(index + 1)" : name
            self.kindLabel = "ed2k"
            self.infohash = nil
            self.id = value
        } else {
            return nil
        }
    }

    public static func makeList(from magnets: [String], fallbackTitle: String, tagsByLink: [String: [String]] = [:]) -> [JavMagnetItem] {
        var result: [JavMagnetItem] = []
        var seen = Set<String>()
        for (index, magnet) in magnets.enumerated() {
            let trimmed = magnet.trimmingCharacters(in: .whitespacesAndNewlines)
            let tags = tagsByLink[trimmed] ?? tagsByLink[magnet] ?? []
            guard let item = JavMagnetItem(url: magnet, fallbackTitle: fallbackTitle, index: index, tags: tags) else { continue }
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    private static func magnetQuery(from value: String) -> String {
        guard let question = value.firstIndex(of: "?") else { return "" }
        let query = String(value[value.index(after: question)...])
        if let hash = query.firstIndex(of: "#") { return String(query[..<hash]) }
        return query
    }

    private static func queryValue(_ key: String, in query: String) -> String? {
        for pair in query.split(separator: "&") {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2 else { continue }
            let name = String(pieces[0]).lowercased()
            guard name == key.lowercased() else { continue }
            let raw = String(pieces[1])
            let decoded = percentDecoded(raw)
            if !decoded.isEmpty { return decoded }
        }
        return nil
    }

    private static func percentDecoded(_ raw: String) -> String {
        let replaced = raw.replacingOccurrences(of: "+", with: " ")
        return replaced.removingPercentEncoding ?? replaced
    }

    private static func cleanTitle(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["[javranking.cc]", "javranking.cc"]
        for prefix in prefixes where text.lowercased().hasPrefix(prefix.lowercased()) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func normalizedInfohash(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "urn:(?:btih|btmh):([A-Fa-f0-9]{40}|[A-Za-z2-7]{32}|[A-Fa-f0-9]{64})",
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        let value = ns.substring(with: match.range(at: 1))
        if value.count == 40 {
            return value.lowercased()
        }
        if value.count == 32, let hex = base32ToHex(value) {
            return hex
        }
        return value.lowercased()
    }

    private static func base32ToHex(_ value: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buffer: UInt32 = 0
        var bits = 0
        var bytes: [UInt8] = []
        for character in value.uppercased() {
            guard let index = alphabet.firstIndex(of: character) else { continue }
            buffer = (buffer << 5) | UInt32(index)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        guard bytes.count == 20 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 活跃度模型

public struct JavMagnetActivity: Codable, Hashable, Sendable {
    public let status: String
    public let score: Int
    public let seeders: Int
    public let leechers: Int
    public let completed: Int
    public let respondingTrackers: Int
    public let totalTrackers: Int
    public let checkedAt: Date

    public init(
        status: String,
        score: Int,
        seeders: Int,
        leechers: Int,
        completed: Int,
        respondingTrackers: Int,
        totalTrackers: Int,
        checkedAt: Date = Date()
    ) {
        self.status = status
        self.score = score
        self.seeders = seeders
        self.leechers = leechers
        self.completed = completed
        self.respondingTrackers = respondingTrackers
        self.totalTrackers = totalTrackers
        self.checkedAt = checkedAt
    }

    public var activityLabel: String {
        switch status.lowercased() {
        case "alive":
            if score >= 70 { return "高活跃" }
            if seeders > 0 || leechers > 0 { return "活跃" }
            return "低活跃"
        case "stale":
            return "偏冷"
        case "dead", "no_peers":
            return "无活跃"
        default:
            return "未知"
        }
    }

    public var detailText: String {
        "活跃度 \(score)/100 · 做种 \(seeders) · 下载 \(leechers) · Tracker \(respondingTrackers)/\(totalTrackers)"
    }
}

public enum JavMagnetActivityState: Equatable {
    case idle
    case loading
    case loaded(JavMagnetActivity)
    case failed(String)
}

// MARK: - 活跃度查询（InfoTorrent 公共 Tracker 统计接口）

/// 仅读取公开 Tracker 的做种/下载统计，不下载任何内容；同一 infoHash 5 分钟内复用缓存，
/// 请求失败或受限时明确显示「活跃度未获取」，不伪造数字。
public final class JavMagnetActivityStore: ObservableObject {
    public static let shared = JavMagnetActivityStore()

    @Published public private(set) var states: [String: JavMagnetActivityState] = [:]

    private struct CacheEntry: Codable {
        let activity: JavMagnetActivity
        let fetchedAt: Date
    }

    private let endpoint = URL(string: "https://infotorrent.wikizell.com/api/check")!
    private let apiKey = "it_bb7703286817_tUOyAIPHRLM_Jb5G7ELygRZd1ujycgk-"
    private let cacheKey = "mom.jav.magnet.activity.cache.v1"
    private let cacheTTL: TimeInterval = 300
    private let maxRequestsPerMinute = 9
    private var cache: [String: CacheEntry] = [:]
    private var inFlight = Set<String>()
    private var requestTimes: [Date] = []

    private init() {
        loadCache()
    }

    public func state(for infohash: String) -> JavMagnetActivityState {
        states[infohash.lowercased()] ?? .idle
    }

    public func probeIfNeeded(_ item: JavMagnetItem, force: Bool = false) {
        guard let hash = item.infohash?.lowercased(), !hash.isEmpty else {
            let key = item.id.lowercased()
            if force || states[key] == nil {
                states[key] = .failed(item.kindLabel == "ed2k" ? "ed2k 无磁力哈希" : "缺少 infoHash")
            }
            return
        }
        if inFlight.contains(hash) { return }
        if !force, let entry = cache[hash], Date().timeIntervalSince(entry.fetchedAt) < cacheTTL {
            states[hash] = .loaded(entry.activity)
            return
        }
        let now = Date()
        requestTimes.removeAll { now.timeIntervalSince($0) >= 60 }
        guard requestTimes.count < maxRequestsPerMinute else {
            states[hash] = .failed("查询过于频繁，点击重试")
            return
        }
        requestTimes.append(now)
        inFlight.insert(hash)
        states[hash] = .loading
        let magnetURL = item.url
        let requestEndpoint = endpoint
        let requestAPIKey = apiKey
        Task { @MainActor [weak self] in
            let result = await Self.fetchActivity(
                magnetURL: magnetURL,
                hash: hash,
                endpoint: requestEndpoint,
                apiKey: requestAPIKey
            )
            guard let self else { return }
            self.inFlight.remove(hash)
            switch result {
            case .success(let activity):
                self.cache[hash] = CacheEntry(activity: activity, fetchedAt: activity.checkedAt)
                self.saveCache()
                self.states[hash] = .loaded(activity)
                MOMRuntimeLog.log("[Jav磁力] 活跃度成功 hash=\(hash.prefix(8)) status=\(activity.status) score=\(activity.score) seeders=\(activity.seeders) leechers=\(activity.leechers) trackers=\(activity.respondingTrackers)/\(activity.totalTrackers)")
            case .failure(let error):
                self.states[hash] = .failed(error.message)
                MOMRuntimeLog.log("[Jav磁力] 活跃度失败 hash=\(hash.prefix(8)) error=\(error.message)")
            }
        }
    }

    private static func fetchActivity(
        magnetURL: String,
        hash: String,
        endpoint: URL,
        apiKey: String
    ) async -> Result<JavMagnetActivity, ActivityFetchError> {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let payload = ["magnet": magnetURL]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return .failure(ActivityFetchError(message: "请求构造失败"))
        }
        request.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(ActivityFetchError(message: "无 HTTP 响应"))
            }
            if http.statusCode == 429 {
                return .failure(ActivityFetchError(message: "接口限流，稍后重试"))
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(ActivityFetchError(message: "HTTP \(http.statusCode)"))
            }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(ActivityFetchError(message: "返回格式异常"))
            }
            guard let status = object["status"] as? String, !status.isEmpty else {
                return .failure(ActivityFetchError(message: "缺少活跃状态"))
            }
            let activity = JavMagnetActivity(
                status: status,
                score: intValue(object["score"]),
                seeders: intValue(object["seeders"]),
                leechers: intValue(object["leechers"]),
                completed: intValue(object["completed"]),
                respondingTrackers: intValue(object["respondingTrackers"]),
                totalTrackers: intValue(object["totalTrackers"]),
                checkedAt: Date()
            )
            _ = hash
            return .success(activity)
        } catch {
            return .failure(ActivityFetchError(message: error.localizedDescription))
        }
    }

    private static func intValue(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let string = value as? String { return Int(string) ?? 0 }
        return 0
    }

    private func loadCache() {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else { return }
        cache = decoded
    }

    private func saveCache() {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
    }
}

private struct ActivityFetchError: Error {
    let message: String
}

// MARK: - 磁力半屏面板

/// 磁力半屏面板：展示磁力标题、活跃度（真实 Tracker 统计）、链接与逐条复制。
struct JavMagnetSheet: View {
    let magnets: [String]
    let fallbackTitle: String
    var magnetTags: [String: [String]] = [:]
    var sheetTitle: String = "磁力资源"
    var emptyMessage: String = "暂无磁力链接"

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var activityStore = JavMagnetActivityStore.shared
    @State private var copiedIndex: Int?
    @State private var expandedMagnets = false

    private var items: [JavMagnetItem] {
        JavMagnetItem.makeList(from: magnets, fallbackTitle: fallbackTitle, tagsByLink: magnetTags)
    }

    /// 默认最多展示 2 条；超过 2 条时由底部按钮展开全部或收起，115 云播选链仍使用完整 magnets。
    private var visibleItems: [(offset: Int, element: JavMagnetItem)] {
        let indexed = Array(items.enumerated())
        return expandedMagnets ? indexed : Array(indexed.prefix(2))
    }

    var body: some View {
        ZStack {
            JavMagnetSheetBackground()

            VStack(alignment: .leading, spacing: Space.md) {
                HStack(alignment: .center, spacing: Space.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sheetTitle)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(items.isEmpty ? (emptyMessage == "暂无磁力链接" ? "当前详情未解析到磁力资源" : emptyMessage) : "共 \(items.count) 条 · 标题与活跃度来自磁力内容与公开 Tracker")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .momScaledFont(13, weight: .bold)
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .modifier(JavGlassCircle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(JavPressStyle())
                    .accessibilityLabel("关闭磁力面板")
                }

                if items.isEmpty {
                    VStack(spacing: Space.sm) {
                        Image(systemName: "link")
                            .momScaledFont(28, weight: .semibold)
                            .foregroundStyle(TextColor.secondary.opacity(0.7))
                        Text(emptyMessage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TextColor.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: Space.xs) {
                            ForEach(visibleItems, id: \.element.id) { entry in
                                let index = entry.offset
                                let item = entry.element
                                JavMagnetRow(
                                    item: item,
                                    index: index,
                                    copied: copiedIndex == index,
                                    state: activityStore.state(for: item.infohash ?? item.id),
                                    onCopy: {
                                        UIPasteboard.general.string = item.url
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        withAnimation(Motion.toast) {
                                            copiedIndex = index
                                        }
                                    },
                                    onRetry: {
                                        activityStore.probeIfNeeded(item, force: true)
                                    }
                                )
                                .task(id: item.infohash ?? item.id) {
                                    activityStore.probeIfNeeded(item)
                                }
                            }
                            if items.count > 2 {
                                Button {
                                    withAnimation(Motion.standard) { expandedMagnets.toggle() }
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(expandedMagnets ? "收起" : "展开全部（共 \(items.count) 条）")
                                        Image(systemName: expandedMagnets ? "chevron.up" : "chevron.down")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Brand.accentText)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 40)
                                    .background(
                                        RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                            .fill(Color.primary.opacity(0.05))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(JavPressStyle())
                                .accessibilityLabel(expandedMagnets ? "收起磁力链接" : "展开全部 \(items.count) 条磁力链接")
                            }
                        }
                        .padding(.bottom, Space.xs)
                    }
                }
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, Space.md)
            .padding(.bottom, Space.lg)
        }
        .onAppear {
            MOMRuntimeLog.log("[Jav] 打开磁力面板 items=\(items.count) fallback=\(fallbackTitle)")
        }
    }
}

private struct JavMagnetRow: View {
    let item: JavMagnetItem
    let index: Int
    let copied: Bool
    let state: JavMagnetActivityState
    let onCopy: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: Space.xs) {
                Image(systemName: item.kindLabel == "ed2k" ? "doc.on.doc" : "link")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                    .padding(.top, 2)
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Text(item.kindLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .lineLimit(1)
                        ForEach(item.tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.orange)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(Color.orange.opacity(0.55), lineWidth: 0.8)
                                )
                        }
                        if let hash = item.infohash {
                            Text("#\(hash.prefix(8))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                Button(copied ? "已复制" : "复制") {
                    onCopy()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Brand.accentText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 48, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(JavPressStyle())
                .layoutPriority(2)
            }

            activityView
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.url)
                .font(.caption2.monospaced())
                .foregroundStyle(.primary.opacity(0.68))
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .background(
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var activityView: some View {
        switch state {
        case .idle, .loading:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Brand.accentText)
                Text("查询活跃度…")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(TextColor.secondary)
            }
        case .loaded(let activity):
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(activityColor(activity))
                        .frame(width: 6, height: 6)
                    Text("\(activity.activityLabel) · \(activity.score)/100")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(activityColor(activity))
                }
                Text("做种 \(activity.seeders) · 下载 \(activity.leechers) · 完成 \(activity.completed) · Tracker \(activity.respondingTrackers)/\(activity.totalTrackers)")
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .failed(let message):
            Button {
                onRetry()
            } label: {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                    Text("活跃度未获取（\(message)）· 点击重试")
                        .font(.caption2.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(StateColor.warningText)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(JavPressStyle(scale: 0.98))
        }
    }

    private func activityColor(_ activity: JavMagnetActivity) -> Color {
        switch activity.status.lowercased() {
        case "alive":
            return activity.score >= 70 ? Color.green : Color.orange
        case "stale":
            return Color.orange
        case "dead", "no_peers":
            return Color.red
        default:
            return TextColor.secondary
        }
    }

    private var accessibilityText: String {
        var parts = [item.title, item.kindLabel]
        switch state {
        case .idle, .loading:
            parts.append("正在查询活跃度")
        case .loaded(let activity):
            parts.append(activity.activityLabel)
            parts.append(activity.detailText)
        case .failed(let message):
            parts.append("活跃度未获取，\(message)")
        }
        return parts.joined(separator: "，")
    }
}

// MARK: - 磁力面板专属液态玻璃背景

private struct JavMagnetSheetBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            SheetSurfaceBackground()
        } else if #available(iOS 26.0, *) {
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular, in: Rectangle())
                .ignoresSafeArea()
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
        }
    }
}
