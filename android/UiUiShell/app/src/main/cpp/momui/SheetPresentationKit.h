// SheetPresentationKit.h — 第七十七轮：把 UiUi 原生 SheetLayout 的 iOS 规则抽成 momui 可复用几何：
// · 紧凑宽度（手机 / 分屏窄窗）：贴底整宽、仅顶部圆角，从屏幕底部弹簧升起；
// · 常规宽度（平板 / 横屏 / 折叠屏展开）：底部两侧保留 25pt、最大宽度受限于可用宽度，四角圆角居中浮窗；
// 所有呈现/退回统一走 SpringSheetDrag::presentFrom / dismissAnimated（SpringState）。
#pragma once

#include "UiUi/Views/View/CornerMask.h"
#include <algorithm>
#include <cmath>

namespace momui {

struct SheetGeometry {
    ipr::Rect frame{};
    double cornerRadius = 28.0;
    uiui::CornerMask cornerMask = uiui::CornerMask::Top;
    bool floating = false;
};

inline SheetGeometry adaptiveSheetGeometry(
    double containerWidth,
    double containerHeight,
    double safeTop,
    double safeBottom,
    double safeLeft,
    double safeRight,
    double preferredWidth,
    double preferredHeight,
    double bottomInset = 0.0
) {
    SheetGeometry g;
    const double width = std::max(0.0, containerWidth);
    const double height = std::max(0.0, containerHeight);
    const double availableWidth = std::max(0.0, width - safeLeft - safeRight);
    const double maxPanelHeight = std::max(120.0, height - safeTop - 16.0);
    const double panelHeight = std::min(std::max(120.0, preferredHeight), maxPanelHeight);
    const bool regularWidth = width >= 600.0 && availableWidth - 50.0 >= 320.0;
    if (!regularWidth) {
        g.floating = false;
        g.frame = {safeLeft, height - panelHeight, availableWidth, panelHeight};
        g.cornerRadius = 28.0;
        g.cornerMask = uiui::CornerMask::Top;
        return g;
    }
    g.floating = true;
    const double panelWidth = std::min(std::max(320.0, preferredWidth), std::max(320.0, availableWidth - 50.0));
    const double x = safeLeft + (availableWidth - panelWidth) * 0.5;
    const double centeredY = (height - panelHeight) * 0.5;
    const double minY = safeTop + 14.0;
    const double maxY = std::max(minY, height - safeBottom - bottomInset - panelHeight);
    g.frame = {x, std::clamp(centeredY, minY, maxY), panelWidth, panelHeight};
    g.cornerRadius = 26.0;
    g.cornerMask = uiui::CornerMask::All;
    return g;
}

} // namespace momui
