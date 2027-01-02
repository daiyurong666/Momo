//
//  Created by ktiays on 2026/9/27.
//  Copyright (c) 2026 ktiays. All rights reserved.
//

#pragma once

#include "UiUi/Views/Label/Label.h"

namespace uiui::detail::segmentedControl {
// Title label for a single segment. Unlike a plain label it animates its contents, so a font or
// color change inside the selection animation crossfades the old and the new image.
class SegmentLabel final : public Label {
    public:
    // 分段标题永远由外层 SegmentContentCapture 统一捕获出图；禁用材质适配，避免在玻璃卡片里
    // 再生成 backdrop-aware 的二级渲染效果与捕获层形成渲染依赖环（设置页整页花屏的根因）。
    SegmentLabel();

    protected:
    // `contents`, and otherwise what a view animates.
    bool shouldAnimateProperty(AnimatableProperty property) const override;
};
} // namespace uiui::detail::segmentedControl
