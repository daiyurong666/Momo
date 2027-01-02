import Foundation

/// 女优列表头像的纯布局规则：外槽稳定，图片完整适配，圆角随实际显示尺寸变化。
public enum PeachActressAvatarLayout {
    public static let slotWidth: CGFloat = 64
    public static let slotHeight: CGFloat = 72

    public static func fittedSize(
        imageSize: CGSize,
        maxWidth: CGFloat = slotWidth,
        maxHeight: CGFloat = slotHeight
    ) -> CGSize {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0,
              maxWidth.isFinite, maxHeight.isFinite,
              maxWidth > 0, maxHeight > 0 else { return .zero }
        let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    /// 最长 20pt，短边的 22%；对任何比例都严格小于半短边，不会退化成圆形或胶囊。
    public static func cornerRadius(forDisplaySize size: CGSize) -> CGFloat {
        let shortEdge = min(size.width, size.height)
        guard shortEdge.isFinite, shortEdge > 0 else { return 0 }
        return min(20, shortEdge * 0.22)
    }
}
