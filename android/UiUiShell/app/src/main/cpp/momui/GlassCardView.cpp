#include "GlassCardView.h"
#include <algorithm>

namespace momui {

GlassCardView::GlassCardView(Material material) : material_(material) {
    glass_ = makeGlassSurface(uiui::GlassEffectStyle::Regular, cornerRadius_, false);
    addSubview(glass_);
    contentView_ = glass_->contentView();
}

void GlassCardView::setMaterial(Material material) {
    material_ = material;
    applyMaterial();
}

void GlassCardView::setTint(std::optional<uiui::Color> tint) {
    auto effect = std::dynamic_pointer_cast<uiui::GlassEffect>(glass_->effect());
    if (effect) {
        effect->setTintColor(tint);
        glass_->setEffect(effect);
    }
}

void GlassCardView::setCornerRadius(double radius) {
    cornerRadius_ = std::max(0.0, radius);
    glass_->setContinuousCornerRadius(cornerRadius_);
    setNeedsLayout();
}

void GlassCardView::setInteractive(bool interactive) {
    interactive_ = interactive;
    applyMaterial();
}

void GlassCardView::setAdaptive(bool adaptive) {
    adaptive_ = adaptive;
    applyMaterial();
}

ipr::Size GlassCardView::sizeThatFits(ipr::Size availableSize) const {
    for (const auto &subview : contentView_->subviews()) {
        if (subview) {
            return subview->sizeThatFits(availableSize);
        }
    }
    return availableSize;
}

void GlassCardView::layoutSubviews() {
    glass_->setFrame(bounds());
}

void GlassCardView::traitCollectionDidChange(const uiui::TraitCollection &previous) {
    uiui::View::traitCollectionDidChange(previous);
    if (adaptive_) {
        applyMaterial();
    }
}

void GlassCardView::applyMaterial() {
    auto effect = uiui::GlassEffect::effectWithStyle(
        material_ == Material::Clear ? uiui::GlassEffectStyle::Clear : uiui::GlassEffectStyle::Regular
    );
    effect->setInteractive(interactive_);
    glass_->setEffect(effect);
    glass_->setContinuousCornerRadius(cornerRadius_);
    if (material_ == Material::Frosted) {
        // Frosted uses a denser tint through the official material override rather than a new shader.
        glass_->setGlassTintAmountOverride(0.72);
    } else if (adaptive_) {
        glass_->setGlassTintAmountOverride(std::nullopt);
    } else {
        glass_->setGlassTintAmountOverride(0.0);
    }
}

} // namespace momui
