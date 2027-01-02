import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 正片线路真实清晰度探测：
/// - HLS master：读取 `RESOLUTION=`，取最高清晰度；
/// - HLS media：读取首个分片，解析 MPEG-TS H.264 SPS / MP4 tkhd，换算为 `1080P` / `720P` 等具体标签；
/// - JavPlayPro 容器：JPLP 尾包 → 内嵌 HLS 清单 → 首分片 JPVR → MPEG-TS SPS；
/// - 单文件 MP4：Range 拉取文件头解析 `tkhd`。
/// 探测失败返回 nil，由调用方决定回退标签，绝不编造数字。
public enum JavQualityProbe {
    public struct Dimensions: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public static func label(width: Int, height: Int) -> String {
        guard height > 0 else { return "" }
        if height >= 2160 { return "4K" }
        switch height {
        case 1440: return "1440P"
        case 1080: return "1080P"
        case 720: return "720P"
        case 480: return "480P"
        case 360: return "360P"
        default: return "\(height)P"
        }
    }

    public static func inferredLabel(from text: String) -> String? {
        let upper = text.uppercased()
        if upper.contains("4K") || upper.contains("2160P") { return "4K" }
        for token in ["1440P", "1080P", "720P", "480P", "360P"] where upper.contains(token) {
            return token
        }
        return nil
    }

    /// 探测一条播放线的具体清晰度。`timeout` 为单次请求超时，整体最多约 2×timeout。
    public static func probeStream(
        url: URL,
        kind: String,
        container: String,
        headers: [String: String],
        timeout: TimeInterval = 5
    ) async -> String? {
        let ext = url.pathExtension.lowercased()
        let lowerKind = kind.lowercased()
        let lowerContainer = container.lowercased()
        if lowerContainer == "jplp" || ext == "jplp" || ext == "jpvr" || ext == "png" {
            return await probeContainer(url: url, headers: headers, timeout: timeout)
        }
        if lowerKind == "m3u8" || lowerKind == "hls" || lowerKind == "m3u" || ext == "m3u8" {
            return await probeHLS(url: url, headers: headers, timeout: timeout, allowNestedPlaylist: true)
        }
        if let data = await fetchBytes(url: url, headers: headers, range: "bytes=0-262143", timeout: timeout),
           let dims = resolutionFromMedia(data) {
            return label(width: dims.width, height: dims.height)
        }
        return nil
    }

    // MARK: - 容器 / HLS / 直链

    private static func probeContainer(url: URL, headers: [String: String], timeout: TimeInterval) async -> String? {
        guard let data = await fetchBytes(url: url, headers: headers, range: "bytes=0-262143", timeout: timeout) else {
            return nil
        }
        if let payload = JavContainer.extractPayload(from: data, magic: "JPLP"),
           let text = String(data: payload, encoding: .utf8),
           text.uppercased().contains("#EXTM3U") {
            return await probePlaylistText(text, baseURL: url, headers: headers, timeout: timeout)
        }
        if let payload = JavContainer.extractPayload(from: data, magic: "JPVR"),
           let dims = resolutionFromMedia(payload) {
            return label(width: dims.width, height: dims.height)
        }
        if let dims = resolutionFromMedia(data) {
            return label(width: dims.width, height: dims.height)
        }
        return nil
    }

    private static func probeHLS(
        url: URL,
        headers: [String: String],
        timeout: TimeInterval,
        allowNestedPlaylist: Bool
    ) async -> String? {
        guard let data = await fetchBytes(url: url, headers: headers, range: nil, timeout: timeout),
              let text = String(data: data, encoding: .utf8),
              text.uppercased().contains("#EXTM3U") else {
            return nil
        }
        return await probePlaylistText(text, baseURL: url, headers: headers, timeout: timeout)
    }

    private static func probePlaylistText(
        _ text: String,
        baseURL: URL,
        headers: [String: String],
        timeout: TimeInterval
    ) async -> String? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var firstSegment: String?
        var bestHeight = 0
        for line in lines {
            if line.uppercased().hasPrefix("#EXT-X-STREAM-INF") {
                if let height = resolutionHeight(inAttributeLine: line) {
                    bestHeight = max(bestHeight, height)
                }
            } else if !line.isEmpty, !line.hasPrefix("#"), firstSegment == nil {
                firstSegment = line
            }
        }
        if bestHeight > 0 {
            return label(width: 0, height: bestHeight)
        }
        guard let firstSegment,
              let segmentURL = URL(string: firstSegment, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }
        guard let data = await fetchBytes(url: segmentURL, headers: headers, range: "bytes=0-262143", timeout: timeout) else {
            return nil
        }
        if let payload = JavContainer.extractPayload(from: data, magic: "JPVR"),
           let dims = resolutionFromMedia(payload) {
            return label(width: dims.width, height: dims.height)
        }
        if let dims = resolutionFromMedia(data) {
            return label(width: dims.width, height: dims.height)
        }
        return nil
    }

    private static func resolutionHeight(inAttributeLine line: String) -> Int? {
        guard let range = line.range(of: "RESOLUTION=", options: .caseInsensitive) else { return nil }
        let rest = line[range.upperBound...]
        let token = rest.prefix { $0 != "," && $0 != "\"" && !$0.isWhitespace }
        let parts = token.lowercased().split(separator: "x")
        guard parts.count >= 2, let height = Int(parts[1]), height > 0 else { return nil }
        return height
    }

    private static func fetchBytes(
        url: URL,
        headers: [String: String],
        range: String?,
        timeout: TimeInterval
    ) async -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let defaults: [String: String] = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            "Accept": "*/*"
        ]
        var merged = defaults
        for (key, value) in headers { merged[key] = value }
        for (key, value) in merged { request.setValue(value, forHTTPHeaderField: key) }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode), !data.isEmpty else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - MPEG-TS / MP4 分辨率解析

    static func resolutionFromMedia(_ data: Data) -> Dimensions? {
        let bytes = [UInt8](data)
        // MPEG-TS / Annex B：00 00 01 67 或 00 00 00 01 67
        if bytes.count >= 5 {
            var index = 0
            while index + 4 < bytes.count {
                if bytes[index] == 0, bytes[index + 1] == 0 {
                    let startCodeLength: Int
                    if bytes[index + 2] == 1 {
                        startCodeLength = 3
                    } else if bytes[index + 2] == 0, bytes[index + 3] == 1 {
                        startCodeLength = 4
                    } else {
                        index += 1
                        continue
                    }
                    let nalStart = index + startCodeLength
                    if nalStart < bytes.count, bytes[nalStart] == 0x67 {
                        var end = nalStart + 1
                        while end + 3 < bytes.count {
                            if bytes[end] == 0, bytes[end + 1] == 0,
                               bytes[end + 2] == 1 || (bytes[end + 2] == 0 && bytes[end + 3] == 1) {
                                break
                            }
                            end += 1
                        }
                        let nal = Array(bytes[(nalStart + 1)..<min(end, bytes.count)])
                        if let dims = h264SPSDimensions(nal) { return dims }
                    }
                }
                index += 1
            }
        }
        // MP4 tkhd
        if let dims = tkhdDimensions(bytes) { return dims }
        // MP4 avcC 内嵌 SPS
        if let dims = avcCDimensions(bytes) { return dims }
        return nil
    }

    private static func tkhdDimensions(_ bytes: [UInt8]) -> Dimensions? {
        guard bytes.count > 8 else { return nil }
        let marker: [UInt8] = [0x74, 0x6B, 0x68, 0x64] // tkhd
        var index = 0
        while index + 8 < bytes.count {
            if bytes[index] == marker[0], bytes[index + 1] == marker[1],
               bytes[index + 2] == marker[2], bytes[index + 3] == marker[3] {
                let boxStart = index + 4
                guard boxStart + 4 < bytes.count else { return nil }
                let version = bytes[boxStart]
                var offset = boxStart + 4
                offset += version == 1 ? 32 : 20
                offset += 8 + 2 + 2 + 2 + 2 + 36
                guard offset + 8 <= bytes.count else { return nil }
                let widthFixed = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                    | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
                let heightFixed = UInt32(bytes[offset + 4]) << 24 | UInt32(bytes[offset + 5]) << 16
                    | UInt32(bytes[offset + 6]) << 8 | UInt32(bytes[offset + 7])
                let width = Int(widthFixed >> 16)
                let height = Int(heightFixed >> 16)
                if width > 0, height > 0, width <= 8192, height <= 8192 {
                    return Dimensions(width: width, height: height)
                }
            }
            index += 1
        }
        return nil
    }

    private static func avcCDimensions(_ bytes: [UInt8]) -> Dimensions? {
        let marker: [UInt8] = [0x61, 0x76, 0x63, 0x43] // avcC
        guard bytes.count > 8 else { return nil }
        var index = 0
        while index + 8 < bytes.count {
            if bytes[index] == marker[0], bytes[index + 1] == marker[1],
               bytes[index + 2] == marker[2], bytes[index + 3] == marker[3] {
                let config = index + 4
                guard config + 8 <= bytes.count else { return nil }
                let spsLength = Int(bytes[config + 6]) << 8 | Int(bytes[config + 7])
                let spsStart = config + 8
                guard spsLength > 4, spsStart + spsLength <= bytes.count else { return nil }
                let nal = Array(bytes[(spsStart + 1)..<(spsStart + spsLength)])
                if let dims = h264SPSDimensions(nal) { return dims }
            }
            index += 1
        }
        return nil
    }

    // MARK: - H.264 SPS Exp-Golomb

    private struct BitReader {
        let bytes: [UInt8]
        var bitIndex = 0

        var remaining: Int { bytes.count * 8 - bitIndex }

        mutating func readBit() -> Int {
            guard bitIndex < bytes.count * 8 else { return 0 }
            let value = (Int(bytes[bitIndex / 8]) >> (7 - (bitIndex % 8))) & 1
            bitIndex += 1
            return value
        }

        mutating func readBits(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<max(0, count) { value = (value << 1) | readBit() }
            return value
        }

        mutating func readUE() -> Int {
            var leadingZeros = 0
            while readBit() == 0, leadingZeros < 31 { leadingZeros += 1 }
            guard leadingZeros > 0 else { return 0 }
            let suffix = readBits(leadingZeros)
            return (1 << leadingZeros) - 1 + suffix
        }

        mutating func readSE() -> Int {
            let code = readUE()
            let magnitude = (code + 1) / 2
            return code % 2 == 0 ? -magnitude : magnitude
        }
    }

    private static func strippedEmulationPrevention(_ nal: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(nal.count)
        var zeroCount = 0
        for byte in nal {
            if zeroCount >= 2, byte == 0x03 {
                zeroCount = 0
                continue
            }
            result.append(byte)
            if byte == 0 { zeroCount += 1 } else { zeroCount = 0 }
        }
        return result
    }

    static func h264SPSDimensions(_ rawNAL: [UInt8]) -> Dimensions? {
        let rbsp = strippedEmulationPrevention(rawNAL)
        guard rbsp.count >= 4 else { return nil }
        var reader = BitReader(bytes: rbsp)
        let profileIDC = reader.readBits(8)
        _ = reader.readBits(8) // constraint flags
        _ = reader.readBits(8) // level_idc
        _ = reader.readUE()    // seq_parameter_set_id
        var chromaFormatIDC = 1
        var separateColourPlane = false
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profileIDC) {
            chromaFormatIDC = reader.readUE()
            if chromaFormatIDC == 3 { separateColourPlane = reader.readBit() == 1 }
            _ = reader.readUE() // bit_depth_luma_minus8
            _ = reader.readUE() // bit_depth_chroma_minus8
            _ = reader.readBit() // qpprime_y_zero_transform_bypass_flag
            let scalingMatrixPresent = reader.readBit() == 1
            if scalingMatrixPresent {
                let count = chromaFormatIDC != 3 ? 8 : 12
                for i in 0..<count {
                    let present = reader.readBit() == 1
                    if present {
                        let size = i < 6 ? 16 : 64
                        var lastScale = 8
                        var nextScale = 8
                        for _ in 0..<size {
                            if nextScale != 0 {
                                let delta = reader.readSE()
                                nextScale = (lastScale + delta + 256) % 256
                            }
                            lastScale = nextScale == 0 ? lastScale : nextScale
                        }
                    }
                }
            }
        }
        _ = reader.readUE() // log2_max_frame_num_minus4
        let picOrderCntType = reader.readUE()
        if picOrderCntType == 0 {
            _ = reader.readUE()
        } else if picOrderCntType == 1 {
            _ = reader.readBit()
            _ = reader.readSE()
            _ = reader.readSE()
            let cycle = reader.readUE()
            for _ in 0..<min(cycle, 256) { _ = reader.readSE() }
        }
        _ = reader.readUE() // max_num_ref_frames
        _ = reader.readBit() // gaps_in_frame_num_value_allowed_flag
        let widthMbs = reader.readUE() + 1
        let heightMapUnits = reader.readUE() + 1
        let frameMbsOnly = reader.readBit()
        if frameMbsOnly == 0 { _ = reader.readBit() }
        _ = reader.readBit() // direct_8x8_inference_flag
        var cropLeft = 0
        var cropRight = 0
        var cropTop = 0
        var cropBottom = 0
        if reader.readBit() == 1 {
            cropLeft = reader.readUE()
            cropRight = reader.readUE()
            cropTop = reader.readUE()
            cropBottom = reader.readUE()
        }
        let chromaArrayType = separateColourPlane ? 0 : chromaFormatIDC
        let cropUnitX: Int
        let cropUnitY: Int
        if chromaArrayType == 0 {
            cropUnitX = 1
            cropUnitY = 2 - frameMbsOnly
        } else {
            let subWidthC = chromaFormatIDC == 1 || chromaFormatIDC == 2 ? 2 : 1
            let subHeightC = chromaFormatIDC == 1 ? 2 : 1
            cropUnitX = subWidthC
            cropUnitY = subHeightC * (2 - frameMbsOnly)
        }
        let width = widthMbs * 16 - (cropLeft + cropRight) * cropUnitX
        let height = (2 - frameMbsOnly) * heightMapUnits * 16 - (cropTop + cropBottom) * cropUnitY
        guard width > 0, height > 0, width <= 8192, height <= 8192 else { return nil }
        return Dimensions(width: width, height: height)
    }
}