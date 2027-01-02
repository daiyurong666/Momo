#pragma once

#include "GlassRecipeKit.h"
#include "UiUi/Animation/SpringState.h"
#include "MotionTokens.h"
#include "UiUi/Views/View/View.h"
#include <memory>

namespace momui {

// Press swell for glass controls. Only presentation transform changes; layout frames stay fixed.
class GlassPressEffect {
    public:
    void attach(std::shared_ptr<uiui::View> target);
    void setEnabled(bool enabled);
    bool isEnabled() const {
        return enabled_;
    }

    void setPressed(bool pressed, double velocity = 0.0);
    bool isPressed() const {
        return pressed_;
    }

    void reset();
    void advance(double deltaTime);
    bool isRunning() const {
        return scale_.isRunning() || contactLight_.isRunning();
    }
    double scale() const {
        return scale_.value();
    }
    // 接触光：按压时 10Hz 快速起亮，松手后 2Hz 慢衰减回落，供高光渲染或外层动效读取。
    double contactIntensity() const {
        return contactLight_.intensity();
    }
    const GlassContactLight &contactLight() const {
        return contactLight_;
    }

    static constexpr double kPressedScale = 0.965;
    static constexpr double kRestScale = 1.0;

    private:
    void apply();

    std::weak_ptr<uiui::View> target_;
    uiui::SpringState scale_{kRestScale, motion::press()};
    GlassContactLight contactLight_;
    bool enabled_ = true;
    bool pressed_ = false;
};

} // namespace momui
