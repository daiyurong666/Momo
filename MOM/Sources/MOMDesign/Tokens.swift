import SwiftUI
import UIKit

// MARK: - 颜色令牌（规范 4.1 表7）
public enum Brand {
    /// 强调底色 / 渐变 / 选中高亮：每次冷启动从 Apple Fitness 活动圆环红、绿两色中选一个。
    public static let accent = AppAccent.current.accent
    public static let accentDeep = AppAccent.current.deepColor
    /// 系统 `.borderedProminent` 等默认承载白字的控件底色：深一档，白字对比度 >= 4.5。
    public static let accentControl = AppAccent.current.controlColor
    /// 正文 / 标签 / 按钮文字统一回归系统默认语义前景（Color.primary），不参与冷启动随机色。
    public static let accentText = Color.primary
    /// 始终位于暗色蒙版/照片上的高亮强调色（不随应用明暗主题变深）。
    public static let accentHighlight = Color(hex: 0xFF7A9A)
    /// 强调亮底上的前景色：健身红 / 健身绿均使用高对比纯黑，避免白字在亮绿/亮红上失真。
    public static let onAccent = AppAccent.current.onAccent
    /// 深一档冷启动强调底（Brand.accentControl）上的高对比前景：纯白，红/绿两色对比度均 >= 4.5:1。
    public static let onAccentControl = Color.white
    /// 仅用于系统底栏选中项（图标 + 标题）的冷启动着色：
    /// 深色模式使用 Apple Fitness 活动圆环官方红 / 绿，浅色模式自动换用同色系深一档色值保证可读性。
    /// 只进入 UITabBar.tintColor，不接入全局 `.tint`，不会改变内容区文字、链接、普通按钮的默认系统颜色。
    public static let tabBarTint = AppAccent.current.tabBarTintColor
}

// MARK: - 冷启动随机强调色调色板（Apple Fitness 活动圆环红 / 绿；文字颜色不随机）
/// 色值取自 Apple HIG Activity Rings：
/// - Move（活动/健身红）：RGB(250, 17, 79) = #FA114F
/// - Exercise（锻炼/健身绿）：RGB(166, 255, 0) = #A6FF00
/// 两色仅用于冷启动强调底色、动态背景、选中高亮、进度装饰与底栏选中项；
/// 正文与普通按钮文字仍使用系统默认语义前景，不随随机色变化。
public enum AccentPalette: String, CaseIterable, Identifiable {
    case fitnessRed
    case fitnessGreen

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fitnessRed: return "健身红"
        case .fitnessGreen: return "健身绿"
        }
    }

    /// Apple Fitness 活动圆环官方颜色：红 #FA114F / 绿 #A6FF00。
    public var color: Color {
        switch self {
        case .fitnessRed: return Color(hex: 0xFA114F)
        case .fitnessGreen: return Color(hex: 0xA6FF00)
        }
    }

    /// 深一档：拖尾渐变 / 按压态；仍分别保持健身红与健身绿的色相。
    public var deepColor: Color {
        switch self {
        case .fitnessRed: return Color(hex: 0xC70A3C)
        case .fitnessGreen: return Color(hex: 0x5E9E00)
        }
    }

    /// 系统 `.borderedProminent` 等高对比控件底色：白字对比度 >= 4.5:1。
    public var controlColor: Color {
        switch self {
        case .fitnessRed: return Color(hex: 0xC70A3C)
        case .fitnessGreen: return Color(hex: 0x0E6B3D)
        }
    }

    /// 系统底栏选中项的动态 UIKit 色值：
    /// 深色玻璃底用官方亮色，浅色玻璃底用同色系深色（controlColor），保证深浅两档的选择态与文字可读。
    public var tabBarTintColor: UIColor {
        UIColor { traits in
            switch self {
            case .fitnessRed:
                return UIColor(hex: traits.userInterfaceStyle == .dark ? 0xFA114F : 0xC70A3C)
            case .fitnessGreen:
                return UIColor(hex: traits.userInterfaceStyle == .dark ? 0xA6FF00 : 0x0E6B3D)
            }
        }
    }

    /// 运动圆环红/绿均为高明度亮色：高对比前景固定为深色（纯黑）。
    public var onAccent: Color { .black }

    /// 所有主色均为亮底，不配白字。
    public var prefersLightForeground: Bool { false }

    /// 双色动态背景副色：与冷启动主色拉开色相和明暗，保证画面里能清楚分辨主色与对比色块。
    /// - 健身红 → 电光青蓝（冷暖、互补色对比）
    /// - 健身绿 → 紫罗兰（色相接近互补，明暗差异明显）
    public var secondaryColor: Color {
        switch self {
        case .fitnessRed: return Color(hex: 0x00C2FF)
        case .fitnessGreen: return Color(hex: 0x6C4DFF)
        }
    }

    /// 副色深一档：浅色模式与画布融合时保持副色饱和度和对比度。
    public var secondaryDeepColor: Color {
        switch self {
        case .fitnessRed: return Color(hex: 0x0090C8)
        case .fitnessGreen: return Color(hex: 0x4A2ED1)
        }
    }

    /// 主色与纯白的 WCAG 对比度（用于文档 / 门禁参考）。
    public var whiteContrastRatio: Double {
        Self.contrastRatio(Self.rgbComponents(for: colorHex), (1, 1, 1))
    }

    /// 主色与纯黑的 WCAG 对比度。
    public var blackContrastRatio: Double {
        Self.contrastRatio(Self.rgbComponents(for: colorHex), (0, 0, 0))
    }

    /// 当前 `onAccent` 前景与主色的 WCAG 对比度（用于门禁校验 >= 4.5）。
    public var onAccentContrastRatio: Double {
        let foreground: (Double, Double, Double) = prefersLightForeground ? (1, 1, 1) : (0, 0, 0)
        return Self.contrastRatio(Self.rgbComponents(for: colorHex), foreground)
    }

    private var colorHex: UInt32 {
        switch self {
        case .fitnessRed: return 0xFA114F
        case .fitnessGreen: return 0xA6FF00
        }
    }

    private static func rgbComponents(for hex: UInt32) -> (Double, Double, Double) {
        return (
            Double((hex >> 16) & 0xFF) / 255.0,
            Double((hex >> 8) & 0xFF) / 255.0,
            Double(hex & 0xFF) / 255.0
        )
    }

    private static func contrastRatio(_ lhs: (Double, Double, Double), _ rhs: (Double, Double, Double)) -> Double {
        func channel(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func luminance(_ rgb: (Double, Double, Double)) -> Double {
            0.2126 * channel(rgb.0) + 0.7152 * channel(rgb.1) + 0.0722 * channel(rgb.2)
        }
        let a = luminance(lhs)
        let b = luminance(rhs)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public var accent: Color { color }
}

public enum AppAccent {
    /// 上一次冷启动选中的色板（仅保存 rawValue，不随主题变化）。
    private static let lastAccentKey = "mom.lastAccent"

    /// 每次冷启动只在健身红 / 健身绿之间取一个：
    /// - 首次启动随机二选一；
    /// - 之后每次启动强制取上一次的反色，保证相邻两次冷启动颜色一定不同；
    /// - 进程生命周期内保持稳定，切换标签、页面、主题都不会重新掷色。
    public static let current: AccentPalette = {
        let last = UserDefaults.standard.string(forKey: lastAccentKey)
            .flatMap(AccentPalette.init(rawValue:))
        let next: AccentPalette
        if let last {
            next = last == .fitnessRed ? .fitnessGreen : .fitnessRed
        } else {
            next = AccentPalette.allCases.randomElement() ?? .fitnessRed
        }
        UserDefaults.standard.set(next.rawValue, forKey: lastAccentKey)
        return next
    }()
}

// MARK: - 主题模式（深色 / 浅色 / 系统）
public enum ThemeMode: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .system: return "系统"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

public enum SurfaceColor {
    /// 纯 SwiftUI 语义色，按环境 colorScheme 解析，不经过 UIColor trait
    public static let surface = Color.primary.opacity(0.06)
    public static let elevated = Color.primary.opacity(0.09)
}

public enum TextColor {
    /// 次要文本：跟随 Color.primary 解析
    /// 浅色约 6.4:1、深色约 8:1，两档都满足正文 4.5:1
    public static let secondary = Color.primary.opacity(0.62)
}

public enum LineColor {
    /// 细线：跟随前景色比例，深浅两档自动反转
    public static let hairline = Color.primary.opacity(0.12)
}

public enum StateColor {
    /// 语义状态使用可区分、可适配深浅模式的系统语义色，不再与品牌强调色混用。
    public static let success = Color.green
    public static let warning = Color.orange
    public static let error = Color.red
}

// MARK: - 间距令牌（规范 4.3 表9）
public enum Space {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let sm: CGFloat = 12
    public static let md: CGFloat = 16
    public static let lg: CGFloat = 20
    public static let xl: CGFloat = 28
    public static let xxl: CGFloat = 36
    public static let xxxl: CGFloat = 48

    /// 页面左右安全边距
    public static let margin: CGFloat = 20
    /// 玻璃容器默认 spacing（规范 5.4）
    public static let glassGroup: CGFloat = 20
}

// MARK: - 圆角令牌（规范 4.4 表10）
public enum Radius {
    public static let thumb: CGFloat = 12
    public static let control: CGFloat = 14
    public static let row: CGFloat = 18
    public static let card: CGFloat = 22
    public static let hero: CGFloat = 26
    public static let panel: CGFloat = 28
    public static let sheet: CGFloat = 34
}

// MARK: - 动效令牌（规范 9.1 表18）
public enum Motion {
    public static let press = Animation.spring(response: 0.22, dampingFraction: 0.72)
    public static let standard = Animation.spring(response: 0.34, dampingFraction: 0.78)
    public static let materialize = Animation.spring(response: 0.42, dampingFraction: 0.82)
    public static let contentFade = Animation.spring(response: 0.32, dampingFraction: 0.88)
    public static let tab = Animation.spring(response: 0.32, dampingFraction: 0.80)
    /// 播放器控件 / 进度条 / 控件显隐：短响应、低回弹，跟手但不飘。
    public static let control = Animation.spring(response: 0.26, dampingFraction: 0.86)
    /// Toast / 轻提示：出现快、落定稳。
    public static let toast = Animation.spring(response: 0.30, dampingFraction: 0.84)
    /// 收藏状态切换：轻快带回弹，反馈明确。
    public static let favorite = Animation.spring(response: 0.24, dampingFraction: 0.72)
    /// 抽奖滚动 / 发光 / 揭晓。
    public static let draw = Animation.spring(response: 0.36, dampingFraction: 0.74)
    /// 文章图片比例过渡与双击缩放。
    public static let imageRatio = Animation.spring(response: 0.34, dampingFraction: 0.80)
    /// 封面首次加载后从占位比例弹性过渡到原图比例。
    public static let coverRatio = Animation.spring(response: 0.42, dampingFraction: 0.78)
    public static let pressScale: CGFloat = 0.96
}

// MARK: - 尺寸令牌
public enum Size {
    public static let hit: CGFloat = 44
    public static let barHeight: CGFloat = 50
    public static let iconInline: CGFloat = 17
    public static let iconButton: CGFloat = 20
    public static let iconEmphasis: CGFloat = 24
}

// MARK: - 工具扩展
extension Color {
    public init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }

    public init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }
}

extension UIColor {
    public convenience init(hex: UInt32) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}