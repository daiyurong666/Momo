#pragma once

#include "GlassEnvironment.h"
#include "UiUi/Colors/Color.h"
#include "UiUi/Text/Font/Font.h"
#include "UiUi/VisualEffects/GlassEffect.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include "UiUi/Views/Label/Label.h"
#include <memory>
#include <string>

namespace momui {

inline std::shared_ptr<uiui::Label> makeLabel(
    std::string text,
    double fontSize = 15.0,
    uiui::FontWeight weight = uiui::FontWeight::Regular,
    uiui::Color color = uiui::Color::label()
) {
    auto label = std::make_shared<uiui::Label>();
    label->setText(std::move(text));
    label->setFont(uiui::Font::systemFont(fontSize, weight));
    label->setTextColor(std::move(color));
    label->setNumberOfLines(1);
    label->setLineBreakMode(uiui::LineBreakMode::TruncatingTail);
    return label;
}

inline ipr::Rect viewFrame(const uiui::View &view) {
    const auto bounds = view.bounds();
    if (!view.layer()) {
        return {0.0, 0.0, bounds.size.width, bounds.size.height};
    }
    const auto position = view.layer()->position();
    const auto anchor = view.layer()->anchorPoint();
    return {
        position.x - anchor.x * bounds.size.width,
        position.y - anchor.y * bounds.size.height,
        bounds.size.width,
        bounds.size.height
    };
}

inline std::shared_ptr<uiui::VisualEffectView> makeGlassSurface(
    uiui::GlassEffectStyle style = uiui::GlassEffectStyle::Regular,
    double cornerRadius = 16.0,
    bool interactive = false
) {
    auto effect = uiui::GlassEffect::effectWithStyle(style);
    effect->setInteractive(interactive);
    // 第七十五轮：将 GlassEnvironment / GlassOptics 的光学参数折入 UiUi 玻璃解析，
    // 让 momui 的新组件在真实渲染链路使用折射、色散、边缘高光与投影参数。
    const GlassOptics optics = GlassEnvironment::shared().effectiveOptics();
    uiui::GlassOpticOverride overrideValue;
    overrideValue.enabled = true;
    overrideValue.refraction = optics.refraction;
    overrideValue.dispersion = optics.dispersion;
    overrideValue.rimIntensity = optics.rimIntensity;
    overrideValue.topReflection = optics.topReflection;
    overrideValue.causticStrength = optics.causticStrength;
    overrideValue.shadowOpacity = optics.shadowOpacity;
    overrideValue.shadowSoftness = optics.shadowSoftness;
    overrideValue.shadowOffsetY = optics.shadowOffsetY;
    effect->setOpticOverride(overrideValue);
    auto surface = std::make_shared<uiui::VisualEffectView>(effect);
    surface->setContinuousCornerRadius(cornerRadius);
    return surface;
}

} // namespace momui
