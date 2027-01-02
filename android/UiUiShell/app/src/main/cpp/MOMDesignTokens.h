// MOMDesignTokens.h — 对齐 iOS 0.13.0 MOMDesign Tokens / Brand / Typography 的统一字体、字号与动态色。
//
// 规则：
//  - 所有文字使用系统字体（Android 系统 sans = iOS SF Pro 对等），字号收敛到 Apple HIG / SwiftUI
//    标准文本样式：caption2 11 / caption 12 / footnote 13 / subheadline 15 / callout 16 /
//    body 17 / title3 20 / title2 22 / title 28 / largeTitle 34；不再使用 9.5/10.5/11.5/12.5 等散值。
//  - 正文/标签/普通按钮文字统一系统语义前景（iOS Brand.accentText == Color.primary），不再把高亮
//    模块 accent 直接当作文字色；强调色只用于图标、进度、徽标底与控件底。
//  - 底栏选中色对齐 iOS tabBarTint：深色 #A6FF00（健身绿官方色），浅色 #0E6B3D（同色系深一档，保证对比度）。
#pragma once

#include "UiUi/Colors/Color.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/Traits/TraitCollection.h"

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace mom::design {

inline uiui::Color rgbColor(uint32_t rgb, float alpha = 1.0f) {
    return uiui::Color(
        static_cast<float>((rgb >> 16) & 0xFF) / 255.0f,
        static_cast<float>((rgb >> 8) & 0xFF) / 255.0f,
        static_cast<float>(rgb & 0xFF) / 255.0f,
        alpha);
}

// Apple HIG / SwiftUI 默认 Dynamic Type 字号（Large）标准点值。
inline double iosStandardPointSize(double requested) {
    if (!(requested > 0.0)) return 17.0;
    if (requested < 11.0) return 11.0;          // caption2
    if (requested < 12.0) return 11.0;          // 11.0 / 11.5 -> caption2
    if (requested < 13.0) return 12.0;          // caption
    if (requested < 14.0) return 13.0;          // footnote
    if (requested < 15.0) return 15.0;          // 14.0 / 14.5 -> subheadline
    if (requested < 16.0) return 15.0;          // subheadline
    if (requested < 17.0) return 16.0;          // callout
    if (requested < 18.0) return 17.0;          // body
    if (requested < 20.0) return 20.0;          // title3
    if (requested < 22.0) return 20.0;          // title3
    if (requested < 24.0) return 22.0;          // title2
    if (requested < 29.0) return 28.0;          // title
    return 34.0;                                // largeTitle
}

// 第六十一轮：真正接入系统字体缩放（Android Configuration.fontScale）。UiUi 的
// Label::setAdjustsFontForContentSizeCategory 只对 preferredFont()/带 scaling 的字体生效，
// 而页面用 systemFont(pointSize) 创建字体，因此这里在创建字体时统一乘以宿主上报的
// userFontScale，并限制 0.85–1.60 防止极端值破坏布局。
inline double &userFontScaleStorage() {
    static double value = 1.0;
    return value;
}

inline void setUserFontScale(double scale) {
    if (!(scale > 0.0) || !std::isfinite(scale)) scale = 1.0;
    userFontScaleStorage() = std::max(0.85, std::min(1.60, scale));
}

inline double userFontScale() {
    return userFontScaleStorage();
}

inline double scaledPointSize(double requested) {
    const double base = iosStandardPointSize(requested) * userFontScale();
    return std::round(std::max(8.0, std::min(64.0, base)) * 2.0) / 2.0;
}

// 第六十一轮审查修复：文字高度按缩放后的字号统一计算（1.25 倍行高，向上取整），
// 避免系统字号放大后仍塞进固定 pt 高度导致裁切/重叠。
inline double scaledLineHeight(double requested) {
    return std::ceil(scaledPointSize(requested) * 1.25);
}

inline uiui::Font iosSystemFont(double size, uiui::FontWeight weight) {
    return uiui::Font::systemFont(scaledPointSize(size), weight);
}

// 第六十二轮：紧凑控件标签（如发现页榜单快捷入口）需要比 caption2 更小的 10pt 字号，
// 仍随系统字体缩放并限制 7–24pt，避免被 iosStandardPointSize 的最小 11pt 抬回。
inline double compactPointSize(double requested) {
    const double base = requested * userFontScale();
    return std::round(std::max(7.0, std::min(24.0, base)) * 2.0) / 2.0;
}

inline uiui::Font compactSystemFont(double size, uiui::FontWeight weight) {
    return uiui::Font::systemFont(compactPointSize(size), weight);
}

inline double channelLinear(double value) {
    return value <= 0.04045 ? value / 12.92 : std::pow((value + 0.055) / 1.055, 2.4);
}

inline double relativeLuminance(double r, double g, double b) {
    return 0.2126 * channelLinear(r) + 0.7152 * channelLinear(g) + 0.0722 * channelLinear(b);
}

inline double contrastWithWhite(double r, double g, double b) {
    const double lum = relativeLuminance(r, g, b);
    return 1.05 / (lum + 0.05);
}

// 前景强调色（图标/进度/边框）：深色保持原色；浅色自动压暗到与白色至少 3.2:1，避免亮黄/亮绿在玻璃上消失。
inline uiui::Color adaptiveAccent(uint32_t rgb, float alpha = 1.0f) {
    return uiui::Color::dynamic([rgb, alpha](const uiui::TraitCollection &traits) -> uiui::Color {
        double r = static_cast<double>((rgb >> 16) & 0xFF) / 255.0;
        double g = static_cast<double>((rgb >> 8) & 0xFF) / 255.0;
        double b = static_cast<double>(rgb & 0xFF) / 255.0;
        if (traits.userInterfaceStyle != uiui::UserInterfaceStyle::Dark) {
            for (int i = 0; i < 24 && contrastWithWhite(r, g, b) < 3.2; ++i) {
                r *= 0.94;
                g *= 0.94;
                b *= 0.94;
            }
        }
        return uiui::Color(static_cast<float>(r), static_cast<float>(g), static_cast<float>(b), alpha);
    });
}

// 实心强调控件底（白字）：持续压暗同一色相直到白字对比度 >= 4.6:1（iOS accentControl 语义）。
inline uiui::Color accentControl(uint32_t rgb) {
    double r = static_cast<double>((rgb >> 16) & 0xFF) / 255.0;
    double g = static_cast<double>((rgb >> 8) & 0xFF) / 255.0;
    double b = static_cast<double>(rgb & 0xFF) / 255.0;
    for (int i = 0; i < 32 && contrastWithWhite(r, g, b) < 4.6; ++i) {
        r *= 0.94;
        g *= 0.94;
        b *= 0.94;
    }
    return uiui::Color(static_cast<float>(r), static_cast<float>(g), static_cast<float>(b), 1.0f);
}

// 正文强调文字：对齐 iOS Brand.accentText（== Color.primary），随深浅模式自动切换。
inline uiui::Color accentText() {
    return uiui::Color::label();
}

// 次级文字：对齐 iOS TextColor.secondary（Color.primary.opacity(0.62)）。
inline uiui::Color secondaryText() {
    return uiui::Color::label().withAlphaComponent(0.62f);
}

// 三级文字：Color.primary.opacity(0.45)。
inline uiui::Color tertiaryText() {
    return uiui::Color::label().withAlphaComponent(0.45f);
}

// iOS tabBarTint（健身绿）：dark #A6FF00 / light #0E6B3D。
inline uiui::Color tabBarTint() {
    return uiui::Color::dynamic([](const uiui::TraitCollection &traits) -> uiui::Color {
        const bool dark = traits.userInterfaceStyle == uiui::UserInterfaceStyle::Dark;
        return rgbColor(dark ? 0xA6FF00u : 0x0E6B3Du);
    });
}

} // namespace mom::design
