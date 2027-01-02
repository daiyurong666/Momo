#include "MenuPresentationAnimator.h"
#include "GlassEnvironment.h"
#include "GlassStyleKit.h"
#include "MotionTokens.h"
#include "UiUi/Animation/Spring.h"
#include "UiUi/Views/View/View.h"
#include <algorithm>
#include <cmath>

namespace momui {

namespace {
ipr::Rect lerpRect(ipr::Rect a, ipr::Rect b, double t) {
    return {
        a.origin.x + (b.origin.x - a.origin.x) * t,
        a.origin.y + (b.origin.y - a.origin.y) * t,
        a.size.width + (b.size.width - a.size.width) * t,
        a.size.height + (b.size.height - a.size.height) * t
    };
}
} // namespace

void MenuPresentationAnimator::setAnchorRect(ipr::Rect anchorRect) {
    anchorRect_ = anchorRect;
}

void MenuPresentationAnimator::setStaggerInterval(double seconds) {
    staggerInterval_ = std::clamp(seconds, 0.0, 0.08);
}

void MenuPresentationAnimator::setItems(std::vector<std::weak_ptr<uiui::View>> items) {
    items_ = std::move(items);
}

void MenuPresentationAnimator::setOnDismissCallback(std::function<void(bool)> callback) {
    dismissCallback_ = std::move(callback);
}

double MenuPresentationAnimator::transitionDuration(const uiui::TransitionContext &) const {
    const double stagger = std::min(0.12, staggerInterval_ * static_cast<double>(items_.size()));
    return std::min(kMaximumDuration, kBaseDuration + stagger);
}

void MenuPresentationAnimator::animateTransition(const std::shared_ptr<uiui::TransitionContext> &context) {
    const bool dismissing = context->operation() == uiui::TransitionOperation::Dismiss;
    const double duration = transitionDuration(*context);
    const double reduced = GlassEnvironment::shared().reduceMotion() ? 0.0 : duration;
    const auto weakContext = std::weak_ptr<uiui::TransitionContext>(context);
    const auto weakSelf = weak_from_this();
    context->animate(reduced, [weakSelf, weakContext, dismissing, duration](double fraction) {
        auto self = weakSelf.lock();
        auto current = weakContext.lock();
        if (!self || !current) {
            return;
        }
        const double clamped = std::clamp(fraction, 0.0, 1.0);
        const double forward = dismissing ? 1.0 - clamped : clamped;
        const double spring = uiui::Spring::fromResponse(duration, 0.86).value(1.0, forward * duration);
        self->applyProgress(current, std::clamp(spring, 0.0, 1.0), dismissing);
    });
}

void MenuPresentationAnimator::animationEnded(bool completed) {
    if (dismissCallback_) {
        auto callback = dismissCallback_;
        dismissCallback_ = nullptr;
        callback(completed);
    }
}

void MenuPresentationAnimator::applyProgress(
    const std::shared_ptr<uiui::TransitionContext> &context,
    double progress,
    bool dismissing
) {
    if (!context) {
        return;
    }
    const auto movingKey = dismissing ? uiui::TransitionKey::From : uiui::TransitionKey::To;
    auto toView = context->viewForKey(movingKey);
    auto finalController = context->viewControllerForKey(movingKey);
    if (!toView || !finalController) {
        return;
    }
    ipr::Rect finalFrame = context->finalFrameForViewController(finalController);
    if (finalFrame.size.width <= 0.0 || finalFrame.size.height <= 0.0) {
        finalFrame = viewFrame(*toView);
    }
    ipr::Rect startFrame = anchorRect_;
    if (startFrame.size.width <= 0.0 || startFrame.size.height <= 0.0) {
        startFrame = finalFrame;
    }
    const double p = std::clamp(progress, 0.0, 1.0);
    ipr::Rect frame = lerpRect(startFrame, finalFrame, p);
    toView->setFrame(frame);
    toView->setAlpha(std::clamp(0.55 + 0.45 * p, 0.0, 1.0));
    toView->setClipsToBounds(true);

    const double duration = std::max(0.01, transitionDuration(*context));
    const double window = std::max(0.01, 1.0 - staggerInterval_ * static_cast<double>(items_.size()) / duration);
    for (size_t index = 0; index < items_.size(); ++index) {
        auto item = items_[index].lock();
        if (!item) {
            continue;
        }
        const double delay = index * staggerInterval_ / duration;
        const double local = std::clamp((p - delay) / window, 0.0, 1.0);
        item->setAlpha(local);
        const double scale = 0.86 + 0.14 * local;
        item->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{scale, 0.0, 0.0, scale, 0.0, 0.0}));
        if (dismissing && p < 1.0) {
            item->setAlpha(1.0 - p);
        }
    }
    (void)dismissing;
}

void MenuPresentationAnimator::startInteractiveTransition(const std::shared_ptr<uiui::TransitionContext> &context) {
    context_ = context;
    interactiveProgress_ = 0.0;
    if (context) {
        context->pauseInteractiveTransition();
    }
}

void MenuPresentationAnimator::updateInteractiveProgress(double progress) {
    interactiveProgress_ = std::clamp(progress, 0.0, 1.0);
    if (auto context = context_.lock()) {
        context->updateInteractiveTransition(interactiveProgress_);
    }
}

void MenuPresentationAnimator::finishInteractive() {
    if (auto context = context_.lock()) {
        context->finishInteractiveTransition();
    }
}

void MenuPresentationAnimator::cancelInteractive() {
    if (auto context = context_.lock()) {
        context->cancelInteractiveTransition();
    }
}

} // namespace momui
