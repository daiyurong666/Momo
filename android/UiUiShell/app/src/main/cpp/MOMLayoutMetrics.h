// MOMLayoutMetrics.h — 第六十一轮：Phone / Pad / 折叠屏尺寸分档与内容限宽居中。
//
// 设计原则（对齐 iOS pt + Auto Layout + size class，不做整屏等比拉伸）：
//  - 系统坐标仍是 UiUi 的 pt（AndroidHost 已用 displayScale 把像素折算成点）。
//  - 机型族由 Android 宿主上报的折叠屏硬件能力 + 当前窗口最短边判定：
//      Phone    ：非折叠屏且最短边 < 600pt（含绝大多数直板手机与折叠屏外屏宽度）
//      Foldable ：具备折叠屏硬件（hinge/折叠特性），外屏 Compact、展开后 Regular/Expanded
//      Pad      ：非折叠屏且最短边 >= 600pt（平板竖屏/横屏）
//  - 宽度档按窗口 pt 宽度：Compact < 600 <= Regular < 900 <= Expanded。
//  - 分档表（maxContentWidth / margin / visualScale）：
//      Phone Compact    : 内容 = 屏宽，边距 16pt，视觉缩放 1.00，触控最小 44pt
//      Phone Regular    : 最大 680pt 居中，边距 20pt，视觉缩放 1.00，触控最小 44pt
//      Foldable Compact : 内容 = 屏宽，边距 16pt，视觉缩放 1.00，触控最小 44pt
//      Foldable Regular : 最大 760pt 居中，边距 20pt，视觉缩放 1.06，触控最小 44pt
//      Foldable Expanded: 最大 900pt 居中，边距 24pt，视觉缩放 1.10，触控最小 44pt
//      Pad Regular      : 最大 760pt 居中，边距 24pt，视觉缩放 1.08，触控最小 44pt
//      Pad Expanded     : 最大 960pt 居中，边距 28pt，视觉缩放 1.16，触控最小 44pt
//  - visualScale 只作用于圆角、间距、非触控视觉尺寸；按钮高度用 controlHeight(base)
//    计算并强制不低于 44pt 的最小触控目标；字号由 MOMDesignTokens 按系统字体缩放处理。
#pragma once

#include <algorithm>
#include <cmath>

namespace mom::layout {

enum class DeviceFamily { Phone, Foldable, Pad };
enum class WidthTier { Compact, Regular, Expanded };

struct LayoutMetrics {
    DeviceFamily family = DeviceFamily::Phone;
    WidthTier tier = WidthTier::Compact;
    double width = 393.0;
    double height = 852.0;
    double shortest = 393.0;
    double maxContentWidth = 393.0;
    double contentWidth = 393.0;
    double horizontalMargin = 16.0;
    double visualScale = 1.0;
    double minTouchTarget = 44.0;

    double visual(double pt) const {
        return pt * visualScale;
    }

    double controlHeight(double base) const {
        return std::max(minTouchTarget, base * visualScale);
    }

    double cornerRadius(double base) const {
        return base * visualScale;
    }

    // 可用宽度（内容限宽后减去左右边距）。
    double usableWidth() const {
        return std::max(140.0, contentWidth - horizontalMargin * 2.0);
    }

    // 内容区在屏幕中的左侧偏移（居中留白）。
    double contentOffsetX() const {
        return std::max(0.0, (width - contentWidth) * 0.5);
    }
};

inline bool &foldableHardwareStorage() {
    static bool value = false;
    return value;
}

inline void setFoldableHardware(bool foldable) {
    foldableHardwareStorage() = foldable;
}

inline bool foldableHardware() {
    return foldableHardwareStorage();
}

inline WidthTier tierForWidth(double width) {
    if (width < 600.0) return WidthTier::Compact;
    if (width < 900.0) return WidthTier::Regular;
    return WidthTier::Expanded;
}

inline LayoutMetrics metricsFor(double width, double height, bool foldable) {
    LayoutMetrics m;
    m.width = width > 0.0 ? width : 393.0;
    m.height = height > 0.0 ? height : 852.0;
    m.shortest = std::min(m.width, m.height);
    m.tier = tierForWidth(m.width);
    if (foldable) {
        m.family = DeviceFamily::Foldable;
    } else if (m.shortest >= 600.0) {
        m.family = DeviceFamily::Pad;
    } else {
        m.family = DeviceFamily::Phone;
    }

    if (m.family == DeviceFamily::Foldable) {
        switch (m.tier) {
            case WidthTier::Compact:
                m.maxContentWidth = m.width;
                m.horizontalMargin = 16.0;
                m.visualScale = 1.00;
                break;
            case WidthTier::Regular:
                m.maxContentWidth = 760.0;
                m.horizontalMargin = 20.0;
                m.visualScale = 1.06;
                break;
            case WidthTier::Expanded:
                m.maxContentWidth = 900.0;
                m.horizontalMargin = 24.0;
                m.visualScale = 1.10;
                break;
        }
    } else if (m.family == DeviceFamily::Pad) {
        if (m.tier == WidthTier::Compact) {
            m.maxContentWidth = m.width;
            m.horizontalMargin = 16.0;
            m.visualScale = 1.00;
        } else if (m.tier == WidthTier::Regular) {
            m.maxContentWidth = 760.0;
            m.horizontalMargin = 24.0;
            m.visualScale = 1.08;
        } else {
            m.maxContentWidth = 960.0;
            m.horizontalMargin = 28.0;
            m.visualScale = 1.16;
        }
    } else {
        // Phone：竖屏 Compact，横屏（宽度 >= 600 但最短边仍 < 600）走 Regular 限宽。
        if (m.tier == WidthTier::Compact) {
            m.maxContentWidth = m.width;
            m.horizontalMargin = 16.0;
            m.visualScale = 1.00;
        } else {
            m.maxContentWidth = 680.0;
            m.horizontalMargin = 20.0;
            m.visualScale = 1.00;
        }
    }
    m.contentWidth = std::min(m.width, m.maxContentWidth);
    m.minTouchTarget = 44.0;
    return m;
}

inline LayoutMetrics metricsForCurrent(double width, double height) {
    return metricsFor(width, height, foldableHardware());
}

// 当前线程正在布局的页面档位。UiUi 的页面构建都在主线程完成；异步封面/状态回调触发的
// rebuildContent 会先重设 active，工厂函数（封面/胶囊/卡片边距）即可统一读取档位。
inline LayoutMetrics &activeStorage() {
    static thread_local LayoutMetrics value;
    return value;
}

inline void setActive(const LayoutMetrics &metrics) {
    activeStorage() = metrics;
}

inline const LayoutMetrics &active() {
    return activeStorage();
}

inline double margin() {
    return active().horizontalMargin;
}

inline double visual(double pt) {
    return active().visual(pt);
}

inline double controlHeight(double base) {
    return active().controlHeight(base);
}

inline double radius(double base) {
    return active().cornerRadius(base);
}

} // namespace mom::layout
