import Foundation
import Combine
import MOMSecurity

// MARK: - 观看进度

public struct HubWatchRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var sourceID: String
    public var seriesID: String?
    public var season: Int?
    public var itemID: String
    public var itemTitle: String
    public var seasonTitle: String
    public var episode: Int
    public var position: Double
    public var finished: Bool
    public var updatedAt: Date

    public init(
        id: String, sourceID: String, seriesID: String? = nil, season: Int? = nil,
        itemID: String, itemTitle: String, seasonTitle: String = "",
        episode: Int, position: Double, finished: Bool = false, updatedAt: Date = Date()
    ) {
        self.id = id
        self.sourceID = sourceID
        self.seriesID = seriesID
        self.season = season
        self.itemID = itemID
        self.itemTitle = itemTitle
        self.seasonTitle = seasonTitle
        self.episode = episode
        self.position = position
        self.finished = finished
        self.updatedAt = updatedAt
    }
}

/// Hub 观看进度：按「源 + 系列 + 季」持久化，各季独立续播；无系列信息时退化为按条目独立保存。
@MainActor
public final class HubWatchStore: ObservableObject {
    public static let shared = HubWatchStore()

    @Published public private(set) var revision = 0
    private var records: [String: HubWatchRecord] = [:]
    private let fileURL: URL
    private var pendingPersist: DispatchWorkItem?
    private var lastPersistAt = Date.distantPast

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("MOMHub", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("watch_progress.json")
        if let raw = try? Data(contentsOf: fileURL) {
            if MOMAtRestVault.isSealed(raw) {
                if let data = try? MOMAtRestVault.open(raw),
                   let decoded = try? JSONDecoder().decode([String: HubWatchRecord].self, from: data) {
                    records = decoded
                }
            } else {
                if let decoded = try? JSONDecoder().decode([String: HubWatchRecord].self, from: raw) {
                    records = decoded
                }
                if let sealed = try? MOMAtRestVault.seal(raw) {
                    try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
                }
            }
        }
    }

    public static func identityKey(sourceID: String, item: HubItem, seasonOverride: Int? = nil) -> String {
        if let series = item.seriesID, !series.isEmpty {
            if let season = seasonOverride ?? item.season, season > 0 {
                return "\(sourceID)|series:\(series)|s\(season)"
            }
            return "\(sourceID)|series:\(series)|item:\(item.id)"
        }
        if let season = seasonOverride ?? item.season, season > 0 {
            return "\(sourceID)|item:\(item.id)|s\(season)"
        }
        return "\(sourceID)|item:\(item.id)"
    }

    public func record(sourceID: String, item: HubItem, seasonTitle: String = "") -> HubWatchRecord? {
        records[Self.identityKey(sourceID: sourceID, item: item)]
    }

    public func resume(sourceID: String, item: HubItem) -> (episode: Int, position: Double)? {
        guard let record = record(sourceID: sourceID, item: item), !record.finished, record.position >= 3 else { return nil }
        return (max(record.episode, 1), max(record.position, 0))
    }

    public func lastEpisode(sourceID: String, item: HubItem) -> Int? {
        record(sourceID: sourceID, item: item)?.episode
    }

    public func isFinished(sourceID: String, item: HubItem) -> Bool {
        record(sourceID: sourceID, item: item)?.finished == true
    }

    public func update(
        sourceID: String, item: HubItem, seasonTitle: String = "",
        episode: Int, position: Double, finished: Bool = false
    ) {
        let key = Self.identityKey(sourceID: sourceID, item: item)
        let cleanPosition = position.isFinite && position > 0 ? position : 0
        let previous = records[key]
        // 同一集暂停后重播时进度可能短暂回退到 0，不允许把有效续播点覆盖掉；
        // 只有明确看完、切换集数或真实拖动到新位置才更新。
        if !finished, let previous, previous.episode == episode, previous.position > 8, cleanPosition < 1 {
            return
        }
        let record = HubWatchRecord(
            id: key, sourceID: sourceID, seriesID: item.seriesID, season: item.season,
            itemID: item.id, itemTitle: item.title, seasonTitle: seasonTitle,
            episode: max(episode, 1), position: finished ? 0 : cleanPosition,
            finished: finished, updatedAt: Date()
        )
        records[key] = record
        let force = finished || previous == nil || previous?.episode != episode
        schedulePersist(force: force)
    }

    public func markFinished(sourceID: String, item: HubItem, seasonTitle: String = "", episode: Int) {
        update(sourceID: sourceID, item: item, seasonTitle: seasonTitle, episode: episode, position: 0, finished: true)
    }

    public func remove(sourceID: String, item: HubItem) {
        records.removeValue(forKey: Self.identityKey(sourceID: sourceID, item: item))
        persistNow()
    }

    /// 条目被更新/删除时清理残留进度。
    public func removeAll(sourceID: String) {
        records = records.filter { $0.value.sourceID != sourceID }
        persistNow()
    }

    /// 播放进度每秒回调一次，磁盘写入做 4 秒节流；切集、看完、进度回退等关键点立即落盘。
    private func schedulePersist(force: Bool) {
        if force || Date().timeIntervalSince(lastPersistAt) >= 5 {
            persistNow()
            return
        }
        guard pendingPersist == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.persistNow() }
        }
        pendingPersist = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func persistNow() {
        pendingPersist?.cancel()
        pendingPersist = nil
        lastPersistAt = Date()
        if let data = try? JSONEncoder().encode(records),
           let sealed = try? MOMAtRestVault.seal(data) {
            try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
        }
        revision &+= 1
    }
}

// MARK: - 手动关联续作

public struct HubLinkedSeason: Codable, Identifiable, Hashable, Sendable {
    public var id: String { itemID }
    public var itemID: String
    public var title: String
    public var cover: String
    public var season: Int?
    public var addedAt: Date

    public init(itemID: String, title: String, cover: String = "", season: Int? = nil, addedAt: Date = Date()) {
        self.itemID = itemID
        self.title = title
        self.cover = cover
        self.season = season
        self.addedAt = addedAt
    }

    public init(item: HubItem) {
        self.init(itemID: item.id, title: item.title, cover: item.cover, season: item.season)
    }

    public var hubItem: HubItem {
        HubItem(
            id: itemID, title: title, cover: cover, tags: [],
            episodeCount: 1, cateName: "", subtitle: "", kind: "video",
            seriesID: nil, season: season, author: ""
        )
    }
}

public struct HubLinkGroup: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var sourceID: String
    public var members: [HubLinkedSeason]
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, sourceID: String, members: [HubLinkedSeason], updatedAt: Date = Date()) {
        self.id = id
        self.sourceID = sourceID
        self.members = members
        self.updatedAt = updatedAt
    }
}

/// 手动关联续作：仅在本机保存，不改变源站数据。用于没有声明 series_id/seasons 的同源剧集。
@MainActor
public final class HubSeriesLinkStore: ObservableObject {
    public static let shared = HubSeriesLinkStore()

    @Published public private(set) var revision = 0
    private var groups: [HubLinkGroup] = []
    private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("MOMHub", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("series_links.json")
        if let raw = try? Data(contentsOf: fileURL) {
            if MOMAtRestVault.isSealed(raw) {
                if let data = try? MOMAtRestVault.open(raw),
                   let decoded = try? JSONDecoder().decode([HubLinkGroup].self, from: data) {
                    groups = decoded
                }
            } else {
                if let decoded = try? JSONDecoder().decode([HubLinkGroup].self, from: raw) {
                    groups = decoded
                }
                if let sealed = try? MOMAtRestVault.seal(raw) {
                    try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
                }
            }
        }
    }

    public func group(sourceID: String, itemID: String) -> HubLinkGroup? {
        groups.first { $0.sourceID == sourceID && $0.members.contains(where: { $0.itemID == itemID }) }
    }

    public func members(sourceID: String, itemID: String) -> [HubLinkedSeason] {
        group(sourceID: sourceID, itemID: itemID)?.members ?? []
    }

    /// 把另一个条目关联到当前条目所在分组；已有分组则追加，没有则新建。
    @discardableResult
    public func link(sourceID: String, current: HubItem, target: HubItem) -> HubLinkGroup {
        guard target.id != current.id else { return ensureGroup(sourceID: sourceID, current: current) }
        var group = ensureGroup(sourceID: sourceID, current: current)
        if !group.members.contains(where: { $0.itemID == target.id }) {
            group.members.append(HubLinkedSeason(item: target))
        }
        group.updatedAt = Date()
        save(group)
        return group
    }

    public func unlink(sourceID: String, current: HubItem, itemID: String) {
        guard var group = group(sourceID: sourceID, itemID: current.id) ?? group(sourceID: sourceID, itemID: itemID) else { return }
        group.members.removeAll { $0.itemID == itemID }
        if group.members.count < 2 {
            groups.removeAll { $0.id == group.id }
        } else if let index = groups.firstIndex(where: { $0.id == group.id }) {
            group.updatedAt = Date()
            groups[index] = group
        }
        persist()
    }

    public func reset(sourceID: String, itemID: String) {
        guard let group = group(sourceID: sourceID, itemID: itemID) else { return }
        groups.removeAll { $0.id == group.id }
        persist()
    }

    private func ensureGroup(sourceID: String, current: HubItem) -> HubLinkGroup {
        if let existing = group(sourceID: sourceID, itemID: current.id) { return existing }
        let group = HubLinkGroup(sourceID: sourceID, members: [HubLinkedSeason(item: current)])
        groups.append(group)
        persist()
        return group
    }

    private func save(_ group: HubLinkGroup) {
        if let index = groups.firstIndex(where: { $0.id == group.id }) {
            groups[index] = group
        } else {
            groups.append(group)
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(groups),
           let sealed = try? MOMAtRestVault.seal(data) {
            try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
        }
        revision &+= 1
    }
}