//
//  Created by ktiays on 2026/11/13.
//  Copyright (c) 2026 ktiays. All rights reserved.
//

#pragma once

#include "UiUi/Colors/Color.h"
#include "UiUi/VisualEffects/VisualEffect.h"
#include <memory>
#include <optional>

namespace uiui {

enum class GlassEffectStyle : int { Regular = 0, Clear = 1 };

// Optional renderer-side optics override (MOM Phase 3 GlassOptics). When enabled, GlassMaterialProvider
// folds these parameters into the resolved glass recipe after the standard style resolution.
struct GlassOpticOverride {
    bool enabled = false;
    double refraction = 6.0;
    double dispersion = 0.0;
    double rimIntensity = 0.04;
    double topReflection = 0.0;
    double causticStrength = 0.0;
    double shadowOpacity = 0.0;
    double shadowSoftness = 0.0;
    double shadowOffsetY = 0.0;

    bool operator==(const GlassOpticOverride &) const = default;
};

// Translucent glass material effect for VisualEffectView (and PageControl platters).
class GlassEffect final : public VisualEffect {
    public:
    static std::shared_ptr<GlassEffect> effectWithStyle(GlassEffectStyle style);

    GlassEffectStyle style() const {
        return style_;
    }

    bool isInteractive() const {
        return interactive_;
    }

    void setInteractive(bool interactive) {
        interactive_ = interactive;
    }

    const std::optional<Color> &tintColor() const {
        return tintColor_;
    }

    void setTintColor(std::optional<Color> color) {
        tintColor_ = std::move(color);
    }

    const std::optional<GlassOpticOverride> &opticOverride() const {
        return opticOverride_;
    }

    void setOpticOverride(std::optional<GlassOpticOverride> override) {
        opticOverride_ = std::move(override);
    }

    std::shared_ptr<VisualEffect> clone() const override;

    bool operator==(const GlassEffect &) const = default;

    private:
    explicit GlassEffect(GlassEffectStyle style) : style_(style) {}

    GlassEffectStyle style_ = GlassEffectStyle::Regular;
    bool interactive_ = false;
    std::optional<Color> tintColor_;
    std::optional<GlassOpticOverride> opticOverride_;
};

} // namespace uiui
