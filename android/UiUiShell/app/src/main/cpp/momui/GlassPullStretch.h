#pragma once

#include "MotionTokens.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/View/View.h"
#include <memory>

namespace momui {

// Rubber-band pull that stretches the target along the drag axis and thins it on the other axis.
// Release continues from the current velocity with the drag spring.
class GlassPullStretch {
    public:
    void attach(std::shared_ptr<uiui::View> target);
    void setPull(double dx, double dy);
    void release(double velocityX = 0.0, double velocityY = 0.0);
    void reset();
    void advance(double deltaTime);
    bool isRunning() const {
        return x_.isRunning() || y_.isRunning();
    }
    double pullX() const {
        return x_.value();
    }
    double pullY() const {
        return y_.value();
    }

    static constexpr double kRubberBandCoefficient = motion::kRubberBandCoefficient;
    static constexpr double kMaxStretch = 0.16;

    private:
    void apply();

    std::weak_ptr<uiui::View> target_;
    uiui::SpringState x_{0.0, motion::drag()};
    uiui::SpringState y_{0.0, motion::drag()};
};

} // namespace momui
