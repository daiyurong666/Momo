import Foundation
import AVFoundation
import UIKit
import Combine

public struct PeachRecognitionSource: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var enabled: Bool
    public var note: String
}

/// 识图 / 截帧识别（对齐 5.1 PeachAVScanService + PeachRecognitionStore）：
/// 本地视频抽 4 帧，上传 avscan.cc 解析番号与相似度，记录持久化到识图记录库。
public final class PeachRecognitionService: ObservableObject {
    public static let shared = PeachRecognitionService()

    @Published public private(set) var records: [PeachRecognitionRecord] = []
    public let sources: [PeachRecognitionSource] = [
        PeachRecognitionSource(id: "avscan", name: "AVScan 识图", baseURL: "https://avscan.cc", enabled: true, note: "截帧上传匹配番号"),
    ]

    private let storeURL = PeachPaths.databaseFile("recognition-records.json")

    private init() {
        if let saved = PeachJSON.load([PeachRecognitionRecord].self, from: storeURL) {
            records = saved.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func persist() {
        PeachJSON.save(records, to: storeURL)
    }

    private static func frame(from generator: AVAssetImageGenerator, at time: CMTime) async -> CGImage? {
        await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
                continuation.resume(returning: image)
            }
        }
    }

    public func recognize(record: PeachMediaRecord) async throws -> PeachRecognitionRecord {
        guard record.source == .local, FileManager.default.fileExists(atPath: record.path) else {
            throw PeachError.message("仅支持对本地视频进行截帧识别")
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: record.path))
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        let points: [Double] = [0.12, 0.32, 0.55, 0.78]
        var frameData: Data?
        var framePath = ""
        let directory = PeachPaths.supportRoot.appendingPathComponent("Recognition", isDirectory: true)
        PeachPaths.ensureDirectoryCompat(directory)
        for ratio in points {
            guard duration.isFinite, duration > 0 else { break }
            let time = CMTime(seconds: max(0.1, duration * ratio), preferredTimescale: 600)
            if let cg = await PeachRecognitionService.frame(from: generator, at: time) {
                let image = UIImage(cgImage: cg)
                let longest = max(image.size.width, image.size.height)
                let scale = longest > 1024 ? 1024 / longest : 1
                let target = CGSize(width: round(image.size.width * scale), height: round(image.size.height * scale))
                let renderer = UIGraphicsImageRenderer(size: target)
                let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
                if let jpeg = resized.jpegData(compressionQuality: 0.85), jpeg.count > 100 {
                    frameData = jpeg
                    framePath = directory.appendingPathComponent("\(record.id.prefix(16))-\(Int(ratio * 100)).jpg").path
                    try? jpeg.write(to: URL(fileURLWithPath: framePath), options: .atomic)
                    break
                }
            }
        }
        guard let jpeg = frameData else { throw PeachError.message("截帧不可用，无法上传识图") }
        let result = try await uploadFrame(jpeg)
        let item = PeachRecognitionRecord(
            id: record.id + "-recognized",
            recordID: record.id,
            code: result.code,
            title: "",
            confidence: result.similarity / 100.0,
            framePath: framePath,
            ocrText: result.rawSummary,
            createdAt: Date()
        )
        records.removeAll { $0.id == item.id }
        records.insert(item, at: 0)
        persist()
        return item
    }

    private func uploadFrame(_ jpeg: Data) async throws -> (code: String, similarity: Double, rawSummary: String) {
        let boundary = "PeachBoundary\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"frame.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpeg)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var request = URLRequest(url: URL(string: "https://avscan.cc/search")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 502
        guard status == 200 else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            throw PeachError.network(status, detail ?? (status == 429 ? "请求过于频繁，请稍后再试" : "识图服务返回 HTTP \(status)"))
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]], let top = results.first else {
            throw PeachError.notFound("识图未找到匹配")
        }
        let code = (top["video_code"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let similarity = max(0, min(100, (top["best_similarity"] as? Double) ?? 0))
        var summary = "相似度 \(Int(similarity))%"
        if let frames = top["frames"] as? [[String: Any]], let first = frames.first, let name = first["image_name"] as? String {
            summary += " · \(name)"
        }
        return (code, similarity, summary)
    }

    public func addRecord(_ record: PeachRecognitionRecord) {
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        persist()
    }

    public func remove(id: String) {
        records.removeAll { $0.id == id }
        persist()
    }

    public func record(forRecordID recordID: String) -> PeachRecognitionRecord? {
        records.first { $0.recordID == recordID }
    }
}