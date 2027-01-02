import UIKit
import ImageIO

/// 5.1 DVD 封面自动裁切 + 手动裁切规则（逐公式移植 PeachAvatarImageTools / PeachPosterImageView）。
/// 自动规则三开关：
/// 1) 折痕/正封比例取景（1.2 ≤ 宽高比 < 1.65 时找书脊折痕，回退 0.704 比例且需书脊存在）；
/// 2) 宽 DVD 展开图（宽高比 ≥ 1.65）从竖向 51% 切一刀只留右侧 49%，无书脊的横版整图保留；
/// 3) 四边近黑条（某行/列 ≥98% 像素灰度 ≤20，最多裁 18%，至少保留 55%）精确裁除。
/// 手动规则：3:4 取景框，保存到 Documents/Covers/<identifier>.jpg，原封面地址保留可恢复。
public enum PeachCoverCropRules {
    public static let maxNormalizedEdge: CGFloat = 2400
    public static let manualCropMaxHeight: CGFloat = 2400

    // MARK: 自动规则

    private static func wholeRect(_ image: CGImage) -> CGRect {
        CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) * 0.5
    }

    private static func prominence(gradient: [Double], width: Int, column: Int, reach: Int) -> Double {
        let start = max(0, column - reach)
        let end = min(width - 1, column + reach)
        guard end > start else { return 0 }
        var neighbors: [Double] = []
        neighbors.reserveCapacity(end - start)
        for x in start...end where x != column { neighbors.append(gradient[x]) }
        return max(0, gradient[column] - median(neighbors))
    }

    /// 5.1 `+frontCoverRectForImage:usedFold:`：只在 DVD 封套比例 [1.2, 1.65) 内找折痕；命中从折痕向右裁。
    public static func frontCoverRect(for image: UIImage, usedFold: UnsafeMutablePointer<Bool>? = nil) -> CGRect {
        guard let source = image.cgImage else { return .zero }
        let sourceWidth = source.width
        let sourceHeight = source.height
        guard sourceWidth > 0, sourceHeight > 0 else { return .zero }
        let ratio = Double(sourceWidth) / Double(sourceHeight)
        usedFold?.pointee = false
        if ratio < 1.2 || ratio >= 1.65 { return wholeRect(source) }

        let width = min(640, sourceWidth)
        let height = max(3, Int((Double(sourceHeight) * Double(width) / Double(sourceWidth)).rounded()))
        guard width >= 3 else { return wholeRect(source) }
        var gray = [UInt8](repeating: 0, count: width * height)
        let space = CGColorSpaceCreateDeviceGray()
        gray.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        var gradient = [Double](repeating: 0, count: width)
        var seams = [Double](repeating: 0, count: width)
        var peak = 0.0
        func pixel(_ x: Int, _ y: Int) -> Double { Double(gray[y * width + x]) }
        if width > 2, height > 2 {
            for x in 1..<(width - 1) {
                var sum = 0.0
                var crossed = 0
                for y in 1..<(height - 1) {
                    let gx = -pixel(x - 1, y - 1) + pixel(x + 1, y - 1)
                        - 2.0 * pixel(x - 1, y) + 2.0 * pixel(x + 1, y)
                        - pixel(x - 1, y + 1) + pixel(x + 1, y + 1)
                    sum += abs(gx)
                    if abs(pixel(x + 1, y) - pixel(x - 1, y)) > 12.0 { crossed += 1 }
                }
                gradient[x] = sum
                seams[x] = Double(crossed) / Double(max(1, height - 2))
                peak = max(peak, sum)
            }
        }
        guard peak > 0 else { return wholeRect(source) }
        for x in 0..<width { gradient[x] /= peak }

        let low = max(1, Int((Double(width) - 0.76 * Double(height)).rounded()))
        let high = min(width - 2, Int((Double(width) - 0.68 * Double(height)).rounded()))
        var found: Int? = nil
        if low <= high {
            var top = low
            if low + 1 <= high {
                for x in (low + 1)...high where gradient[x] > gradient[top] { top = x }
            }
            let reach = max(1, Int((Double(width) * 0.01).rounded()))
            let prominenceValues = (low...high).map { prominence(gradient: gradient, width: width, column: $0, reach: reach) }
            let maximumProminence = prominenceValues.max() ?? 0
            if gradient[top] >= 0.35 {
                var bestShape = Double.greatestFiniteMagnitude
                var bestCoverage = -1.0
                for x in low...high {
                    let rival = gradient[x] >= gradient[top] * 0.7
                    let prom = prominence(gradient: gradient, width: width, column: x, reach: reach)
                    let sharp = maximumProminence > 0 && prom >= maximumProminence * 0.7 && seams[x] >= 0.6
                    if !rival && !sharp { continue }
                    let shape = abs(Double(width - x) / Double(height) - 0.704)
                    if shape < bestShape - 0.0001 || (abs(shape - bestShape) <= 0.0001 && seams[x] > bestCoverage) {
                        found = x
                        bestShape = shape
                        bestCoverage = seams[x]
                    }
                }
            }
            if let seamFound = found {
                let baseline = median(Array(gradient[low...high]))
                let limit = max(1, Int((Double(width) * 0.01).rounded()))
                var cut = seamFound
                while cut < high && cut - seamFound < limit && gradient[cut + 1] > baseline { cut += 1 }
                if seams[cut] < 0.75, cut + 1 <= high {
                    for x in (cut + 1)...high where seams[x] >= 0.75 && gradient[x] >= gradient[top] * 0.35 {
                        cut = x + 1
                        break
                    }
                }
                found = min(cut, width - 1)
                usedFold?.pointee = true
            }
        }
        if found == nil {
            // 0.52 版式分类：折痕窗口内没有可信书脊时，先看书脊是否存在；无书脊整图保留，有书脊按 0.704 回退。
            let fallbackX = Int((Double(width) - 0.704 * Double(height)).rounded())
            let sourceCut = CGFloat(max(0, min(width - 1, fallbackX))) * CGFloat(sourceWidth) / CGFloat(width)
            if !hasDiscernibleSpine(source, cut: sourceCut, height: CGFloat(sourceHeight)) {
                return wholeRect(source)
            }
            found = fallbackX
        }
        let clamped = max(0, min(width - 1, found ?? 0))
        let sourceX = max(0, min(sourceWidth - 1, Int((Double(clamped) * Double(sourceWidth) / Double(width)).rounded())))
        return CGRect(x: CGFloat(sourceX), y: 0, width: CGFloat(sourceWidth - sourceX), height: CGFloat(sourceHeight))
    }

    /// 5.1 `PeachHasDiscernibleSpine`：折痕左右各取 12px 窄带，平均通道差 > 8 视作有书脊。
    private static func hasDiscernibleSpine(_ image: CGImage, cut: CGFloat, height: CGFloat) -> Bool {
        let width = CGFloat(image.width)
        guard width > 0, height > 0 else { return true }
        let bandW = min(12.0, width)
        let leftX = max(0, cut - bandW)
        let rightX = min(width - bandW, cut)
        let bandRect = CGRect(x: 0, y: height * 0.15, width: bandW, height: height * 0.7)
        guard let left = image.cropping(to: CGRect(x: leftX, y: bandRect.minY, width: bandRect.width, height: bandRect.height)),
              let right = image.cropping(to: CGRect(x: rightX, y: bandRect.minY, width: bandRect.width, height: bandRect.height)) else {
            return true
        }
        func averageChannel(_ cg: CGImage) -> Double {
            let w = 8, h = 24
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let space = CGColorSpaceCreateDeviceRGB()
            px.withUnsafeMutableBytes { raw in
                if let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                       space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) {
                    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
            }
            var sum = 0.0
            for i in 0..<(w * h) {
                sum += Double(px[i * 4]) + Double(px[i * 4 + 1]) + Double(px[i * 4 + 2])
            }
            return sum / Double(w * h * 3)
        }
        return abs(averageChannel(left) - averageChannel(right)) > 8.0
    }

    public static func cropped(_ image: UIImage, to rect: CGRect, outputSize: CGSize? = nil) -> UIImage? {
        guard let source = image.cgImage, rect.width >= 1, rect.height >= 1 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(source.width), height: CGFloat(source.height))
        let crop = bounds.intersection(rect.integral)
        guard !crop.isNull, crop.width >= 1, crop.height >= 1, let cg = source.cropping(to: crop) else { return nil }
        let target = outputSize ?? crop.size
        guard target.width > 0, target.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIImage(cgImage: cg, scale: 1, orientation: .up).draw(in: CGRect(origin: .zero, size: target))
        }
    }

    public static func frontCoverImage(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let rect = frontCoverRect(for: image)
        if rect.isEmpty || rect.equalTo(wholeRect(cg)) { return image }
        return cropped(image, to: rect, outputSize: rect.size) ?? image
    }

    /// 5.1 `+blackBarsCroppedImageFromImage:`：宽度 ≤160 灰度副本逐行/列检测 ≥98% 像素灰度 ≤20 才算黑边。
    public static func blackBarsCropped(_ image: UIImage) -> UIImage {
        guard let source = image.cgImage else { return image }
        let sourceWidth = source.width, sourceHeight = source.height
        guard sourceWidth >= 24, sourceHeight >= 24 else { return image }
        let sampleWidth = min(160, sourceWidth)
        let sampleHeight = max(1, Int((Double(sourceHeight) * Double(sampleWidth) / Double(sourceWidth)).rounded()))
        var gray = [UInt8](repeating: 0, count: sampleWidth * sampleHeight)
        let space = CGColorSpaceCreateDeviceGray()
        gray.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(data: raw.baseAddress, width: sampleWidth, height: sampleHeight, bitsPerComponent: 8,
                                   bytesPerRow: sampleWidth, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                ctx.draw(source, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))
            }
        }
        let black: UInt8 = 20
        func columnIsBlack(_ x: Int) -> Bool {
            var dark = 0
            for y in 0..<sampleHeight where gray[y * sampleWidth + x] <= black { dark += 1 }
            return Double(dark) >= Double(sampleHeight) * 0.98
        }
        func rowIsBlack(_ y: Int) -> Bool {
            var dark = 0
            let row = y * sampleWidth
            for x in 0..<sampleWidth where gray[row + x] <= black { dark += 1 }
            return Double(dark) >= Double(sampleWidth) * 0.98
        }
        var left = 0, right = sampleWidth - 1, top = 0, bottom = sampleHeight - 1
        let maxSideW = Int(floor(Double(sampleWidth) * 0.18))
        let maxSideH = Int(floor(Double(sampleHeight) * 0.18))
        while left < maxSideW && columnIsBlack(left) { left += 1 }
        while right > sampleWidth - 1 - maxSideW && columnIsBlack(right) { right -= 1 }
        while top < maxSideH && rowIsBlack(top) { top += 1 }
        while bottom > sampleHeight - 1 - maxSideH && rowIsBlack(bottom) { bottom -= 1 }
        if left == 0 && right == sampleWidth - 1 && top == 0 && bottom == sampleHeight - 1 { return image }
        if Double(right - left + 1) < Double(sampleWidth) * 0.55 { return image }
        if Double(bottom - top + 1) < Double(sampleHeight) * 0.55 { return image }
        let scaleX = CGFloat(sourceWidth) / CGFloat(sampleWidth)
        let scaleY = CGFloat(sourceHeight) / CGFloat(sampleHeight)
        var crop = CGRect(x: CGFloat(left) * scaleX, y: CGFloat(top) * scaleY,
                          width: CGFloat(right - left + 1) * scaleX, height: CGFloat(bottom - top + 1) * scaleY)
        crop = crop.integral.intersection(CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight))
        guard crop.width >= 1, crop.height >= 1, let cg = source.cropping(to: crop) else { return image }
        return UIImage(cgImage: cg, scale: image.scale, orientation: image.imageOrientation)
    }

    /// 5.1 `+wideDVDFrontCoverImageFromImage:`：宽高比 ≥1.65 的 DVD 横展开图从 51% 切，只留右侧 49%；无书脊不切。
    public static func wideDVDFrontCover(_ image: UIImage) -> UIImage {
        guard let source = image.cgImage else { return image }
        let width = CGFloat(source.width), height = CGFloat(source.height)
        guard height > 0, width / height >= 1.65 else { return image }
        let cut = (width * 0.51).rounded()
        if !hasDiscernibleSpine(source, cut: cut, height: height) { return image }
        let rect = CGRect(x: cut, y: 0, width: width - cut, height: height)
        return cropped(image, to: rect, outputSize: rect.size) ?? image
    }

    /// 详情页三开关全开（5.1 Layout：displaysFrontCoverOnly / trimsEmbeddedBlackBars / cropsWideDVDCoverToRightHalf）。
    public static func autoCropped(_ image: UIImage, trimBlackBars: Bool = true, wideDVD: Bool = true) -> UIImage {
        var result = image
        if trimBlackBars { result = blackBarsCropped(result) }
        result = frontCoverImage(result)
        if wideDVD { result = wideDVDFrontCover(result) }
        return result
    }

    // MARK: 手动规则（3:4 取景保存 / 恢复）

    public static func cacheDirectory() -> URL {
        let dir = PeachPaths.documentsRoot.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func safeIdentifier(_ identifier: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = identifier.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(scalars)
        return result.isEmpty ? "cover-\(abs(identifier.hashValue))" : result
    }

    public static func coverFileURL(identifier: String) -> URL {
        cacheDirectory().appendingPathComponent(safeIdentifier(identifier) + ".jpg")
    }

    /// 按最长边 2400 归一化并烘焙方向，避免 48MP 原图整张进内存。
    public static func normalizedImage(_ input: UIImage, maxEdge: CGFloat = maxNormalizedEdge) -> UIImage {
        let longest = max(input.size.width, input.size.height)
        let scale = min(1, maxEdge / max(1, longest))
        let size = CGSize(width: max(1, floor(input.size.width * scale)), height: max(1, floor(input.size.height * scale)))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            input.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// ImageIO 缩略图解码，最长边 2400，带 EXIF 方向变换。
    public static func image(from data: Data, maxPixel: Int = 2400) -> UIImage? {
        guard !data.isEmpty else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data).map { normalizedImage($0) }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data).map { normalizedImage($0) }
        }
        return UIImage(cgImage: thumb, scale: 1, orientation: .up)
    }

    public static func saveCoverImage(_ image: UIImage, identifier: String) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.92), !data.isEmpty else { return nil }
        let url = coverFileURL(identifier: identifier)
        do {
            try data.write(to: url, options: .atomic)
            return url.path
        } catch {
            PeachLog("封面写入失败 identifier=\(identifier) error=\(error.localizedDescription)")
            return nil
        }
    }

    public static func removeCoverImage(identifier: String) {
        let url = coverFileURL(identifier: identifier)
        if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
    }
}
