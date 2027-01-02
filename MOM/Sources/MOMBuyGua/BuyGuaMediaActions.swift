import SwiftUI
import UIKit
import Foundation
import MOMGoSpeed

public enum BuyGuaDownloadError: LocalizedError {
    case invalidURL
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "图片地址无效"
        case .failed(let message): return message
        }
    }
}

/// 买瓜图片下载：统一调用 GoSpeed 下载到本地 Documents/Downloads，不写入系统相册。
/// 买瓜站点图片为 AES-128-CBC 加密 JPEG，下载完成后用站点密钥原地解密为可直接查看的图片文件。
@MainActor
public enum BuyGuaImageDownloader {
    @discardableResult
    public static func download(urlString: String, preferredName: String? = nil) async throws -> URL {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw BuyGuaDownloadError.invalidURL
        }
        let headers = BuyGuaService.shared.mediaHeaders()
        let rawName = preferredName ?? url.lastPathComponent.removingPercentEncoding ?? ""
        let base = rawName.isEmpty ? "BuyGua-\(Int(Date().timeIntervalSince1970))" : rawName
        let ns = base as NSString
        let fileName = ns.pathExtension.isEmpty ? "\(base).jpg" : base
        let destination: URL
        do {
            destination = try await GoSpeedDownloadCenter.shared.download(
                url: url,
                headers: headers,
                fileName: fileName,
                tag: "buygua-image"
            )
        } catch {
            throw BuyGuaDownloadError.failed(error.localizedDescription)
        }
        // GoSpeed 已把原始响应写入 Downloads；这里仅做站点图片格式解密，不改变下载链路与保存位置。
        if let raw = try? Data(contentsOf: destination),
           let plain = BuyGuaCrypto.decryptedImageData(raw),
           !plain.isEmpty, plain != raw {
            try? plain.write(to: destination, options: .atomic)
        }
        return destination
    }
}

/// 5.1 分享面板（图片 / 链接）。
public struct BuyGuaShareSheet: UIViewControllerRepresentable {
    public let items: [Any]

    public init(items: [Any]) {
        self.items = items
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    public func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

public struct BuyGuaSharePayload: Identifiable {
    public let id = UUID()
    public let items: [Any]

    public init(items: [Any]) {
        self.items = items
    }
}
