import Foundation
import MOMGoSpeed

/// 买瓜「下载视频」能力：
/// 所有下载统一调用 MOMGoSpeed 的 GoSpeed 下载引擎（HTTP Range 4 路并发 / HLS 分片合并 + AES-128 解密），
/// 成片保存到本地 Documents/Downloads（文件 App → 我的 iPhone → MOM → Downloads），不写入系统相册。
public final class BuyGuaVideoDownloader: @unchecked Sendable {
    public static let shared = BuyGuaVideoDownloader()

    public init() {}

    /// 下载并保存，返回本地文件 URL。`progress` 以 0...1 回调，来自主线程。
    @MainActor
    public func download(
        resolved: BuyGuaResolvedVideo,
        title: String,
        itemID: String,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        let headers = BuyGuaService.shared.mediaHeaders()
        let preferred = Self.safeFileName(title: title, fallback: "买瓜-\(itemID)")
        do {
            return try await GoSpeedDownloadCenter.shared.download(
                url: resolved.url,
                headers: headers,
                fileName: preferred,
                tag: "buygua",
                progress: { value in progress(value) }
            )
        } catch {
            throw BuyGuaError.downloadFailed(error.localizedDescription)
        }
    }

    private nonisolated static func safeFileName(title: String, fallback: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        var name = title.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = fallback }
        if name.count > 100 { name = String(name.prefix(100)) }
        return name
    }
}
