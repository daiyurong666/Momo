import AVFoundation
import CoreMedia
import CoreVideo

/// 视频轨兼容性与画面健康探测（对齐 Peach 服务端的解码能力预检思路）：
/// - `inspect` 在起播前读取视频轨的编码/Profile/分辨率，识别 iOS AVPlayer 不能解码的
///   H.264 High 10 / High 4:2:2 / High 4:4:4、AV1/VP9/MPEG-4 Part 2、杜比视界等编码；
/// - `luminance` 采样解码后的 BGRA 帧，供播放器识别「有声有进度但画面全黑/无帧」。
public enum MOMVideoCompatibility {
    public struct Inspection: Sendable {
        public let codec: String
        public let profile: String
        public let profileIDC: Int?
        public let width: Int
        public let height: Int
        public let unsupportedReason: String?

        public var summary: String {
            "codec=\(codec) profile=\(profile) size=\(width)x\(height) supported=\(unsupportedReason == nil)"
        }
    }

    @available(iOS 16.0, *)
    public static func inspect(asset: AVAsset) async -> Inspection? {
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else { return nil }
            let natural = try await track.load(.naturalSize)
            let descriptions = try await track.load(.formatDescriptions)
            let width = Int(abs(natural.width).rounded())
            let height = Int(abs(natural.height).rounded())
            guard let description = descriptions.first else {
                return Inspection(
                    codec: "unknown", profile: "unknown", profileIDC: nil,
                    width: width, height: height, unsupportedReason: nil
                )
            }
            let code = CMFormatDescriptionGetMediaSubType(description)
            let codec = fourCC(code)
            let lowercaseCodec = codec.lowercased()
            var profile = codec
            var profileIDC: Int?
            var unsupported: String?

            if lowercaseCodec == "avc1" || lowercaseCodec == "avc3" {
                if let parsed = h264Profile(description) {
                    profileIDC = parsed.idc
                    profile = parsed.name
                    if parsed.unsupported {
                        unsupported = "H.264 \(parsed.name)"
                    }
                } else {
                    profile = "H.264"
                }
            } else if lowercaseCodec == "dvh1" || lowercaseCodec == "dvhe" {
                profile = "Dolby Vision"
                unsupported = "Dolby Vision"
            } else if lowercaseCodec == "hvc1" || lowercaseCodec == "hev1" {
                profile = "HEVC"
            } else if lowercaseCodec == "av01" {
                profile = "AV1"
                unsupported = "AV1"
            } else if lowercaseCodec == "vp09" || lowercaseCodec == "vp08" {
                profile = "VP9"
                unsupported = "VP9"
            } else if lowercaseCodec == "mp4v" {
                profile = "MPEG-4 Part 2"
                unsupported = "MPEG-4 Part 2"
            } else if ["ap4h", "ap4x", "apch", "apcn", "apcs", "apco"].contains(lowercaseCodec) {
                profile = "ProRes"
                unsupported = "ProRes"
            } else if lowercaseCodec == "mjpg" {
                profile = "Motion JPEG"
                unsupported = "Motion JPEG"
            }

            return Inspection(
                codec: codec,
                profile: profile,
                profileIDC: profileIDC,
                width: width,
                height: height,
                unsupportedReason: unsupported
            )
        } catch {
            return nil
        }
    }

    /// 返回解码帧的亮度均值与最大值（0...255）；画面全黑时两者都接近 0。
    public static func luminance(_ buffer: CVPixelBuffer) -> (mean: Double, maximum: Int)? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        let lockStatus = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        guard lockStatus == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }

        let stepX = max(1, width / 48)
        let stepY = max(1, height / 48)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        var total = 0.0
        var count = 0
        var maximum = 0
        var y = 0
        while y < height {
            let row = pointer.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                let pixel = row.advanced(by: x * 4)
                let b = Int(pixel[0])
                let g = Int(pixel[1])
                let r = Int(pixel[2])
                let luma = (77 * r + 150 * g + 29 * b) >> 8
                total += Double(luma)
                if luma > maximum { maximum = luma }
                count += 1
                x += stepX
            }
            y += stepY
        }
        guard count > 0 else { return nil }
        return (total / Double(count), maximum)
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff)
        ]
        let text = String(bytes: bytes, encoding: .ascii) ?? ""
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? String(format: "%08X", code) : text
    }

    private static func h264Profile(_ description: CMFormatDescription) -> (idc: Int, name: String, unsupported: Bool)? {
        var parameterSetPointer: UnsafePointer<UInt8>?
        var parameterSetSize = 0
        var parameterSetCount = 0
        var nalUnitHeaderLength: Int32 = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description,
            parameterSetIndex: 0,
            parameterSetPointerOut: &parameterSetPointer,
            parameterSetSizeOut: &parameterSetSize,
            parameterSetCountOut: &parameterSetCount,
            nalUnitHeaderLengthOut: &nalUnitHeaderLength
        )
        guard status == noErr, let parameterSetPointer, parameterSetSize >= 4 else { return nil }
        let bytes = [UInt8](UnsafeBufferPointer(start: parameterSetPointer, count: parameterSetSize))
        var offset = 0
        if bytes.count >= 2, bytes[0] & 0x1f == 7 { offset = 1 }
        guard offset + 2 < bytes.count else { return nil }
        let idc = Int(bytes[offset + 1])
        let name: String
        let unsupported: Bool
        switch idc {
        case 66:
            name = "Baseline"
            unsupported = false
        case 77:
            name = "Main"
            unsupported = false
        case 88:
            name = "Extended"
            unsupported = false
        case 100:
            name = "High"
            unsupported = false
        case 110:
            name = "High 10"
            unsupported = true
        case 122:
            name = "High 4:2:2"
            unsupported = true
        case 244:
            name = "High 4:4:4"
            unsupported = true
        case 44:
            name = "CAVLC 4:4:4"
            unsupported = true
        case 83:
            name = "Scalable Baseline"
            unsupported = true
        case 86:
            name = "Scalable High"
            unsupported = true
        case 118:
            name = "Multiview High"
            unsupported = true
        case 128:
            name = "Stereo High"
            unsupported = true
        case 134, 135:
            name = "MFC High"
            unsupported = true
        case 138, 139:
            name = "Multiview Depth High"
            unsupported = true
        default:
            name = "Profile \(idc)"
            unsupported = idc > 100
        }
        return (idc, name, unsupported)
    }
}