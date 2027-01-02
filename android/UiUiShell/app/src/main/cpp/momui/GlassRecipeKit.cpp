#include "GlassRecipeKit.h"

#include "UiUi/VisualEffects/GlassEffect.h"
#include <algorithm>
#include <cmath>

namespace momui {

namespace {
constexpr double kTwoPi = 6.28318530717958647692;

uiui::Spring makeSpring(double hz, double damping) {
    return uiui::Spring::fromResponse(kTwoPi / std::max(0.1, hz), damping);
}
} // namespace

GlassSizeRecipe glassSizeRecipe(GlassSizeTier tier) {
    GlassSizeRecipe recipe;
    recipe.tier = tier;
    switch (tier) {
        case GlassSizeTier::Small:
            recipe.cornerRadius = 14.0;
            recipe.refraction = 10.0;
            recipe.dispersion = 0.05;
            recipe.rimIntensity = 0.42;
            recipe.topReflection = 0.22;
            recipe.causticStrength = 0.05;
            recipe.shadowOpacity = 0.10;
            recipe.shadowSoftness = 18.0;
            recipe.shadowOffsetY = 10.0;
            break;
        case GlassSizeTier::Medium:
            recipe.cornerRadius = 22.0;
            recipe.refraction = 16.0;
            recipe.dispersion = 0.08;
            recipe.rimIntensity = 0.48;
            recipe.topReflection = 0.26;
            recipe.causticStrength = 0.07;
            recipe.shadowOpacity = 0.13;
            recipe.shadowSoftness = 26.0;
            recipe.shadowOffsetY = 16.0;
            break;
        case GlassSizeTier::Large:
            recipe.cornerRadius = 30.0;
            recipe.refraction = 26.0;
            recipe.dispersion = 0.10;
            recipe.rimIntensity = 0.55;
            recipe.topReflection = 0.30;
            recipe.causticStrength = 0.08;
            recipe.shadowOpacity = 0.16;
            recipe.shadowSoftness = 34.0;
            recipe.shadowOffsetY = 22.0;
            break;
        case GlassSizeTier::ClearLarge:
            recipe.cornerRadius = 32.0;
            recipe.refraction = 37.0;
            recipe.dispersion = 0.12;
            recipe.rimIntensity = 0.58;
            recipe.topReflection = 0.34;
            recipe.causticStrength = 0.10;
            recipe.shadowOpacity = 0.10;
            recipe.shadowSoftness = 40.0;
            recipe.shadowOffsetY = 24.0;
            break;
    }
    return recipe;
}

const char *glassSizeTierName(GlassSizeTier tier) {
    switch (tier) {
        case GlassSizeTier::Small: return "Small";
        case GlassSizeTier::Medium: return "Medium";
        case GlassSizeTier::Large: return "Large";
        case GlassSizeTier::ClearLarge: return "ClearLarge";
    }
    return "Medium";
}

std::shared_ptr<uiui::VisualEffectView> makeTieredGlassSurface(GlassSizeTier tier, bool interactive) {
    const GlassSizeRecipe recipe = glassSizeRecipe(tier);
    const double diffusion = GlassSettings::shared().diffusion();
    auto effect = uiui::GlassEffect::effectWithStyle(
        tier == GlassSizeTier::ClearLarge ? uiui::GlassEffectStyle::Clear : uiui::GlassEffectStyle::Regular
    );
    effect->setInteractive(interactive);
    uiui::GlassOpticOverride overrideValue;
    overrideValue.enabled = true;
    overrideValue.refraction = recipe.refraction;
    overrideValue.dispersion = recipe.dispersion;
    overrideValue.rimIntensity = std::clamp(recipe.rimIntensity * diffusion, 0.0, 1.0);
    overrideValue.topReflection = std::clamp(recipe.topReflection * diffusion, 0.0, 1.0);
    overrideValue.causticStrength = std::clamp(recipe.causticStrength * diffusion, 0.0, 1.0);
    overrideValue.shadowOpacity = std::clamp(recipe.shadowOpacity * (0.75 + 0.25 * diffusion), 0.0, 1.0);
    overrideValue.shadowSoftness = recipe.shadowSoftness;
    overrideValue.shadowOffsetY = recipe.shadowOffsetY;
    effect->setOpticOverride(overrideValue);
    auto surface = std::make_shared<uiui::VisualEffectView>(effect);
    surface->setContinuousCornerRadius(recipe.cornerRadius);
    return surface;
}

GlassContactLight::GlassContactLight() {
    rebuildSprings();
}

void GlassContactLight::rebuildSprings() {
    rise_.snap(0.0);
    decay_.snap(0.0);
    const auto current = std::max(0.0, rise_.value());
    peak_ = current;
    uiui::Spring riseSpring = makeSpring(riseHz_, 0.78);
    uiui::Spring decaySpring = makeSpring(decayHz_, 1.0);
    rise_.setSpring(riseSpring);
    decay_.setSpring(decaySpring);
}

void GlassContactLight::setRiseFrequency(double hz) {
    riseHz_ = std::max(0.5, hz);
    rebuildSprings();
}

void GlassContactLight::setDecayFrequency(double hz) {
    decayHz_ = std::max(0.5, hz);
    rebuildSprings();
}

void GlassContactLight::setActive(bool active) {
    if (active_ == active) {
        return;
    }
    active_ = active;
    if (active) {
        rise_.snap(0.0);
        rise_.setTarget(1.0);
        decay_.snap(0.0);
        peak_ = 0.0;
    } else {
        // 松手：把当前亮度交给慢衰减弹簧，快速上升支归零。
        const double current = std::max(0.0, rise_.value());
        peak_ = std::max(peak_, current);
        rise_.snap(0.0);
        decay_.snap(current);
        decay_.setTarget(0.0);
    }
    lastActive_ = active;
}

void GlassContactLight::reset() {
    active_ = false;
    lastActive_ = false;
    peak_ = 0.0;
    rise_.snap(0.0);
    decay_.snap(0.0);
}

void GlassContactLight::advance(double deltaSeconds) {
    if (deltaSeconds <= 0.0) {
        return;
    }
    if (rise_.isRunning()) {
        rise_.advance(deltaSeconds, uiui::SpringTolerance::precise());
    }
    if (decay_.isRunning()) {
        decay_.advance(deltaSeconds, uiui::SpringTolerance::precise());
    }
    peak_ = std::max(peak_, active_ ? rise_.value() : decay_.value());
}

bool GlassContactLight::isRunning() const {
    return rise_.isRunning() || decay_.isRunning();
}

double GlassContactLight::intensity() const {
    const double raw = active_ ? rise_.value() : decay_.value();
    return std::clamp(raw, 0.0, 1.0);
}

GlassSettings &GlassSettings::shared() {
    static GlassSettings settings;
    return settings;
}

void GlassSettings::setHapticsEnabled(bool enabled) {
    hapticsEnabled_ = enabled;
}

void GlassSettings::setStrongHaptics(bool strong) {
    strongHaptics_ = strong;
}

void GlassSettings::setDiffusion(double scale) {
    diffusion_ = std::clamp(scale, 0.5, 1.5);
}

void GlassSettings::setReducedTransparency(bool reduced) {
    reducedTransparency_ = reduced;
    applyToEnvironment();
}

void GlassSettings::applyToEnvironment() const {
    GlassEnvironment::shared().setReduceTransparency(reducedTransparency_);
}

GlassBackdropHost::GlassBackdropHost() {
    setClipsToBounds(true);
}

void GlassBackdropHost::setContentView(std::shared_ptr<uiui::View> content) {
    if (content_ == content) {
        return;
    }
    if (content_ && content_->superview().get() == this) {
        content_->removeFromSuperview();
    }
    content_ = std::move(content);
    if (content_) {
        insertSubview(content_, 0);
    }
    setNeedsLayout();
}

void GlassBackdropHost::setOverlayView(std::shared_ptr<uiui::View> overlay) {
    if (overlay_ == overlay) {
        return;
    }
    if (overlay_ && overlay_->superview().get() == this) {
        overlay_->removeFromSuperview();
    }
    overlay_ = std::move(overlay);
    if (overlay_) {
        addSubview(overlay_);
    }
    setNeedsLayout();
}

void GlassBackdropHost::setAmbientSource(double luminance, double saturation) {
    luminance_ = std::clamp(luminance, 0.0, 1.0);
    saturation_ = std::clamp(saturation, 0.0, 1.0);
    hasSample_ = true;
}

bool GlassBackdropHost::submitAmbientSample(double timestamp) {
    if (!hasSample_) {
        return false;
    }
    return GlassEnvironment::shared().submitAmbientSample(luminance_, saturation_, timestamp);
}

uint64_t GlassBackdropHost::generation() const {
    return GlassEnvironment::shared().generation();
}

ipr::Size GlassBackdropHost::sizeThatFits(ipr::Size availableSize) const {
    if (content_) {
        return content_->sizeThatFits(availableSize);
    }
    return availableSize;
}

void GlassBackdropHost::layoutSubviews() {
    const auto bounds = this->bounds();
    if (content_) {
        content_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    }
    if (overlay_) {
        overlay_->setFrame({0.0, 0.0, bounds.size.width, bounds.size.height});
    }
}

} // namespace momui
