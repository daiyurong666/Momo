import SwiftUI

extension StateColor {
    /// 文字 / 小图标用警告与错误色：浅色模式加深、深色模式提亮，保证正文可读性。
    public static let warningText = Color(light: 0xB25000, dark: 0xFF9F0A)
    public static let errorText = Color(light: 0xC83228, dark: 0xFF453A)
    public static let successText = Color(light: 0x1F7A34, dark: 0x30D158)
}
