import SwiftUI

/// 设置 / 任务卡片条目的统一度量：图标 32pt、连续圆角 8pt、卡片行最小高度 56pt。
/// 所有设置类与任务类条目都走这一组常量，避免不同页面各自传 size 导致图标大小、圆角与行高参差。
public enum MOMRowMetrics {
    public static let iconSize: CGFloat = 32
    public static let iconCornerRadius: CGFloat = 8
    public static let cardRowHeight: CGFloat = 56
    public static let taskRowHeight: CGFloat = 62
}

public extension View {
    /// 卡片内统一行高 + 垂直居中，文本再多也不改变其他行高度。
    func momCardRow(minHeight: CGFloat = MOMRowMetrics.cardRowHeight) -> some View {
        self.frame(minHeight: minHeight, alignment: .center)
    }
}

/// 设置 / 任务条目统一通透荧光图标：固定 32pt 连续圆角方块（半径固定 8pt）。
/// 底色不再是厚重实色块，而是 14%–16% 透明度的浅荧光玻璃薄染，让卡片底色自然透出；
/// 边缘用同色系细亮边、外侧用低透明度荧光晕、符号用深浅双档同色系字形（深色模式亮霓虹、浅色模式深饱和），
/// 所有组合字号对比度均 >= 4.4:1，兼顾“通透、淡淡荧光”与可读性。不使用渐变、不逐图标模糊，保持列表滚动性能。
public enum MOMRowIconTone: Equatable {
    case blue, indigo, purple, pink, red, orange, yellow, green, teal, cyan, gray

    /// 主荧光色：用于透明染色、亮边与外发光；统一使用轻盈的粉彩霓虹色。
    var fluorescent: Color {
        switch self {
        case .blue: return Color(hex: 0x66C2FF)
        case .indigo: return Color(hex: 0xACA1FF)
        case .purple: return Color(hex: 0xDB9CFF)
        case .pink: return Color(hex: 0xFF8CC0)
        case .red: return Color(hex: 0xFF8A95)
        case .orange: return Color(hex: 0xFFC178)
        case .yellow: return Color(hex: 0xFFEC85)
        case .green: return Color(hex: 0xB5FF85)
        case .teal: return Color(hex: 0x7AFFE9)
        case .cyan: return Color(hex: 0x85ECFF)
        case .gray: return Color(hex: 0xC5D0DE)
        }
    }

    /// 通透荧光薄染：深色 16%、浅色 14%，只留下淡淡的荧光底，不遮住底层玻璃卡片。
    func translucentFill(for scheme: ColorScheme) -> Color {
        fluorescent.opacity(scheme == .dark ? 0.16 : 0.14)
    }

    /// 同色系柔光：比主色略浓一点，用于极轻的外发光与符号光晕。
    var fluorescentGlow: Color {
        switch self {
        case .blue: return Color(hex: 0x3FAEFF)
        case .indigo: return Color(hex: 0x8C7DFF)
        case .purple: return Color(hex: 0xCB72FF)
        case .pink: return Color(hex: 0xFF5FA6)
        case .red: return Color(hex: 0xFF5F72)
        case .orange: return Color(hex: 0xFFAE4D)
        case .yellow: return Color(hex: 0xFFE24D)
        case .green: return Color(hex: 0x9BFF52)
        case .teal: return Color(hex: 0x45FFE0)
        case .cyan: return Color(hex: 0x4DE2FF)
        case .gray: return Color(hex: 0xA8B8CC)
        }
    }

    /// 字形颜色：深色模式用亮粉彩霓虹，浅色模式用同色系深饱和色，保证在浅玻璃卡上依然清晰。
    func glyph(for scheme: ColorScheme) -> Color {
        guard scheme != .dark else { return fluorescent }
        switch self {
        case .blue: return Color(hex: 0x0057C2)
        case .indigo: return Color(hex: 0x3A26B8)
        case .purple: return Color(hex: 0x6B24B8)
        case .pink: return Color(hex: 0xB0004A)
        case .red: return Color(hex: 0xB3001F)
        case .orange: return Color(hex: 0x9A4E00)
        case .yellow: return Color(hex: 0x7A5E00)
        case .green: return Color(hex: 0x2A7A00)
        case .teal: return Color(hex: 0x00756C)
        case .cyan: return Color(hex: 0x006A96)
        case .gray: return Color(hex: 0x3D4A5C)
        }
    }

    /// 细玻璃亮边：深色更亮、浅色收敛，锁住通透色块的圆角轮廓。
    func glassRim(for scheme: ColorScheme) -> Color {
        fluorescent.opacity(scheme == .dark ? 0.52 : 0.36)
    }

    /// 按 SF Symbol 语义自动配色；新增条目只要沿用常见符号即可自动获得一致的通透荧光圆角图标。
    public static func semantic(for symbol: String) -> MOMRowIconTone {
        let name = symbol.lowercased()
        if name.contains("paintbrush") || name.contains("paintpalette") || name.contains("eyedropper") { return .indigo }
        if name.contains("eye.slash") || name.contains("lock") || name.contains("key") { return .indigo }
        if name.contains("shield") || name.contains("checkmark.seal") || name.contains("lock.shield") { return .green }
        if name.contains("ladybug") || name.contains("exclamationmark") || name.contains("xmark") { return .red }
        if name.contains("heart") || name.contains("play.fill") || name.contains("play.rectangle") || name.contains("film") { return .pink }
        if name.contains("theater") || name.contains("sparkles") || name.contains("wand") || name.contains("captions") || name.contains("quote") { return .purple }
        if name.contains("dice") || name.contains("rectangle.stack") || name.contains("tray") || name.contains("trash") { return .orange }
        if name.contains("chart") || name.contains("viewfinder") || name.contains("scope") || name.contains("waveform") { return .teal }
        if name.contains("cloud") || name.contains("externaldrive") || name.contains("internaldrive") || name.contains("server") || name.contains("network") { return .cyan }
        if name.contains("doc") || name.contains("folder") || name.contains("file") || name.contains("square.and.arrow") || name.contains("arrow.down") || name.contains("arrow.up") { return .blue }
        if name.contains("circle.hexagongrid") || name.contains("photo") || name.contains("sparkle.magnifyingglass") { return .purple }
        if name.contains("speedometer") || name.contains("gauge") || name.contains("timer") || name.contains("clock") { return .orange }
        if name.contains("4k") || name.contains("tv") || name.contains("display") { return .blue }
        if name.contains("info") { return .gray }
        return .blue
    }
}

public struct MOMRowIcon: View {
    public let symbol: String
    public let tone: MOMRowIconTone
    @Environment(\.colorScheme) private var colorScheme

    public init(symbol: String, tone: MOMRowIconTone? = nil) {
        self.symbol = symbol
        self.tone = tone ?? MOMRowIconTone.semantic(for: symbol)
    }

    public var body: some View {
        let size = MOMRowMetrics.iconSize
        let shape = RoundedRectangle(cornerRadius: MOMRowMetrics.iconCornerRadius, style: .continuous)
        let dark = colorScheme == .dark
        let fill = tone.translucentFill(for: colorScheme)
        let glow = tone.fluorescentGlow
        let glyph = tone.glyph(for: colorScheme)
        let rim = tone.glassRim(for: colorScheme)

        ZStack {
            // 通透薄染：底层玻璃卡片颜色自然透出，仅保留淡淡的荧光倾向。
            shape.fill(fill)

            ZStack {
                // 顶部薄玻璃高光：很窄的一条，模拟灯管反光，不盖住符号主体。
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(dark ? 0.14 : 0.38))
                    .frame(width: size * 0.58, height: size * 0.11)
                    .offset(y: -size * 0.34)

                // 底部极淡同色反光：给通透色块一点厚度，避免看起来像平面贴纸。
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(glow.opacity(dark ? 0.16 : 0.08))
                    .frame(width: size * 0.66, height: size * 0.07)
                    .offset(y: size * 0.37)

                Image(systemName: symbol)
                    .momScaledFont(size * 0.46, weight: .semibold, maxScale: 1.1)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(glyph)
                    .shadow(color: glow.opacity(dark ? 0.42 : 0.16), radius: 1.4, x: 0, y: 0)
                    .frame(width: size * 0.58, height: size * 0.58)
            }
            .frame(width: size, height: size)
            .clipShape(shape)
        }
        .frame(width: size, height: size)
        .overlay {
            shape.strokeBorder(rim, lineWidth: 0.8)
        }
        // 外层柔光：深色模式保留一点荧光晕，浅色模式只留极淡色晕，不发脏。
        .shadow(color: glow.opacity(dark ? 0.36 : 0.15), radius: dark ? 6.0 : 4.0, x: 0, y: 0)
        .shadow(color: Color.black.opacity(dark ? 0.16 : 0.06), radius: 2.0, x: 0, y: 1.0)
        .accessibilityHidden(true)
    }
}
