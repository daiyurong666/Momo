#pragma once

#include "UiUi/Controllers/Transition/AnimatedTransitioning.h"
#include "UiUi/Controllers/Transition/TransitionContext.h"
#include <functional>
#include <memory>
#include <vector>

namespace momui {

// Menu grow/shrink animator: panel expands from the anchor button rect while items stagger in.
class MenuPresentationAnimator final
    : public uiui::AnimatedTransitioning,
      public uiui::InteractiveTransitioning,
      public std::enable_shared_from_this<MenuPresentationAnimator> {
    public:
    void setAnchorRect(ipr::Rect anchorRect);
    void setStaggerInterval(double seconds);
    void setItems(std::vector<std::weak_ptr<uiui::View>> items);
    void setOnDismissCallback(std::function<void(bool)> callback);

    double transitionDuration(const uiui::TransitionContext &context) const override;
    void animateTransition(const std::shared_ptr<uiui::TransitionContext> &context) override;
    void animationEnded(bool completed) override;

    bool wantsInteractiveStart() const override {
        return false;
    }
    void startInteractiveTransition(const std::shared_ptr<uiui::TransitionContext> &context) override;
    void updateInteractiveProgress(double progress);
    void finishInteractive();
    void cancelInteractive();

    static constexpr double kBaseDuration = 0.24;
    static constexpr double kMaximumDuration = 0.36;

    private:
    void applyProgress(
        const std::shared_ptr<uiui::TransitionContext> &context,
        double progress,
        bool dismissing
    );

    ipr::Rect anchorRect_{};
    double staggerInterval_ = 0.035;
    std::vector<std::weak_ptr<uiui::View>> items_;
    std::function<void(bool)> dismissCallback_;
    std::weak_ptr<uiui::TransitionContext> context_;
    double interactiveProgress_ = 0.0;
};

} // namespace momui
