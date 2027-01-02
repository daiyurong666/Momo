//
//  Created by MOM on 2027/01/01.
//

#pragma once

#include "GlassPerfMonitor.h"
#include "UiUi/Application/WindowScene.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/VisualEffects/GlassContainerEffect.h"
#include "UiUi/VisualEffects/GlassEffect.h"
#include <algorithm>
#include <memory>

namespace momui::perf {

// Counts glass layers in the live UiUi window tree for GlassPerfMonitor. Only visible subtrees are
// walked: hidden/zero-alpha branches are not rendered, so they are not counted as active layers or
// as offscreen work. A glass layer outside the window bounds is counted as offscreenGlassSkipped.
inline bool isGlassEffectView(const uiui::VisualEffectView &view) {
    const auto effect = view.effect();
    if (!effect) {
        return false;
    }
    return dynamic_cast<const uiui::GlassEffect *>(effect.get()) != nullptr ||
           dynamic_cast<const uiui::GlassContainerEffect *>(effect.get()) != nullptr;
}

inline void collectGlassTreeCountsForView(
    const std::shared_ptr<uiui::View> &view,
    const std::shared_ptr<uiui::Window> &window,
    bool glassAncestor,
    GlassTreeCounts &counts
) {
    if (!view || view->isHidden() || view->alpha() <= 0.01) {
        return;
    }
    bool isGlass = false;
    if (auto effectView = std::dynamic_pointer_cast<uiui::VisualEffectView>(view)) {
        isGlass = isGlassEffectView(*effectView);
    }
    if (isGlass) {
        ++counts.glassLayerCount;
        if (glassAncestor) {
            ++counts.nestedGlassCount;
        }
        const auto bounds = view->bounds();
        bool intersects = false;
        double minX = 0.0;
        double minY = 0.0;
        double maxX = 0.0;
        double maxY = 0.0;
        bool hasFrame = false;
        if (bounds.size.width > 0.0 && bounds.size.height > 0.0) {
            const auto topLeft = view->convertPointToView({0.0, 0.0}, window);
            const auto bottomRight = view->convertPointToView(
                {bounds.size.width, bounds.size.height}, window
            );
            if (topLeft && bottomRight) {
                minX = std::min(topLeft->x, bottomRight->x);
                maxX = std::max(topLeft->x, bottomRight->x);
                minY = std::min(topLeft->y, bottomRight->y);
                maxY = std::max(topLeft->y, bottomRight->y);
                hasFrame = true;
                const auto windowBounds = window->bounds();
                intersects = maxX > 0.0 && maxY > 0.0 &&
                             minX < windowBounds.size.width && minY < windowBounds.size.height;
            }
        }
        if (!intersects) {
            ++counts.offscreenGlassSkipped;
        } else if (hasFrame) {
            counts.visibleGlassFrames.push_back({minX, minY, maxX - minX, maxY - minY});
        }
    }
    for (const auto &child : view->subviews()) {
        collectGlassTreeCountsForView(child, window, glassAncestor || isGlass, counts);
    }
}

inline GlassTreeCounts collectGlassTreeCounts(const uiui::WindowScene &scene) {
    GlassTreeCounts counts;
    for (const auto &window : scene.windows()) {
        if (!window) {
            continue;
        }
        const auto owner = window->windowScene();
        if (!owner || owner.get() != &scene) {
            continue;
        }
        const auto windowBounds = window->bounds();
        if (counts.windowWidth <= 0.0 || counts.windowHeight <= 0.0) {
            counts.windowWidth = windowBounds.size.width;
            counts.windowHeight = windowBounds.size.height;
        }
        collectGlassTreeCountsForView(window, window, false, counts);
    }
    return counts;
}

} // namespace momui::perf
