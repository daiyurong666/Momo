#include "ZoomTransitionController.h"
#include "GlassEnvironment.h"
#include "GlassStyleKit.h"
#include "MotionTokens.h"
#include "PageTransition.h"
#include "UiUi/Animation/Spring.h"
#include <algorithm>
#include <cmath>

namespace momui {

namespace {
bool isPresentOperation(uiui::TransitionOperation op) {
    return op == uiui::TransitionOperation::Present || op == uiui::TransitionOperation::Push;
}

bool framesDiffer(const ipr::Rect &a, const ipr::Rect &b) {
    return std::abs(a.origin.x - b.origin.x) > 0.5 ||
           std::abs(a.origin.y - b.origin.y) > 0.5 ||
           std::abs(a.size.width - b.size.width) > 0.5 ||
           std::abs(a.size.height - b.size.height) > 0.5;
}
} // namespace

void ZoomTransitionController::setSourceView(
    const std::shared_ptr<uiui::View> &source,
    const std::shared_ptr<uiui::View> &container
) {
    sourceView_ = source;
    if (!source) {
        return;
    }
    if (container) {
        const auto local = source->bounds();
        const auto a = source->convertPointToView({local.origin.x, local.origin.y}, container);
        const auto b = source->convertPointToView(
            {local.origin.x + local.size.width, local.origin.y + local.size.height}, container
        );
        if (a && b) {
            sourceFrame_ = {std::min(a->x, b->x), std::min(a->y, b->y), std::abs(b->x - a->x), std::abs(b->y - a->y)};
            return;
        }
    }
    sourceFrame_ = viewFrame(*source);
}

void ZoomTransitionController::setSourceFrame(ipr::Rect frame) {
    sourceFrame_ = frame;
}

void ZoomTransitionController::setSourceCornerRadius(double radius) {
    sourceCornerRadius_ = std::max(0.0, radius);
}

void ZoomTransitionController::setDimAlpha(double alpha) {
    dimAlpha_ = std::clamp(alpha, 0.0, 1.0);
}

void ZoomTransitionController::setDuration(double seconds) {
    duration_ = std::max(0.05, seconds);
}

double ZoomTransitionController::transitionDuration(const uiui::TransitionContext &context) const {
    if (GlassEnvironment::shared().reduceMotion() || !context.isAnimated()) {
        return 0.0;
    }
    return duration_;
}

void ZoomTransitionController::animateTransition(const std::shared_ptr<uiui::TransitionContext> &context) {
    lastContext_ = context;
    auto container = context->containerView();
    if (container) {
        if (!dimView_) {
            dimView_ = std::make_shared<uiui::View>();
            dimView_->setBackgroundColor(uiui::Color::withWhite(0.0, 0.0));
            dimView_->setUserInteractionEnabled(false);
        }
        dimView_->setFrame({0.0, 0.0, container->bounds().size.width, container->bounds().size.height});
        if (!dimView_->superview()) {
            container->insertSubview(dimView_, 0);
        }
    }
    const double duration = transitionDuration(*context);
    if (duration <= 0.0) {
        applyProgress(context, 1.0);
        context->completeTransition(true);
        return;
    }
    const auto weakContext = std::weak_ptr<uiui::TransitionContext>(context);
    const auto weakSelf = weak_from_this();
    context->animate(duration, [weakSelf, weakContext](double fraction) {
        auto self = weakSelf.lock();
        auto current = weakContext.lock();
        if (self && current) {
            self->applyProgress(current, std::clamp(fraction, 0.0, 1.0));
        }
    });
}

void ZoomTransitionController::applyProgress(
    const std::shared_ptr<uiui::TransitionContext> &context,
    double progress
) {
    if (!context) {
        return;
    }
    const auto fromView = context->viewForKey(uiui::TransitionKey::From);
    const auto toView = context->viewForKey(uiui::TransitionKey::To);
    const bool presenting = isPresentOperation(context->operation());
    const double forward = presenting ? progress : 1.0 - progress;
    const double eased = uiui::Spring::fromResponse(0.46, 0.88).value(1.0, forward * 0.46);
    const double p = std::clamp(eased, 0.0, 1.0);
    auto toController = context->viewControllerForKey(uiui::TransitionKey::To);
    auto fromController = context->viewControllerForKey(uiui::TransitionKey::From);
    ipr::Rect toFinal = toController ? context->finalFrameForViewController(toController) : ipr::Rect{};
    if (toFinal.size.width <= 0.0 || toFinal.size.height <= 0.0) {
        toFinal = toView ? viewFrame(*toView) : ipr::Rect{};
    }
    ipr::Rect toInitial = toController ? context->initialFrameForViewController(toController) : ipr::Rect{};
    if (toInitial.size.width <= 0.0 || toInitial.size.height <= 0.0) {
        toInitial = toFinal;
    }
    const bool hasSource = sourceFrame_.size.width > 0.0 && sourceFrame_.size.height > 0.0;
    const ipr::Rect heroStart = hasSource ? sourceFrame_ : toFinal;
    if (toView && toFinal.size.width > 0.0 && toFinal.size.height > 0.0) {
        // 第八十一轮：toView 始终停在最终 frame，每帧只更新 transform，避免整页每帧 setFrame 重排。
        const auto currentFrame = viewFrame(*toView);
        if (framesDiffer(currentFrame, toFinal)) {
            toView->cancelTransformAnimation();
            toView->setTransform(ipr::Transform3D::identity);
            toView->setFrame(toFinal);
        }
        const double t = p;
        const ipr::Rect heroRect{
            heroStart.origin.x + (toFinal.origin.x - heroStart.origin.x) * t,
            heroStart.origin.y + (toFinal.origin.y - heroStart.origin.y) * t,
            heroStart.size.width + (toFinal.size.width - heroStart.size.width) * t,
            heroStart.size.height + (toFinal.size.height - heroStart.size.height) * t
        };
        if (p >= 0.999) {
            toView->cancelTransformAnimation();
            toView->setTransform(ipr::Transform3D::identity);
        } else {
            toView->setTransform(pageZoomTransformFromSource(heroRect, toFinal));
        }
        toView->setAlpha(0.2 + 0.8 * p);
        toView->setClipsToBounds(p < 0.999);
        const double radius = sourceCornerRadius_ + (0.0 - sourceCornerRadius_) * p;
        toView->layer()->setCornerRadius(radius);
        toView->layer()->setClipToBounds(p < 0.999);
    }
    if (fromView) {
        fromView->setAlpha(presenting ? 1.0 - 0.85 * p : 1.0);
    }
    if (dimView_) {
        dimView_->setBackgroundColor(uiui::Color::withWhite(0.0, dimAlpha_ * p));
    }
    (void)fromController;
}

void ZoomTransitionController::animationEnded(bool) {
    if (auto context = lastContext_.lock()) {
        for (const auto key : {uiui::TransitionKey::To, uiui::TransitionKey::From}) {
            if (const auto view = context->viewForKey(key)) {
                view->cancelTransformAnimation();
                view->setTransform(ipr::Transform3D::identity);
                view->setAlpha(1.0);
                view->setClipsToBounds(false);
                if (view->layer()) {
                    view->layer()->setCornerRadius(0.0);
                    view->layer()->setClipToBounds(false);
                }
            }
        }
    }
    lastContext_.reset();
    if (dimView_) {
        dimView_->removeFromSuperview();
        dimView_.reset();
    }
}

void ZoomTransitionController::startInteractiveTransition(const std::shared_ptr<uiui::TransitionContext> &context) {
    interactiveContext_ = context;
    lastContext_ = context;
    interactiveProgress_ = 0.0;
    if (context) {
        context->pauseInteractiveTransition();
    }
}

void ZoomTransitionController::updateInteractiveProgress(double progress) {
    interactiveProgress_ = std::clamp(progress, 0.0, 1.0);
    if (auto context = interactiveContext_.lock()) {
        context->updateInteractiveTransition(interactiveProgress_);
    }
}

void ZoomTransitionController::finishInteractive() {
    if (auto context = interactiveContext_.lock()) {
        context->finishInteractiveTransition();
    }
}

void ZoomTransitionController::cancelInteractive() {
    if (auto context = interactiveContext_.lock()) {
        context->cancelInteractiveTransition();
    }
}

} // namespace momui
