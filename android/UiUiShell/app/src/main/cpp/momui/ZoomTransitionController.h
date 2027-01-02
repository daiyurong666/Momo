#pragma once

#include "UiUi/Controllers/Transition/AnimatedTransitioning.h"
#include "UiUi/Controllers/Transition/TransitionContext.h"
#include "UiUi/Views/View/View.h"
#include <memory>

namespace momui {

// iOS-style hero zoom transition: records the source card frame and corner radius and interpolates
// the destination page between that frame and its final frame. Supports interactive cancel.
class ZoomTransitionController final
    : public uiui::AnimatedTransitioning,
      public uiui::InteractiveTransitioning,
      public std::enable_shared_from_this<ZoomTransitionController> {
    public:
    void setSourceView(const std::shared_ptr<uiui::View> &source, const std::shared_ptr<uiui::View> &container);
    void setSourceFrame(ipr::Rect frame);
    void setSourceCornerRadius(double radius);
    void setDimAlpha(double alpha);
    void setDuration(double seconds);

    ipr::Rect sourceFrame() const {
        return sourceFrame_;
    }
    double sourceCornerRadius() const {
        return sourceCornerRadius_;
    }

    double transitionDuration(const uiui::TransitionContext &context) const override;
    void animateTransition(const std::shared_ptr<uiui::TransitionContext> &context) override;
    void animationEnded(bool completed) override;

    void startInteractiveTransition(const std::shared_ptr<uiui::TransitionContext> &context) override;
    void updateInteractiveProgress(double progress);
    void finishInteractive();
    void cancelInteractive();

    static constexpr double kDefaultDuration = 0.42;
    static constexpr double kDefaultCornerRadius = 22.0;

    private:
    void applyProgress(const std::shared_ptr<uiui::TransitionContext> &context, double progress);

    ipr::Rect sourceFrame_{};
    double sourceCornerRadius_ = kDefaultCornerRadius;
    double dimAlpha_ = 0.28;
    double duration_ = kDefaultDuration;
    std::weak_ptr<uiui::View> sourceView_;
    std::weak_ptr<uiui::TransitionContext> interactiveContext_;
    std::weak_ptr<uiui::TransitionContext> lastContext_;
    std::shared_ptr<uiui::View> dimView_;
    double interactiveProgress_ = 0.0;
};

} // namespace momui
