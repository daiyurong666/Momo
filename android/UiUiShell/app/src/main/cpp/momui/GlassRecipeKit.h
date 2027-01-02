#pragma once

#include "GlassEnvironment.h"
#include "GlassOptics.h"
#include "GlassStyleKit.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/View/View.h"
#include "UiUi/Views/VisualEffectView/VisualEffectView.h"
#include <functional>
#include <memory>

namespace momui {

// 第七十六轮：对齐 LiquidDroid 的尺寸分层玻璃配方（Small / Medium / Large / ClearLarge）。
// 每档同时给出圆角、折射、色散、边缘高光、顶部反射、焦散与投影参数，供新老组件按尺寸取用。
enum class GlassSizeTier { Small, Medium, Large, ClearLarge };

struct GlassSizeRecipe {
    GlassSizeTier tier = GlassSizeTier::Medium;
    double cornerRadius = 18.0;
    double refraction = 6.0;
    double dispersion = 0.0;
    double rimIntensity = 0.35;
    double topReflection = 0.18;
    double causticStrength = 0.05;
    double shadowOpacity = 0.12;
    double shadowSoftness = 24.0;
    double shadowOffsetY = 12.0;
};

GlassSizeRecipe glassSizeRecipe(GlassSizeTier tier);
const char *glassSizeTierName(GlassSizeTier tier);

// 按尺寸档位创建玻璃表面，并把该档位配方折入 UiUi GlassOpticOverride。
std::shared_ptr<uiui::VisualEffectView> makeTieredGlassSurface(GlassSizeTier tier, bool interactive = false);

// 接触光模型：按压瞬间快速起亮，松手后按慢衰减弹簧回落（快起慢落，上升 10Hz / 回落 2Hz）。
class GlassContactLight {
    public:
    GlassContactLight();
    void setActive(bool active);
    bool isActive() const {
        return active_;
    }
    void reset();
    void advance(double deltaSeconds);
    bool isRunning() const;
    double intensity() const;
    void setRiseFrequency(double hz);
    void setDecayFrequency(double hz);
    double riseFrequency() const {
        return riseHz_;
    }
    double decayFrequency() const {
        return decayHz_;
    }

    private:
    void rebuildSprings();
    uiui::SpringState rise_{0.0, uiui::Spring::fromResponse(2.0 * 3.141592653589793 / 10.0, 0.78)};
    uiui::SpringState decay_{0.0, uiui::Spring::fromResponse(2.0 * 3.141592653589793 / 2.0, 1.0)};
    double riseHz_ = 10.0;
    double decayHz_ = 2.0;
    double peak_ = 0.0;
    bool active_ = false;
    bool lastActive_ = false;
};

// 用户可见的玻璃设置（触感强弱、扩散倍率、降低透明度），并同步到 GlassEnvironment。
class GlassSettings {
    public:
    static GlassSettings &shared();
    void setHapticsEnabled(bool enabled);
    bool hapticsEnabled() const {
        return hapticsEnabled_;
    }
    void setStrongHaptics(bool strong);
    bool strongHaptics() const {
        return strongHaptics_;
    }
    void setDiffusion(double scale);
    double diffusion() const {
        return diffusion_;
    }
    void setReducedTransparency(bool reduced);
    bool reducedTransparency() const {
        return reducedTransparency_;
    }
    void applyToEnvironment() const;

    private:
    GlassSettings() = default;
    bool hapticsEnabled_ = true;
    bool strongHaptics_ = false;
    double diffusion_ = 1.0;
    bool reducedTransparency_ = false;
};

// 实时背板 Host：内容层上方叠一层玻璃层，并把内容明暗/饱和度样本以低频节流提交给
// GlassEnvironment::submitAmbientSample，让自适应材质随背后内容变化。
class GlassBackdropHost : public uiui::View {
    public:
    GlassBackdropHost();

    void setContentView(std::shared_ptr<uiui::View> content);
    std::shared_ptr<uiui::View> contentView() const {
        return content_;
    }
    void setOverlayView(std::shared_ptr<uiui::View> overlay);
    std::shared_ptr<uiui::View> overlayView() const {
        return overlay_;
    }
    void setAmbientSource(double luminance, double saturation);
    bool submitAmbientSample(double timestamp);
    double luminance() const {
        return luminance_;
    }
    double saturation() const {
        return saturation_;
    }
    uint64_t generation() const;

    ipr::Size sizeThatFits(ipr::Size availableSize) const override;

    protected:
    void layoutSubviews() override;

    private:
    std::shared_ptr<uiui::View> content_;
    std::shared_ptr<uiui::View> overlay_;
    double luminance_ = 0.5;
    double saturation_ = 0.5;
    bool hasSample_ = false;
};

} // namespace momui
