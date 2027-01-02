//
//  Created by ktiays on 2026/9/27.
//  Copyright (c) 2026 ktiays. All rights reserved.
//

#include "Source/Views/SegmentedControl/Internal/SegmentLabel.h"

namespace uiui::detail::segmentedControl {
SegmentLabel::SegmentLabel() {
    // 这些属性必须在构造期固定下来：SegmentView::setColor 之后 Label::resolveMaterialColor()
    // 会按 shouldAdaptToMaterials() 重新生成 ContentEffect，只清一次 setContentEffects({}) 不够。
    setShouldAdaptToMaterials(false);
    setContentEffects({});
}

bool SegmentLabel::shouldAnimateProperty(AnimatableProperty property) const {
    return property == AnimatableProperty::Contents || Label::shouldAnimateProperty(property);
}
} // namespace uiui::detail::segmentedControl
