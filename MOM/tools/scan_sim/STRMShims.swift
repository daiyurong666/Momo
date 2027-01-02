import Foundation

// 扫描模拟器只验证本地扫描与番号入口；云端 .strm 读取由真实 PeachSTRMIndex.swift 提供。
public struct PeachSTRMMapping: Equatable, Hashable, Sendable {
    public var originalDirectoryID: String = ""
    public init(originalDirectoryID: String = "") { self.originalDirectoryID = originalDirectoryID }
    public func satisfies(_ config: PeachArtifactConfig) -> Bool { true }
    public static func safeCode(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
    }
}

public enum PeachSTRMIndexReader {
    public static func fetchMappings(
        entries: [Peach115Entry],
        accountID: String,
        expectedAccountUID: String,
        config: PeachArtifactConfig,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [String: PeachSTRMMapping] {
        progress?(entries.count, entries.count)
        return [:]
    }
}
