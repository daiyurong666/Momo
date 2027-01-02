#pragma once

#include "UiUi/Colors/Color.h"
#include "UiUi/Controllers/Transition/AnimatedTransitioning.h"
#include "UiUi/Controllers/Transition/TransitionContext.h"
#include "UiUi/Views/View/View.h"
#include <memory>
#include <vector>

namespace momui {

enum class SweepDirection { LeftToRight, RightToTop, TopToBottom, BottomToTop };

// Full-screen four-color sweep transition. Falls back to a cross-fade when reduce motion is on.
class SweepTransitionAnimator final
    : public uiui::AnimatedTransitioning,
      public uiui::InteractiveTransitioning,
      public std::enable_shared_from_this<SweepTransitionAnimator> {
    public:
    void setDirection(SweepDirection direction);
    void setColors(std::vector<uiui::Color> colors);
    void setDuration(double seconds);
    void setSweepBandFraction(double fraction);

    double transitionDuration(const uiui::TransitionContext &context) const override;
    void animateTransition(const std::shared_ptr<uiui::TransitionContext> &context) override;
    void animationEnded(bool completed) override;

    void startInteractiveTransition(const std::shared_ptr<uiui::TransitionContext> &context) override;
    void updateInteractiveProgress(double progress);
    void finishInteractive();
    void cancelInteractive();

    static constexpr double kDefaultDuration = 0.48;
    static constexpr double kDefaultBandFraction = 0.72;

    private:
    void applyProgress(
        const std::shared_ptr<uiui::TransitionContext> &context,
        double progress,
        bool dismissing
    );
    void teardownBand();

    SweepDirection direction_ = SweepDirection::LeftToRight;
    std::vector<uiui::Color> colors_;
    double duration_ = kDefaultDuration;
    double bandFraction_ = kDefaultBandFraction;
    std::weak_ptr<uiui::TransitionContext> interactiveContext_;
    std::weak_ptr<uiui::View> bandView_;
    std::shared_ptr<uiui::View> retainedBand_;
    double interactiveProgress_ = 0.0;
};

} // namespace momui
