#pragma once

#include "GlassEnvironment.h"
#include "UiUi/Feedback/ImpactFeedbackGenerator/ImpactFeedbackGenerator.h"
#include "UiUi/Gestures/TapGestureRecognizer/TapGestureRecognizer.h"
#include "UiUi/Views/View/View.h"

#include <memory>

namespace momui {

/** MOMDesign.PressableStyle 的 UiUi 等价基类：0.96 / 0.78 / spring 0.22·0.72。 */
class PressFeedbackTapGestureRecognizer : public uiui::TapGestureRecognizer {
public:
    PressFeedbackTapGestureRecognizer() : uiui::TapGestureRecognizer(1) {}
    PressFeedbackTapGestureRecognizer(double scale, double alpha, bool lightImpact)
        : uiui::TapGestureRecognizer(1), pressedScale_(scale), pressedAlpha_(alpha), lightImpact_(lightImpact) {}

    static void setPressed(
        const std::shared_ptr<uiui::View> &target,
        bool pressed,
        double pressedScale = 0.96,
        double pressedAlpha = 0.78
    ) {
        if (!target) return;
        if (GlassEnvironment::shared().reduceMotion()) {
            target->cancelTransformAnimation();
            target->setTransform(ipr::Transform3D::identity);
            target->setAlpha(pressed ? pressedAlpha : 1.0);
            return;
        }
        const auto transform = ipr::Transform3D::affine(ipr::AffineTransform{
            pressed ? pressedScale : 1.0, 0.0, 0.0, pressed ? pressedScale : 1.0, 0.0, 0.0,
        });
        const float alpha = static_cast<float>(pressed ? pressedAlpha : 1.0);
        std::weak_ptr<uiui::View> weak = target;
        // animateSpring 的 bounce 与 dampingFraction 互补：1 - 0.72 = 0.28。
        uiui::View::animateSpring(
            0.22, 0.28, 0.0, 0.0, uiui::AnimationOptions(1, false, false, false, true),
            [weak, transform, alpha]() {
                if (const auto view = weak.lock()) {
                    view->setTransform(transform);
                    view->setAlpha(alpha);
                }
            }
        );
    }

private:
    double pressedScale_ = 0.96;
    double pressedAlpha_ = 0.78;
    bool lightImpact_ = false;
    std::shared_ptr<uiui::ImpactFeedbackGenerator> impact_;

protected:
    void touchesBegan(const uiui::Touches &touches, const uiui::Event &event) override {
        uiui::TapGestureRecognizer::touchesBegan(touches, event);
        if (lightImpact_ && view()) {
            if (!impact_) impact_ = uiui::ImpactFeedbackGenerator::create(uiui::ImpactFeedbackStyle::Light, view());
            if (impact_) impact_->impactOccurred();
        }
        setPressed(view(), true, pressedScale_, pressedAlpha_);
    }

    void touchesEnded(const uiui::Touches &touches, const uiui::Event &event) override {
        // 回调可能同步重建页面，先恢复呈现状态再派发，避免新布局继承按下态。
        setPressed(view(), false);
        uiui::TapGestureRecognizer::touchesEnded(touches, event);
    }

    void touchesCancelled(const uiui::Touches &touches, const uiui::Event &event) override {
        setPressed(view(), false);
        uiui::TapGestureRecognizer::touchesCancelled(touches, event);
    }
};

} // namespace momui
